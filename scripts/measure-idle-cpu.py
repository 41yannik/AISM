#!/usr/bin/env python3
"""Reproduzierbare Leerlaufmessung für AISessionMonitor.

Aufbau identisch zur Referenzreihe in docs/release/performance-2026-07-27.md
(T8.3): synthetisches leeres Home, isolierter State und Preferences,
60 s Aufwärmzeit, danach Messpunkte im Abstand von 10 s. Standardmäßig bleibt
das Panel geschlossen. Der explizite Offen-Modus erzeugt drei inhaltsfreie
Sessions und öffnet das Panel über seine Bedienungshilfe-Schnittstelle.

Gemessen wird pro Intervall die tatsächlich verbrauchte CPU-Zeit über
proc_pid_rusage(2) (Nanosekundenauflösung) statt des ps-Lebensdurchschnitts,
damit periodische Spitzen sichtbar bleiben. Perzentile: Nearest Rank.

Alle temporären Daten liegen ausschließlich unter /tmp und enthalten keine
Prompts, Fenstertitel oder Projektpfade.

Aufruf: scripts/measure-idle-cpu.py [dist/AISessionMonitor.app]
Umgebung: AISM_IDLE_SAMPLES (30), AISM_IDLE_INTERVAL (10 s),
          AISM_IDLE_WARMUP (60 s), AISM_IDLE_PANEL_OPEN (0 oder 1)
"""

import ctypes
import os
import plistlib
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time

APP = sys.argv[1] if len(sys.argv) > 1 else "dist/AISessionMonitor.app"
EXECUTABLE = os.path.join(APP, "Contents/MacOS/AISessionMonitor")
SAMPLES = int(os.environ.get("AISM_IDLE_SAMPLES", "30"))
INTERVAL = float(os.environ.get("AISM_IDLE_INTERVAL", "10"))
WARMUP = float(os.environ.get("AISM_IDLE_WARMUP", "60"))
PANEL_OPEN = os.environ.get("AISM_IDLE_PANEL_OPEN", "0") == "1"

libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
RUSAGE_INFO_V2 = 2
# Großzügiger Puffer: rusage_info_v2 ist größer als die hier gelesenen
# Felder; gelesen werden nur ri_user_time/ri_system_time (Offset 16/24),
# deren Layout seit v0 stabil ist. RSS kommt über ps(1).
_RUSAGE_BUF_SIZE = 256


def probe(pid):
    """Liefert (cpu_ns, rss_bytes) oder None, wenn der Prozess weg ist."""
    buf = ctypes.create_string_buffer(_RUSAGE_BUF_SIZE)
    rc = libc.proc_pid_rusage(pid, RUSAGE_INFO_V2, buf)
    if rc != 0:
        return None
    utime_ns, stime_ns = struct.unpack_from("<QQ", buf.raw, 16)
    out = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)],
                         capture_output=True, text=True)
    if out.returncode != 0:
        return None
    rss_bytes = int(out.stdout.strip()) * 1024
    return utime_ns + stime_ns, rss_bytes


def nearest_rank(values, pct):
    ordered = sorted(values)
    rank = max(1, -(-pct * len(ordered) // 100))
    return ordered[int(rank) - 1]


def prepare_open_panel(socket_path, pid):
    """Erzeugt drei Metadaten-Sessions und öffnet das Statusitem-Panel."""
    scenarios = (
        ("idle-working", "working"),
        ("idle-waiting", "needs-input"),
        ("idle-finished", "finished"),
    )
    for session_id, event in scenarios:
        # Same reasoning as the launch below: list form, no shell, fixed IDs
        # and events, a socket in our own temp directory; the only "tainted"
        # value is the developer-named bundle path, which quoting would break.
        result = subprocess.run(
            [EXECUTABLE, "emit", "--provider", "llama",  # nosemgrep: python.lang.security.audit.dangerous-subprocess-use-tainted-env-args.dangerous-subprocess-use-tainted-env-args
             "--session", session_id, "--event", event,
             "--socket", socket_path],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if result.returncode != 0:
            sys.exit(f"Synthetische Session {session_id} fehlgeschlagen")

    script = (
        f'tell application "System Events" to tell first process whose unix id is {pid} '
        'to click menu bar item 1 of menu bar 1'
    )
    result = subprocess.run(
        ["osascript", "-e", script], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"Panel konnte nicht geöffnet werden: {result.stderr.strip()}")

    check = (
        f'tell application "System Events" to tell first process whose unix id is {pid} '
        'to count windows whose role is "AXWindow"'
    )
    result = subprocess.run(
        ["osascript", "-e", check], capture_output=True, text=True)
    if result.returncode != 0 or int(result.stdout.strip() or "0") < 1:
        sys.exit("Panelöffnung wurde nicht als sichtbares AX-Fenster bestätigt")


def main():
    if not os.path.isfile(EXECUTABLE):
        sys.exit(f"App-Bundle nicht gefunden: {EXECUTABLE}")

    tmp = tempfile.mkdtemp(prefix="aism-idle.", dir="/tmp")
    home = os.path.join(tmp, "home")
    os.makedirs(os.path.join(home, ".claude"), exist_ok=True)

    # A plist file in the temp directory, not a CFPreferences suite: cfprefsd
    # ignores HOME, so a suite leaves a file in ~/Library/Preferences.
    preferences = os.path.join(tmp, "preferences.plist")
    with open(preferences, "wb") as stream:
        plistlib.dump({"de.yannik.AISessionMonitor.onboardingCompleted": True},
                      stream, fmt=plistlib.FMT_BINARY)
    os.chmod(preferences, 0o600)

    # CFFIXED_USER_HOME too: Foundation resolves the home directory from it,
    # and AGENTS.md requires both for every app start.
    env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home)
    # Argument list form with shell=False, so no shell parses any of this. The
    # only "tainted" value is EXECUTABLE, i.e. the bundle path the developer
    # names on the command line to benchmark. Quoting it (semgrep's suggestion)
    # would break the path instead of protecting anything.
    socket_path = os.path.join(tmp, "events.sock")
    proc = subprocess.Popen(
        [EXECUTABLE, "app",  # nosemgrep: python.lang.security.audit.dangerous-subprocess-use-tainted-env-args.dangerous-subprocess-use-tainted-env-args
         "--socket", socket_path,
         "--state", os.path.join(tmp, "state.json"),
         "--settings", os.path.join(home, ".claude", "settings.json"),
         # The explicit port keeps the measurement off 43183, the port a
         # running production app listens on.
         "--provider-home", home,
         "--otlp-port", "43184",
         "--preferences-file", preferences],
        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    samples = []  # (cpu_percent, rss_mib)
    try:
        time.sleep(2)
        if proc.poll() is not None:
            sys.exit(f"App beendete sich sofort (exit {proc.returncode})")

        if PANEL_OPEN:
            prepare_open_panel(socket_path, proc.pid)

        panel_state = "offen" if PANEL_OPEN else "geschlossen"
        print(f"PID {proc.pid}, Panel {panel_state}, Aufwärmzeit {WARMUP:.0f}s …",
              flush=True)
        time.sleep(WARMUP)

        base = probe(proc.pid)
        if base is None:
            sys.exit("App-Prozess nach Aufwärmzeit nicht mehr vorhanden")
        prev_cpu, prev_wall = base[0], time.monotonic_ns()

        for i in range(1, SAMPLES + 1):
            time.sleep(INTERVAL)
            now = probe(proc.pid)
            if now is None:
                sys.exit(f"App-Prozess bei Messpunkt {i} verschwunden")
            wall = time.monotonic_ns()
            cpu_pct = (now[0] - prev_cpu) / (wall - prev_wall) * 100.0
            rss_mib = now[1] / (1024 * 1024)
            samples.append((cpu_pct, rss_mib))
            print(f"  {i:>2}/{SAMPLES}  CPU {cpu_pct:5.2f} %  RSS {rss_mib:6.2f} MiB",
                  flush=True)
            prev_cpu, prev_wall = now[0], wall
    finally:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
        shutil.rmtree(tmp, ignore_errors=True)

    cpu = [s[0] for s in samples]
    rss = [s[1] for s in samples]
    print()
    print(f"n = {len(samples)}")
    print(f"CPU p50 = {nearest_rank(cpu, 50):.2f} %")
    print(f"CPU p95 = {nearest_rank(cpu, 95):.2f} %")
    print(f"CPU max = {max(cpu):.2f} %")
    print(f"RSS Start = {rss[0]:.2f} MiB")
    print(f"RSS Ende = {rss[-1]:.2f} MiB")
    print(f"RSS Minimum = {min(rss):.2f} MiB")
    print(f"RSS Maximum = {max(rss):.2f} MiB")
    print(f"Ziel: CPU p95 < 1 %, kein stetig wachsender RSS")


if __name__ == "__main__":
    main()
