#!/usr/bin/env python3
"""Bounded local native/observed closure evidence. No physical UI acceptance.

Every serve launch passes `--otlp-port 0`, so this harness never exercises
the OTLP channel. A passing row is not Codex OTLP evidence.

Externally owned fixtures must wait for observer-ready before creating a NEW
session in the synthetic workspace. This program never signals those fixtures.
The output parent must be a private (0700), user-owned temporary directory.
"""
import argparse
import ctypes
import hashlib
from datetime import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import selectors
import socket
import subprocess
import sys
import tempfile
import time
import uuid

MAX_BYTES = 8 * 1024 * 1024
POLL_INTERVAL = 5
PROBE_TIMEOUT = 20
# Measured against the real provider home, the projection probe needs about a
# quarter second. A timeout is therefore an outlier, not normal latency: retry
# it a bounded number of times instead of ending an otherwise complete run,
# and let the closure allowance cover the retries.
PROBE_RETRY_BUDGET = 2
PROBE_CLEANUP_TIMEOUT = 0.5
LIFECYCLE_TICK = 30
# HostPumps arms the periodic lifecycle tick at now + interval with this leeway.
TIMER_LEEWAY = 5
# Since the startup reconciliation (ServerHost.start runs one lifecycle tick
# through the same probe and reducer path before the periodic schedule), a
# restarted host reconfirms or demotes recovered sessions within this
# allowance rather than after interval + leeway. No check may sample inside it.
STARTUP_RECONCILIATION_ALLOWANCE = 5
HOST_STARTUP_BLIND_WINDOW = STARTUP_RECONCILIATION_ALLOWANCE
CONFIGS = ('.claude/settings.json', '.codex/config.toml', '.codex/hooks.json',
           '.gemini/settings.json', '.kimi-code/config.toml',
           '.grok/hooks/aism-session-monitor.json', '.qwen/settings.json',
           '.cursor/hooks.json', '.config/muse/settings.json',
           '.gemini/config/hooks.json',
           '.config/opencode/plugins/aism-session-monitor.js',
           '.config/mimocode/plugins/aism-session-monitor.js')

class Rejected(Exception):
    pass

def bounded_read(path):
    with open(path, 'rb') as stream:
        data = stream.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise Rejected('input_too_large')
    return data

def digest(path):
    hasher = hashlib.sha256()
    total = 0
    with open(path, 'rb') as stream:
        while True:
            chunk = stream.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if total > 256 * 1024 * 1024:
                raise Rejected('hash_input_too_large')
            hasher.update(chunk)
    return hasher.hexdigest()

def manifest_identity(candidate, path):
    obj = json.loads(bounded_read(path))
    hashes = {}
    for name, binary in [('aism', candidate), ('aism-relay', candidate.parent / 'aism-relay')]:
        expected = obj.get('executables', {}).get(name, {}).get('sha256')
        actual = digest(binary)
        if not expected or expected != actual or not os.access(binary, os.X_OK):
            raise Rejected('manifest_executable_mismatch')
        hashes[name] = actual
    revision = obj.get('source_revision', '')
    fingerprint = obj.get('package_fingerprint', '')
    if (obj.get('schema_version') != 1 or not re.fullmatch(r'[0-9a-f]{7,40}', revision)
            or not re.fullmatch(r'[0-9a-f]{64}', fingerprint)
            or obj.get('bundle_acceptance') is not False):
        raise Rejected('invalid_source_manifest')
    return dict(source_revision=revision, package_fingerprint=fingerprint,
                executables=hashes, bundle_acceptance=False)

def snapshot(home):
    result = {}
    for index, relative in enumerate(CONFIGS):
        path = home / relative
        # Never follow a configuration symlink into an unbounded/credential target.
        if any(p.is_symlink() for p in [path, *path.parents] if p == home or home in p.parents):
            raise Rejected('configuration_symlink')
        result['config-%d' % index] = digest(path) if path.exists() else None
    return result

class BSDInfo(ctypes.Structure):
    # macOS SDK sys/proc_info.h: proc_bsdinfo; MAXCOMLEN=16.
    _fields_ = [('words', ctypes.c_uint32 * 12), ('comm', ctypes.c_char * 16),
                ('name', ctypes.c_char * 32), ('tail', ctypes.c_uint32 * 6),
                ('seconds', ctypes.c_uint64), ('micros', ctypes.c_uint64)]

def process_generation(pid):
    if sys.platform != 'darwin':
        raise Rejected('process_probe_unsupported')
    info = BSDInfo()
    lib = ctypes.CDLL('/usr/lib/libproc.dylib')
    size = ctypes.sizeof(info)
    if lib.proc_pidinfo(pid, 3, 0, ctypes.byref(info), size) != size:
        return None
    if info.words[3] != pid or info.words[5] != os.getuid():
        return None
    return info.seconds * 1_000_000 + info.micros

def cleanup_owned(process, generation, probe=process_generation):
    """Only a retained Popen object with unchanged generation can be signalled."""
    if process.poll() is not None:
        return
    if generation is None or probe(process.pid) != generation:
        raise Rejected('cleanup_identity_unverified')
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        if probe(process.pid) != generation:
            raise Rejected('cleanup_identity_changed')
        process.kill()
        process.wait(timeout=5)

def cleanup_probe(process):
    """A retained, unreaped Popen child cannot have its PID reused by others."""
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=PROBE_CLEANUP_TIMEOUT)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=PROBE_CLEANUP_TIMEOUT)

def command(argv, timeout=PROBE_TIMEOUT):
    # Bound memory while draining, not after subprocess.run has captured it.
    # Stderr/client diagnostics are discarded rather than retained in evidence.
    deadline = time.monotonic() + timeout
    process = subprocess.Popen(argv, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    output = bytearray()
    try:
        with selectors.DefaultSelector() as selector:
            os.set_blocking(process.stdout.fileno(), False)
            selector.register(process.stdout, selectors.EVENT_READ)
            while selector.get_map():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise Rejected('probe_timeout')
                for key, _ in selector.select(min(remaining, 0.1)):
                    chunk = os.read(key.fd, min(65536, MAX_BYTES + 1 - len(output)))
                    if not chunk:
                        selector.unregister(key.fileobj)
                    else:
                        output.extend(chunk)
                        if len(output) > MAX_BYTES:
                            raise Rejected('probe_output_too_large')
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise Rejected('probe_timeout')
        try:
            result = process.wait(timeout=remaining)
        except subprocess.TimeoutExpired:
            raise Rejected('probe_timeout') from None
        if result:
            raise Rejected('probe_failed')
        return bytes(output)
    finally:
        cleanup_probe(process)
        process.stdout.close()

def same_workspace(cwd, workspace):
    """Clients record the workspace as given or as its real path; compare both
    sides resolved, so a symlinked temporary directory still matches."""
    return isinstance(cwd, str) and cwd and os.path.realpath(cwd) == os.path.realpath(str(workspace))

def unbound_session_present(state, provider, workspace, baseline):
    """A new session for this workspace that carries no process identity at all.

    Some clients write a transcript but no process sidecar in one-shot mode,
    so the product can only show an unbound recent session. That is a client
    contract limit, distinct from a client that wrote nothing."""
    sessions = state.get('sessions')
    if not isinstance(sessions, dict):
        return False
    for key, record in sessions.items():
        identity = record.get('identity', {})
        metadata = record.get('evidence', {}).get('metadata', {})
        if (key not in baseline and identity.get('key', {}).get('provider') == provider
                and same_workspace(metadata.get('cwd'), workspace) and not identity.get('process')):
            return True
    return False

def select_session(state, provider, workspace, pid, generation, baseline):
    matches = []
    sessions = state.get('sessions')
    if not isinstance(sessions, dict):
        raise Rejected('invalid_state')
    for key, record in sessions.items():
        identity = record.get('identity', {})
        metadata = record.get('evidence', {}).get('metadata', {})
        process = identity.get('process') or {}
        if (identity.get('key', {}).get('provider') == provider
                and same_workspace(metadata.get('cwd'), workspace)
                and process.get('pid') == pid
                and process.get('startTimeMicros') == generation):
            if key in baseline:
                raise Rejected('session_predates_observer')
            proof = identity.get('processEvidence') or {}
            source, confidence = proof.get('source'), proof.get('confidence')
            # Independently matched PID/start/workspace above is mandatory.
            # localStore's product evidence remains heuristic by design; the
            # harness must report that grade rather than pretend it is exact.
            if not ((source == 'localStore' and confidence in ('heuristic', 'exact'))
                    or (source in ('hook', 'runtimeAPI', 'openTelemetry') and confidence == 'exact')):
                raise Rejected('process_binding_unsupported_evidence')
            matches.append((key, record))
    if len(matches) > 1:
        raise Rejected('ambiguous_session')
    return matches[0] if matches else None

class Closure:
    def __init__(self, stale=60, hide=90, end=300, tick=LIFECYCLE_TICK,
                 poll=POLL_INTERVAL, probe=PROBE_TIMEOUT):
        self.stale, self.hide, self.end, self.tick = stale, hide, end, tick
        self.poll_allowance = poll + probe
        # Time the harness lost to failed probes since the last successful
        # observation. It widens only the bracket of the next observation,
        # by exactly the gap it caused, and then resets: a run that lost no
        # observation keeps the original tight bracket, and a blip early in
        # a run does not loosen a hide/end bound checked minutes later.
        self.pending_lost = 0.0
        self.lost = 0.0
        self.loss = self.last_alive = self.since = self.hidden = self.ended = None
        self.seen = self.ever_visible = False
        self.last = -1

    @property
    def allowance(self):
        return self.poll_allowance + self.pending_lost

    def note_lost(self, seconds):
        if seconds < 0:
            raise Rejected('negative_probe_duration')
        self.pending_lost += seconds
        self.lost += seconds

    def observe_process(self, t, alive):
        if t < self.last:
            raise Rejected('monotonic_clock_regressed')
        self.last = t
        if alive and self.loss is None:
            self.last_alive = t
        elif not alive and self.loss is None:
            self.loss = t

    def observe(self, t, alive, record, visible):
        self.observe_process(t, alive)
        if record is None:
            if self.seen:
                raise Rejected('session_disappeared_without_end')
            return None
        self.seen = True
        # This observation's checks use the widened allowance; the next one
        # starts from the tight bracket again.
        allowance = self.allowance
        self.pending_lost = 0.0
        if visible:
            self.ever_visible = True
        assessment = record['evidence']['liveness']['assessment']
        phase = next(iter(assessment))
        if phase not in ('live', 'staleSuspected', 'ended'):
            raise Rejected('invalid_liveness')
        if self.ended is not None and phase != 'ended':
            raise Rejected('roster_revival')
        since_age = None
        if phase == 'staleSuspected':
            value = assessment[phase]
            if value.get('reason') != 'processMissing':
                raise Rejected('unrelated_stale_reason')
            since = value.get('since')
            if not isinstance(since, str):
                raise Rejected('invalid_process_since')
            if self.since is not None and self.since != since:
                raise Rejected('process_since_reset')
            if self.since is None:
                # FileStateStore encodes dates as ISO8601. Persist only relative age.
                try:
                    epoch = datetime.fromisoformat(since.replace('Z', '+00:00')).timestamp()
                except ValueError:
                    raise Rejected('invalid_process_since') from None
                age = time.time() - epoch
                if age < -2 or age > self.tick + allowance + 2:
                    raise Rejected('process_since_clock_invalid')
                self.since = since
                self.since_t = t - max(0, age)
                if self.last_alive is None or self.loss is None:
                    raise Rejected('live_generation_not_observed')
                # Death occurred after last_alive and no later than first-dead
                # loss. Delayed polling cannot move the monitor's grace origin.
                if self.since_t - self.last_alive < self.stale - 2:
                    raise Rejected('process_missing_clock_too_early')
                if self.since_t - self.loss > self.stale + 2 * self.tick + allowance:
                    raise Rejected('stale_bound_exceeded')
            since_age = t - self.since_t
        if phase == 'ended' and self.ended is None:
            if self.since is None or t - self.since_t < self.end - 2:
                raise Rejected('end_without_bounded_process_loss')
            self.ended = t
        if not visible and self.hidden is None and self.ever_visible:
            # SessionStart-only rows can initially be hidden. Only a later
            # visible -> hidden transition constitutes closure evidence.
            if self.loss is not None:
                if self.since is None or t - self.since_t < self.hide - 2:
                    raise Rejected('hidden_without_bounded_process_loss')
                self.hidden = t
        if self.hidden is not None and visible:
            raise Rejected('visibility_revival')
        if self.loss is not None:
            if phase == 'live' and t - self.loss > self.stale + 2 * self.tick + allowance:
                raise Rejected('stale_bound_exceeded')
            if self.since is not None:
                if visible and t - self.since_t > self.hide + self.tick + allowance:
                    raise Rejected('hidden_bound_exceeded')
                if phase != 'ended' and t - self.since_t > self.end + self.tick + allowance:
                    raise Rejected('ended_bound_exceeded')
        # Raw content never crosses this deliberately small structural projection.
        status = record['evidence'].get('providerStatus') or {}
        activity = status.get('activity') or {'unknown': {}}
        activity_name = next(iter(activity)) if isinstance(activity, dict) else 'unknown'
        if activity_name not in ('working', 'needsInput', 'turnFinished', 'idle', 'error', 'unknown'):
            activity_name = 'unknown'
        confidence = status.get('confidence')
        proof = record.get('identity', {}).get('processEvidence') or {}
        bound_source, bound_confidence = proof.get('source'), proof.get('confidence')
        return dict(relative_seconds=round(t, 3), session='session-1', process='process-1',
                    activity=activity_name, confidence=confidence if confidence in ('exact', 'heuristic') else 'unknown',
                    liveness=phase, process_since_age_seconds=since_age,
                    process_binding_source=bound_source if bound_source in ('localStore', 'hook', 'runtimeAPI', 'openTelemetry') else 'unknown',
                    process_binding_confidence=bound_confidence if bound_confidence in ('exact', 'heuristic') else 'unknown',
                    visible_cli_projection=visible)

    def passed(self, t):
        # Full horizon plus an additional roster scan window after closure.
        return (self.seen and self.ever_visible and self.last_alive is not None
                and self.loss is not None and self.since is not None
                and self.hidden is not None and self.ended is not None
                and t >= self.loss + self.stale + self.end + 3 * self.tick + self.poll_allowance)

LIFECYCLE_FAILURES = frozenset({
    'session_disappeared_without_end', 'session_identity_changed', 'roster_revival',
    'process_since_reset', 'visibility_revival', 'process_missing_clock_too_early',
    'end_without_bounded_process_loss', 'hidden_without_bounded_process_loss',
    'stale_bound_exceeded', 'hidden_bound_exceeded', 'ended_bound_exceeded',
})

def rejected_outcome(code, bound, closure):
    if bound and (code in LIFECYCLE_FAILURES or (
            code == 'closure_timeout' and closure is not None
            and closure.last_alive is not None and closure.loss is not None
            and closure.ever_visible)):
        return 'fail'
    if code in ('client_generation_unavailable', 'client_failed_or_not_exited',
                'client_exited_without_session_evidence', 'client_exited_with_unbound_session_only'):
        return 'unavailable'
    return 'test-precondition-failure'

def cleanup_failure(row, code):
    # A second fixture/cleanup problem cannot erase a proven lifecycle failure.
    row.setdefault('cleanup_errors', []).append(code)
    if row['outcome'] != 'fail':
        row.update(outcome='test-precondition-failure', error=code)

def atomic_report(path, report):
    fd, name = tempfile.mkstemp(prefix='.report-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(report, stream, indent=2, sort_keys=True)
            stream.write('\n')
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)

def remove_empty_preferences(suite, directory=None):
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
        raise Rejected('directory_not_private_owned')

PROMPT = 'Reply exactly AISM_FIXTURE_OK. Do not use tools or read or change files.'

def verified_mode(provider, mode):
    return mode == ('one-shot' if provider == 'grok' else 'headless') and provider in ('codex', 'qwen-code', 'grok')

def allows_execution(provider, mode, observe_pid=False):
    return bool(observe_pid) or verified_mode(provider, mode)

def missing_fixture(elapsed, polls, exit_code, selected):
    return selected is None and exit_code is not None and elapsed >= 90 and polls >= 2

def native_pass_label(mode):
    return 'pass-native-one-shot' if mode == 'one-shot' else 'pass-native-headless'

def native_argv(provider, executable, workspace, mode='headless'):
    if not verified_mode(provider, mode):
        raise Rejected('native_launch_mode_unverified')
    if provider == 'grok':
        return [str(executable), '--single', PROMPT]
    if provider == 'codex':
        return [str(executable), 'exec', '--sandbox', 'read-only', '--skip-git-repo-check', '-C', str(workspace), PROMPT]
    if provider == 'qwen-code':
        return [str(executable), '--prompt', PROMPT]
    raise Rejected('unsupported_native_provider')

def run_repeat(args, pid, generation, index):
    mode = getattr(args, 'mode', 'headless')
    row = dict(repeat_index=index, mode=mode, observations=[], outcome='test-precondition-failure')
    process = owned_generation = client = client_generation = closure = selected = None
    start = time.monotonic()
    config_before = snapshot(args.provider_home)
    row['bounds_seconds'] = dict(process_missing_to_stale=60, process_missing_hide=90, stale_to_ended=300,
                                lifecycle_tick=LIFECYCLE_TICK, timer_leeway=TIMER_LEEWAY,
                                startup_reconciliation_allowance=STARTUP_RECONCILIATION_ALLOWANCE,
                                host_startup_blind_window=HOST_STARTUP_BLIND_WINDOW,
                                polling_interval=POLL_INTERVAL, probe_deadline=PROBE_TIMEOUT,
                                probe_retry_budget=PROBE_RETRY_BUDGET,
                                polling_allowance=POLL_INTERVAL + PROBE_TIMEOUT)
    with tempfile.TemporaryDirectory(prefix='aism-accept-') as temporary:
        root = Path(temporary)
        # A plist file in the temporary directory, not a CFPreferences suite:
        # cfprefsd ignores HOME, so a suite leaves a file in ~/Library/Preferences.
        preferences = root / 'preferences.plist'
        common = ['--socket', str(root / 's'), '--state', str(root / 'state.json'),
                  '--settings', str(root / 'settings.json'), '--provider-home', str(args.provider_home),
                  '--preferences-file', str(preferences),
                  '--legacy-preferences-file', str(preferences), '--otlp-port', '0']
        try:
            if pid is not None and process_generation(pid) != generation:
                raise Rejected('fixture_generation_mismatch')
            # Only this newly created file is written; never global preferences.
            with open(preferences, 'wb') as stream:
                plistlib.dump({'de.yannik.AISessionMonitor.providerSetupOptedOut': True},
                              stream, fmt=plistlib.FMT_BINARY)
            os.chmod(preferences, 0o600)
            process = subprocess.Popen([str(args.candidate), 'serve', *common],
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL)
            owned_generation = process_generation(process.pid)
            deadline = time.monotonic() + 10
            while not (root / 's').exists():
                if process.poll() is not None:
                    raise Rejected('observer_launch_failed')
                if time.monotonic() > deadline:
                    raise Rejected('observer_start_timeout')
                time.sleep(.1)
            # Capture baseline BEFORE external fixture is released by its owner.
            state_path = root / 'state.json'
            state = json.loads(bounded_read(state_path)) if state_path.exists() else {'sessions': {}}
            baseline = set(state['sessions'])
            print('observer-ready repeat=%d' % index, flush=True)
            if pid is None:
                client = subprocess.Popen(native_argv(args.provider, args.client_executable, args.workspace, mode),
                                          cwd=args.workspace, stdin=subprocess.DEVNULL,
                                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                pid = client.pid
                generation = client_generation = process_generation(pid)
                if generation is None:
                    raise Rejected('client_generation_unavailable')
            fixture_start = time.monotonic()
            polls = 0
            probe_timeouts = 0
            closure = Closure()
            selected = None
            while time.monotonic() - start < args.timeout:
                if process.poll() is not None:
                    raise Rejected('observer_exited')
                client_running = client is None or client.poll() is None
                closure.observe_process(time.monotonic() - start,
                    client_running and process_generation(pid) == generation)
                # The tracking CLI probes all provider versions. Its bounded
                # runtime belongs to the loss bracket/polling allowance.
                probe_started = time.monotonic()
                try:
                    projection = json.loads(command([str(args.candidate), 'tracking', 'status', '--json', *common],
                                                    timeout=PROBE_TIMEOUT))
                except Rejected as error:
                    if error.args[0] != 'probe_timeout':
                        raise
                    # One lost observation, not a statement about the product.
                    probe_timeouts += 1
                    row['probe_timeouts'] = probe_timeouts
                    if probe_timeouts > PROBE_RETRY_BUDGET:
                        raise Rejected('probe_timeout_budget_exhausted') from None
                    # The lost time is charged to the tool, not to the product.
                    closure.note_lost(time.monotonic() - probe_started)
                    row['lost_observation_seconds'] = round(closure.lost, 3)
                    time.sleep(POLL_INTERVAL)
                    continue
                probe_seconds = round(time.monotonic() - probe_started, 3)
                state = json.loads(bounded_read(state_path)) if state_path.exists() else {'sessions': {}}
                match = select_session(state, args.provider, args.workspace, pid, generation, baseline)
                if match is None and unbound_session_present(state, args.provider, args.workspace, baseline):
                    row['unbound_session_observed'] = True
                if match:
                    if selected is not None and selected != match[0]:
                        raise Rejected('session_identity_changed')
                    selected = match[0]
                visible_ids = {(r.get('provider'), r.get('sessionID')) for r in projection.get('sessions', [])}
                record = match[1] if match else None
                visible = bool(record and (args.provider, record['identity']['key']['providerSessionID']) in visible_ids)
                t = time.monotonic() - start
                polls += 1
                exit_code = client.poll() if client is not None else None
                if missing_fixture(time.monotonic() - fixture_start, polls, exit_code, selected):
                    row['client_exit_code'] = exit_code
                    raise Rejected('client_exited_with_unbound_session_only' if row.get('unbound_session_observed')
                                   else 'client_exited_without_session_evidence')
                client_running = client is None or client.poll() is None
                observation = closure.observe(t, client_running and process_generation(pid) == generation, record, visible)
                if observation:
                    # The probe's own latency stays auditable next to the
                    # observation it produced.
                    observation['probe_seconds'] = probe_seconds
                    row['observations'].append(observation)
                if closure.passed(t):
                    if client is not None and client.poll() != 0:
                        raise Rejected('client_failed_or_not_exited')
                    row['outcome'] = 'pass-observed-only' if client is None else native_pass_label(mode)
                    break
                time.sleep(POLL_INTERVAL)
            else:
                raise Rejected('closure_timeout')
        except (Rejected, OSError, ValueError, KeyError, TypeError) as error:
            row['error'] = str(error) if isinstance(error, Rejected) else 'invalid_or_unavailable_input'
            row['outcome'] = rejected_outcome(row['error'], selected is not None, closure)
        finally:
            if closure is not None:
                row['clocks'] = dict(last_alive=closure.last_alive, first_dead=closure.loss,
                                     hidden=closure.hidden, ended=closure.ended)
            if client is not None:
                try:
                    cleanup_owned(client, client_generation)
                except (Rejected, subprocess.TimeoutExpired):
                    cleanup_failure(row, 'client_cleanup_failed')
            if process is not None:
                try:
                    cleanup_owned(process, owned_generation)
                except (Rejected, subprocess.TimeoutExpired):
                    cleanup_failure(row, 'cleanup_failed')
    row['configuration_preserved'] = snapshot(args.provider_home) == config_before
    if not row['configuration_preserved']:
        row['configuration_error'] = 'configuration_changed'
        if row['outcome'] != 'fail':
            row.update(outcome='test-precondition-failure', error='configuration_changed')
    return row

def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('candidate', 'source-manifest', 'workspace', 'output', 'client-executable', 'provider-home'):
        parser.add_argument('--' + name, required=True, type=Path)
    parser.add_argument('--provider', choices=['codex', 'qwen-code', 'grok',
                                               'claude-code', 'kimi-code', 'opencode',
                                               'muse-code', 'cursor', 'antigravity',
                                               'gemini-cli'], required=True)
    parser.add_argument('--client-version', required=True)
    parser.add_argument('--mode', choices=['headless', 'one-shot', 'interactive', 'agentheadless', 'stdio'], required=True)
    parser.add_argument('--channel', choices=['local'], required=True)
    parser.add_argument('--repeat', type=int, default=2)
    parser.add_argument('--timeout', type=float, default=600)
    parser.add_argument('--observe-pid', type=int, action='append', default=[])
    parser.add_argument('--observe-start-time-micros', type=int, action='append', default=[])
    return parser

def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    report = dict(schema_version=1, run_id=uuid.uuid4().hex, provider=args.provider,
                  client_version=args.client_version if re.fullmatch(r'[0-9A-Za-z.+_-]{1,64}', args.client_version) else 'invalid',
                  mode=args.mode, channel=args.channel, execution='observed-only' if args.observe_pid else ('native-one-shot' if args.mode == 'one-shot' else 'native-headless'),
                  physical_ui_acceptance=False, native_delivery_acceptance=False, client_version_evidence='user-supplied', repeats=[], outcome='test-precondition-failure')
    baseline = None
    try:
        private_directory(args.output.parent)
        private_directory(args.workspace)
        if args.output.exists() or not args.provider_home.is_dir() or any(args.workspace.iterdir()):
            raise Rejected('unsafe_output_or_source_root')
        if not 1 <= args.repeat <= 10 or not 450 < args.timeout <= 1800:
            raise Rejected('invalid_repeat_or_timeout')
        # Hash bounded noncredential config before any executable/version probe.
        baseline = snapshot(args.provider_home)
        report['source'] = manifest_identity(args.candidate, args.source_manifest)
        if not allows_execution(args.provider, args.mode, observe_pid=bool(args.observe_pid)):
            report.update(outcome='unsupported', error='native_launch_or_interactive_unverified')
        elif args.observe_pid and (len(args.observe_pid) != args.repeat or len(args.observe_start_time_micros) != args.repeat or len(set(args.observe_pid)) != args.repeat):
            raise Rejected('one_distinct_owned_fixture_per_repeat_required')
        elif sys.platform != 'darwin':
            report.update(outcome='unsupported', error='macos_required')
        elif not os.access(args.client_executable, os.X_OK):
            report.update(outcome='unavailable', error='client_executable_unavailable')
        else:
            report['client_executable_sha256'] = digest(args.client_executable)
            fixtures = list(zip(args.observe_pid, args.observe_start_time_micros)) if args.observe_pid else [(None, None)] * args.repeat
            for index, (pid, generation) in enumerate(fixtures, 1):
                report['repeats'].append(run_repeat(args, pid, generation, index))
            report['outcome'] = (('pass-observed-only' if args.observe_pid else native_pass_label(args.mode)) if all(r['outcome'].startswith('pass-') for r in report['repeats']) else ('fail' if any(r['outcome'] == 'fail' for r in report['repeats'])
                  else 'unavailable' if any(r['outcome'] == 'unavailable' for r in report['repeats'])
                  else 'test-precondition-failure'))
    except (Rejected, OSError, ValueError, TypeError) as error:
        report['error'] = str(error) if isinstance(error, Rejected) else 'invalid_or_unavailable_input'
    finally:
        if baseline is not None:
            try:
                report['configuration'] = dict(before=baseline, preserved=snapshot(args.provider_home) == baseline, restoration='never-attempted')
                if not report['configuration']['preserved']:
                    report['configuration_error'] = 'configuration_changed'
                    if report['outcome'] != 'fail':
                        report.update(outcome='test-precondition-failure', error='configuration_changed')
            except (Rejected, OSError):
                report['configuration_error'] = 'configuration_check_failed'
                if report['outcome'] != 'fail':
                    report.update(outcome='test-precondition-failure', error='configuration_check_failed')
    # Never write into an unsafe directory, even on preflight rejection.
    try:
        private_directory(args.output.parent)
        if args.output.exists():
            return 2
        atomic_report(args.output, report)
    except (Rejected, OSError):
        return 2
    return 0 if report['outcome'].startswith('pass-') else 2

if __name__ == '__main__':
    sys.exit(main())
