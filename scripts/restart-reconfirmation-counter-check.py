#!/usr/bin/env python3
"""Counter-check: does a restarted observer reconfirm a still-running bound process?

Repeats the restart scenario with an observation window that covers the host's
startup reconciliation (its allowance plus a probe allowance) and, as a
backstop, the first periodic tick. A check that samples inside the documented
post-start window reports a failure that is not one.

Structural evidence only: synthetic session identifiers, a private temporary
workspace, an empty provider home, a throwaway preferences file, no prompt or
answer content, no repository output. The output parent must be a private,
user-owned directory.
"""
import argparse
import ctypes
import json
import os
import plistlib
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

LIFECYCLE_TICK = 30.0      # HostPumpConfiguration.lifecycleInterval
TIMER_LEEWAY = 5.0         # HostPumps.schedule(every:leeway:)
STARTUP_RECONCILIATION_ALLOWANCE = 5.0   # ServerHost.start runs one tick immediately
PROBE_ALLOWANCE = 5.0
RECONFIRM_BOUND = STARTUP_RECONCILIATION_ALLOWANCE + PROBE_ALLOWANCE
WINDOW = 90.0
POLL = 2.0
OPT_OUT_KEY = 'de.yannik.AISessionMonitor.providerSetupOptedOut'


class BSDInfo(ctypes.Structure):
    # macOS SDK sys/proc_info.h: proc_bsdinfo; MAXCOMLEN=16.
    _fields_ = [('words', ctypes.c_uint32 * 12), ('comm', ctypes.c_char * 16),
                ('name', ctypes.c_char * 32), ('tail', ctypes.c_uint32 * 6),
                ('seconds', ctypes.c_uint64), ('micros', ctypes.c_uint64)]


def process_generation(pid):
    info = BSDInfo()
    lib = ctypes.CDLL('/usr/lib/libproc.dylib')
    size = ctypes.sizeof(info)
    if lib.proc_pidinfo(pid, 3, 0, ctypes.byref(info), size) != size:
        return None
    if info.words[3] != pid or info.words[5] != os.getuid():
        return None
    return info.seconds * 1_000_000 + info.micros


def read_state(path):
    try:
        return json.loads(path.read_bytes())
    except (FileNotFoundError, ValueError):
        return {'sessions': {}}


def visible_ids(candidate, common):
    try:
        out = subprocess.run([str(candidate), 'tracking', 'status', '--json', *common],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, timeout=20)
    except subprocess.TimeoutExpired:
        return None
    if out.returncode:
        return None
    try:
        obj = json.loads(out.stdout)
    except ValueError:
        return None
    return {(r.get('provider'), r.get('sessionID')) for r in obj.get('sessions', [])}


def phase_of(record):
    assessment = record['evidence']['liveness']['assessment']
    name = next(iter(assessment))
    value = assessment[name] if isinstance(assessment[name], dict) else {}
    return name, value.get('reason')


def find(state, session_id, pid, generation):
    """(key, record, bound): bound is False when the record exists with another identity."""
    for key, record in state.get('sessions', {}).items():
        identity = record.get('identity', {})
        if identity.get('key', {}).get('providerSessionID') != session_id:
            continue
        process = identity.get('process') or {}
        bound = process.get('pid') == pid and process.get('startTimeMicros') == generation
        return key, record, bound
    return None, None, False


def classify(row):
    """Verdict from the recorded facts alone, so it is testable without processes."""
    if row.get('ended_in_window'):
        return 'fail', 'live_process_ended_across_restart'
    if row.get('reconfirmed_after_seconds') is None:
        return 'fail', 'restart_never_reconfirms_matching_live_control'
    if row['reconfirmed_after_seconds'] > row['reconfirm_bound_seconds']:
        return 'fail', 'reconfirmation_later_than_startup_bound'
    return 'pass', None


def remove_empty_preferences(suite, directory=None):
    """`defaults delete` leaves an empty plist behind; remove only that."""
    directory = directory or Path.home() / 'Library' / 'Preferences'
    path = directory / (suite + '.plist')
    if not path.is_file() or path.is_symlink():
        return False
    try:
        with open(path, 'rb') as stream:
            content = plistlib.load(stream)
    except (plistlib.InvalidFileException, ValueError, OSError):
        return False
    if content:
        return False
    try:
        path.unlink()
    except OSError:
        return False
    return True


def private_directory(path):
    stat = path.stat()
    if not path.is_dir() or stat.st_uid != os.getuid() or stat.st_mode & 0o077:
        raise RuntimeError('output_directory_not_private_owned')


def error_code(error):
    """Only the tool's own codes are recorded; OS errors carry paths."""
    if isinstance(error, RuntimeError):
        return str(error)
    return type(error).__name__


def start_observer(candidate, common):
    process = subprocess.Popen([str(candidate), 'serve', *common], stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    generation = process_generation(process.pid)
    if generation is None:
        # Our own unreaped child: its pid cannot be reused, so it is safe to
        # end it now rather than leave an observer nobody can identify later.
        process.kill()
        process.wait(timeout=10)
        raise RuntimeError('observer_generation_unavailable')
    return process, generation


def wait_for_socket(process, socket_path, deadline, failure):
    while not socket_path.exists():
        if process.poll() is not None:
            raise RuntimeError(failure)
        if time.monotonic() > deadline:
            raise RuntimeError(failure + '_timeout')
        time.sleep(0.1)


def stop(process, generation):
    if process.poll() is not None:
        return
    if generation is None or process_generation(process.pid) != generation:
        raise RuntimeError('cleanup_identity_unverified')
    process.send_signal(signal.SIGTERM)
    try:
        process.wait(timeout=20)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=10)


def repeat(candidate, index):
    row = {'repeat_index': index, 'outcome': 'precondition-failure', 'timeline': [],
           'reconfirm_bound_seconds': RECONFIRM_BOUND}
    with tempfile.TemporaryDirectory(prefix='aism-counter-') as temporary:
        root = Path(temporary)
        os.chmod(root, 0o700)
        home, workspace = root / 'home', root / 'workspace'
        home.mkdir()
        workspace.mkdir()
        socket_path, state_path = root / 's', root / 'state.json'
        # A plist file in the private root, not a CFPreferences suite: cfprefsd
        # ignores HOME, so a suite leaves a file in ~/Library/Preferences.
        preferences = root / 'preferences.plist'
        common = ['--socket', str(socket_path), '--state', str(state_path),
                  '--settings', str(root / 'settings.json'), '--provider-home', str(home),
                  '--preferences-file', str(preferences),
                  '--legacy-preferences-file', str(preferences),
                  '--otlp-port', '0']
        session_id = 'counter-' + uuid.uuid4().hex[:8]
        fixture = observer = None
        observer_generation = fixture_generation = None
        try:
            with open(preferences, 'wb') as stream:
                plistlib.dump({OPT_OUT_KEY: True}, stream, fmt=plistlib.FMT_BINARY)
            os.chmod(preferences, 0o600)
            observer, observer_generation = start_observer(candidate, common)
            wait_for_socket(observer, socket_path, time.monotonic() + 15, 'observer_launch_failed')

            # The fixture emits two content-free hook events as a child of a
            # long-lived shell, so the session binds to that shell's real pid
            # and start time; the shell then becomes sleep with the same pid.
            script = ('"$1" emit --provider codex --session "$4" --event start '
                      '--cwd "$3" --workspace-root "$3" --socket "$2" >/dev/null 2>&1; '
                      '"$1" emit --provider codex --session "$4" --event working '
                      '--cwd "$3" --workspace-root "$3" --socket "$2" >/dev/null 2>&1; '
                      'exec sleep 900')
            fixture = subprocess.Popen(['/bin/sh', '-c', script, 'sh', str(candidate),
                                        str(socket_path), str(workspace), session_id],
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL)
            fixture_generation = process_generation(fixture.pid)
            if fixture_generation is None:
                raise RuntimeError('fixture_generation_unavailable')

            # Precondition: bound to the real fixture and confirmed live by at
            # least one real lifecycle tick before the restart is attempted.
            # The hook session is created after startup, so this waits for the
            # periodic schedule, not the startup tick.
            confirmed_before = False
            deadline = time.monotonic() + LIFECYCLE_TICK + TIMER_LEEWAY + 30
            while time.monotonic() < deadline:
                _, record, bound = find(read_state(state_path), session_id,
                                        fixture.pid, fixture_generation)
                if record is not None and not bound:
                    raise RuntimeError('fixture_binding_mismatch')
                if record is not None:
                    entry = record['evidence'].get('livenessLedger', {}).get('process:lifecycle')
                    if phase_of(record)[0] == 'live' and entry and 'live' in entry.get('assessment', {}):
                        confirmed_before = True
                        break
                time.sleep(POLL)
            if not confirmed_before:
                raise RuntimeError('no_live_process_confirmation_before_restart')
            row['process_confirmed_before_restart'] = True

            stop(observer, observer_generation)
            observer = observer_generation = None
            launched_at = time.monotonic()
            observer, observer_generation = start_observer(candidate, common)
            wait_for_socket(observer, socket_path, launched_at + 15, 'observer_relaunch_failed')
            # The host binds its socket before it arms the lifecycle timer, so
            # socket-ready is the closest observable origin for the tick bound.
            # Bring-up before that point is the tool's cost, recorded separately.
            restart_at = time.monotonic()
            row['bring_up_seconds'] = round(restart_at - launched_at, 3)

            # Recovery-stale may be too brief to observe now that startup
            # reconciles immediately; it is recorded, not required. Whether a
            # dead process can be confirmed is a deterministic test's job.
            saw_recovery_stale = False
            reconfirmed_at = None
            ended_in_window = False
            while time.monotonic() - restart_at < WINDOW:
                if observer.poll() is not None:
                    raise RuntimeError('observer_exited')
                if process_generation(fixture.pid) != fixture_generation:
                    raise RuntimeError('fixture_died_during_window')
                seconds = round(time.monotonic() - restart_at, 2)
                _, record, bound = find(read_state(state_path), session_id,
                                        fixture.pid, fixture_generation)
                if record is None:
                    row['timeline'].append({'seconds': seconds, 'phase': 'absent'})
                    time.sleep(POLL)
                    continue
                if not bound:
                    raise RuntimeError('identity_changed_across_restart')
                phase, reason = phase_of(record)
                ids = visible_ids(candidate, common)
                visible = None if ids is None else (('codex', session_id) in ids)
                row['timeline'].append({'seconds': seconds, 'phase': phase,
                                        'reason': reason, 'visible': visible})
                if phase == 'staleSuspected' and reason == 'recovery':
                    saw_recovery_stale = True
                if phase == 'ended':
                    ended_in_window = True
                if phase == 'live':
                    reconfirmed_at = seconds
                    break
                time.sleep(POLL)

            row.update(saw_recovery_stale=saw_recovery_stale,
                       reconfirmed_after_seconds=reconfirmed_at,
                       ended_in_window=ended_in_window)
            row['outcome'], error = classify(row)
            if error:
                row['error'] = error
        except (RuntimeError, OSError, subprocess.SubprocessError) as error:
            row['error'] = error_code(error)
        finally:
            for process, generation in ((observer, observer_generation),
                                        (fixture, fixture_generation)):
                if process is not None:
                    try:
                        stop(process, generation)
                    except RuntimeError as error:
                        row.setdefault('cleanup_error', str(error))
    return row


def overall(rows):
    if all(r['outcome'] == 'pass' for r in rows):
        return 'pass'
    if any(r['outcome'] == 'fail' for r in rows):
        return 'fail'
    return 'precondition-failure'


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--candidate', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--repeat', type=int, default=2)
    args = parser.parse_args(argv)
    if sys.platform != 'darwin':
        raise SystemExit('the counter check requires macOS process identity')
    if WINDOW <= RECONFIRM_BOUND:
        raise SystemExit('observation window must exceed the first-tick bound')
    private_directory(args.output.parent)
    if args.output.exists():
        raise SystemExit('output already exists')
    rows = []
    report = {'schema_version': 1,
              'scope': 'real host processes, synthetic hook session, no native client or UI acceptance',
              'question': 'does a restarted observer reconfirm a still-running matching process?',
              'bounds_seconds': {'lifecycle_tick': LIFECYCLE_TICK, 'timer_leeway': TIMER_LEEWAY,
                                 'startup_reconciliation_allowance': STARTUP_RECONCILIATION_ALLOWANCE,
                                 'host_startup_blind_window': STARTUP_RECONCILIATION_ALLOWANCE,
                                 'probe_allowance': PROBE_ALLOWANCE,
                                 'reconfirm_bound': RECONFIRM_BOUND, 'window': WINDOW},
              'repeats': rows}
    for index in range(1, args.repeat + 1):
        row = repeat(args.candidate, index)
        rows.append(row)
        print('repeat=%d outcome=%s reconfirmed_after=%s' % (
            index, row['outcome'], row.get('reconfirmed_after_seconds')), flush=True)
    report['outcome'] = overall(rows)
    args.output.write_text(json.dumps(report, indent=2) + '\n')
    print('outcome=%s' % report['outcome'], flush=True)
    return 0 if report['outcome'] == 'pass' else 1


if __name__ == '__main__':
    sys.exit(main())
