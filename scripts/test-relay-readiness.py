"""Run after swift build to verify both CLI paths on a delayed Unix socket."""

import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import unittest


CLI = Path(__file__).resolve().parents[1] / ".build/debug/aism"


class RelayReadinessTests(unittest.TestCase):
    def test_delivery_on_both_sides_of_the_probe_deadline(self):
        for mode in ("emit", "relay"):
            for delay, expected in ((0.005, True), (0.110, True), (0.450, False)):
                with self.subTest(mode=mode, delay=delay):
                    self.check_delivery(mode, delay, expected)

    def check_delivery(self, mode, delay, expected):
        with tempfile.TemporaryDirectory(dir="/tmp") as root, socket.socket(socket.AF_UNIX) as server:
            path = root + "/s"
            server.bind(path)
            server.listen(2)
            server.settimeout(3)
            args = [
                CLI, mode, "--socket", path, "--provider", "claude-code",
                "--provider-home", root, "--preferences-file", root + "/prefs",
                "--legacy-preferences-file", root + "/legacy",
            ]
            if mode == "emit":
                args += ["--session", "synthetic", "--event", "working"]
            env = dict(os.environ, HOME=root, CFFIXED_USER_HOME=root)
            with subprocess.Popen(args, stdin=subprocess.PIPE, env=env) as process:
                try:
                    if mode == "relay":
                        process.stdin.write(b'{"hook_event_name":"UserPromptSubmit","session_id":"synthetic"}')
                    process.stdin.close()
                    with server.accept()[0] as probe:
                        probe.settimeout(1)
                        with probe.makefile("rb") as stream:
                            request = json.loads(stream.readline(4096))
                        self.assertEqual(request["type"], "healthProbe")
                        response = dict(type="healthProbeResult", nonce=request["nonce"], ok=True)
                        time.sleep(delay)
                        try:
                            probe.sendall(json.dumps(response).encode() + b"\n")
                        except (BrokenPipeError, ConnectionResetError):
                            if expected:
                                raise
                    if expected:
                        with server.accept()[0] as connection:
                            connection.settimeout(1)
                            with connection.makefile("rb") as stream:
                                event = json.loads(stream.readline(65536))
                            self.assertEqual(event["provider"], "claude-code")
                            self.assertEqual(event["providerSessionID"], "synthetic")
                            self.assertEqual(event["hookEventName"], "UserPromptSubmit")
                            connection.sendall(b"\x06")
                    self.assertEqual(process.wait(timeout=2), 0)
                    server.setblocking(False)
                    with self.assertRaises(BlockingIOError):
                        server.accept()
                finally:
                    if process.poll() is None:
                        process.kill()


if __name__ == "__main__":
    unittest.main()
