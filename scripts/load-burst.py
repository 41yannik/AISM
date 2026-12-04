#!/usr/bin/env python3
"""End-to-end burst against the real socket receiver.

Answers what no unit test can: does a running server accept everything it is
sent, and where its limits are. Writes straight to the socket, so what is
measured is the RECEIVER and not the relay's process start.

    scripts/load-burst.py <events> <sessions> <rate>

`rate` is events per second; 0 means as fast as the socket accepts. It starts
its own server on a temporary socket with its own state file and
`--no-local-sources`, so it never touches the running app or real session data.

Measured on the reference machine (see docs/experiments/load-and-scalability.md):
15 events/s is lossless; an instantaneous burst of 300 loses about half, to the
listen backlog (16) and the rate limit (200 events per 10 s).
"""
import json, os, socket, subprocess, sys, time, tempfile, shutil

# Ask SwiftPM where the release products are: swiftbuild (Swift 6.4's default)
# and the native build system use different layouts.
BIN = os.path.join(
    subprocess.run(["swift", "build", "-c", "release", "--show-bin-path"],
                   check=True, capture_output=True, text=True).stdout.strip(),
    "aism")
COUNT = int(sys.argv[1]) if len(sys.argv) > 1 else 2000
SESSIONS = int(sys.argv[2]) if len(sys.argv) > 2 else 20
RATE = float(sys.argv[3]) if len(sys.argv) > 3 else 0  # Events/s, 0 = so schnell wie möglich

work = tempfile.mkdtemp(prefix="aism-burst-")
sock_path = os.path.join(work, "e.sock")
state_path = os.path.join(work, "state.json")

server = subprocess.Popen(
    [BIN, "serve", "--socket", sock_path, "--state", state_path,
     "--no-local-sources"],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(100):
    if os.path.exists(sock_path):
        break
    time.sleep(0.05)
time.sleep(0.5)


def wire(i):
    now = int(time.time() * 1_000_000)
    kinds = ["UserPromptSubmit", "Notification", "Stop"]
    e = {
        "schemaVersion": 2,
        "eventID": f"burst-{i}",
        "provider": "claude-code",
        "providerSessionID": f"burst-s{i % SESSIONS}",
        "hookEventName": kinds[i % len(kinds)],
        "cwd": f"/tmp/burst/p{i % 7}",
        "workspaceRoot": f"/tmp/burst/p{i % 7}",
        "processTree": [],
        "observedAtMicros": now + i,
    }
    if e["hookEventName"] == "Notification":
        e["notificationType"] = "agent_needs_input"
    return (json.dumps(e) + "\n").encode()


payloads = [wire(i) for i in range(COUNT)]

# One connection per event, which is what the relay does: the receiver reads
# up to the first newline and closes. Sending a batch on one connection is not
# the protocol and is correctly refused.
t0 = time.perf_counter()
refused = 0
interval = 1.0 / RATE if RATE > 0 else 0
for payload in payloads:
    if interval:
        time.sleep(interval)
    try:
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.connect(sock_path)
        c.sendall(payload)
        c.close()
    except OSError:
        refused += 1
send_ms = (time.perf_counter() - t0) * 1000

# Wait for the state file to stop growing, then read it.
last, stable = -1, 0
deadline = time.time() + 30
sessions = 0
while time.time() < deadline:
    try:
        with open(state_path) as f:
            d = json.load(f)
        sessions = len(d.get("sessions", {}))
        seq = d.get("appliedSequence", 0)
    except Exception:
        seq = -1
    if seq == last:
        stable += 1
        if stable >= 6:
            break
    else:
        stable, last = 0, seq
    time.sleep(0.25)
total_ms = (time.perf_counter() - t0) * 1000

print(f"gesendet:    {COUNT} Events, je eine Verbindung, in {send_ms:.0f} ms"
      + (f" ({refused} abgewiesen)" if refused else ""))
print(f"verarbeitet: appliedSequence={last}, Sessions={sessions}/{SESSIONS}")
print(f"gesamt:      {total_ms:.0f} ms  ->  {COUNT / (total_ms / 1000):.0f} Events/s")
print(f"Verlust:     {COUNT - last} Events" if last >= 0 else "Zustand unlesbar")

server.terminate()
try:
    server.wait(timeout=10)
except subprocess.TimeoutExpired:
    server.kill()
shutil.rmtree(work, ignore_errors=True)
sys.exit(0 if last == COUNT and sessions == SESSIONS else 1)
