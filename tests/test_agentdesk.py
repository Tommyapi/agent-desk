"""Tests for AgentDesk.

Unit tests run anywhere (fake bridge over real HTTP).
Windows-only tests parse every PowerShell script and run the real bridge in this session,
calling only /health and an unknown path; they send no input and take no screenshots.
"""
from __future__ import annotations

import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "client"))
import agentdesk  # noqa: E402

TOKEN = "t" * 40


class FakeBridge(BaseHTTPRequestHandler):
    calls: list = []

    def log_message(self, *a):
        pass

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(n).decode("utf-8") or "{}")
        FakeBridge.calls.append((self.path, body, self.headers.get("X-Token")))
        if self.headers.get("X-Token") != TOKEN:
            code, res = 401, {"ok": False, "error": "bad token"}
        elif self.path == "/health":
            code, res = 200, {"ok": True, "user": "agent1", "session": 2}
        elif self.path == "/slow":
            time.sleep(2); code, res = 200, {"ok": True}
        elif self.path in ("/click", "/type", "/key"):
            code, res = 200, {"ok": True}
        else:
            code, res = 500, {"ok": False, "error": f"unknown path {self.path}"}
        out = json.dumps(res, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)


class QuietServer(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        pass  # the timeout test drops the connection on purpose


class ClientTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = QuietServer(("127.0.0.1", 0), FakeBridge)
        cls.port = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def setUp(self):
        FakeBridge.calls.clear()
        self.d = agentdesk.Desk(name="agent1", port=self.port, token=TOKEN, timeout=5)

    def test_health_sends_token(self):
        self.assertEqual(self.d.health()["user"], "agent1")
        self.assertEqual(FakeBridge.calls[0][2], TOKEN)

    def test_unicode_text_roundtrip(self):
        self.d.type("你好 hello ✓")
        self.assertEqual(FakeBridge.calls[0][1]["text"], "你好 hello ✓")

    def test_click_payload(self):
        self.d.click(10, 20, count=2)
        path, body, _ = FakeBridge.calls[0]
        self.assertEqual(path, "/click")
        self.assertEqual((body["x"], body["y"], body["count"], body["button"]), (10, 20, 2, "left"))

    def test_bad_token_raises(self):
        d = agentdesk.Desk(name="agent1", port=self.port, token="wrong", timeout=5)
        with self.assertRaisesRegex(agentdesk.AgentDeskError, "401"):
            d.health()

    def test_server_error_surfaces_message(self):
        with self.assertRaisesRegex(agentdesk.AgentDeskError, "unknown path"):
            self.d.call("/nope")

    def test_timeout_is_hard(self):
        t0 = time.time()
        with self.assertRaises(agentdesk.AgentDeskError):
            self.d.call("/slow", timeout=0.5)
        self.assertLess(time.time() - t0, 1.8)

    def test_unreachable_bridge(self):
        s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
        d = agentdesk.Desk(name="x", port=port, token=TOKEN, timeout=2)
        with self.assertRaisesRegex(agentdesk.AgentDeskError, "unreachable"):
            d.health()

    def test_from_name_reads_desk_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            desk_dir = Path(tmp) / "agent7"; desk_dir.mkdir()
            (desk_dir / "token.txt").write_text(TOKEN + "\n", encoding="ascii")
            (desk_dir / "desk.json").write_text(json.dumps(
                {"name": "agent7", "user": "agent7", "port": self.port, "token_file": str(desk_dir / "token.txt")}),
                encoding="utf-8-sig")
            d = agentdesk.Desk.from_name("agent7", root=tmp)
            self.assertEqual((d.port, d.token), (self.port, TOKEN))

    def test_missing_config_message(self):
        with self.assertRaisesRegex(agentdesk.AgentDeskError, "New-AgentDesk"):
            agentdesk.Desk.from_name("ghost", root=tempfile.gettempdir())

    def test_cli_refuses_input_when_not_ready(self):
        class D(agentdesk.Desk):
            def check(self):
                return {"inputReady": False, "view": "visible", "exit_code": 3}
        orig = agentdesk.Desk.from_name
        agentdesk.Desk.from_name = classmethod(lambda cls, *a, **k: D(name="agent1", port=self.port, token=TOKEN, timeout=5))
        try:
            rc = agentdesk.main(["--desk", "agent1", "click", "1", "2"])
        finally:
            agentdesk.Desk.from_name = orig
        self.assertEqual(rc, agentdesk.NOT_READY_EXIT)
        self.assertFalse(any(p == "/click" for p, _, _ in FakeBridge.calls))


POWERSHELL = shutil.which("powershell")


@unittest.skipUnless(os.name == "nt" and POWERSHELL, "Windows PowerShell required")
class PowerShellTests(unittest.TestCase):
    def test_scripts_parse(self):
        for ps1 in sorted((ROOT / "src").glob("*.ps1")):
            cmd = ("$e=$null; [void][System.Management.Automation.Language.Parser]::ParseFile("
                   f"'{ps1}', [ref]$null, [ref]$e); if($e){{$e | % {{ $_.ToString() }}; exit 1}}")
            p = subprocess.run([POWERSHELL, "-NoProfile", "-Command", cmd], capture_output=True, text=True, timeout=60)
            self.assertEqual(p.returncode, 0, f"{ps1.name}: {p.stdout}{p.stderr}")

    def test_real_bridge_health_and_auth(self):
        with tempfile.TemporaryDirectory() as tmp:
            token = secrets.token_hex(32)
            tf = Path(tmp) / "token.txt"; tf.write_text(token, encoding="ascii")
            s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
            proc = subprocess.Popen(
                [POWERSHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "src" / "AgentDesk.Bridge.ps1"),
                 "-Port", str(port), "-TokenFile", str(tf), "-ShotDir", str(Path(tmp) / "shots"), "-LogFile", str(Path(tmp) / "b.log")],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
            try:
                d = agentdesk.Desk(name="t", port=port, token=token, timeout=5)
                h = None
                for _ in range(60):
                    try:
                        h = d.health(); break
                    except agentdesk.AgentDeskError:
                        time.sleep(0.5)
                self.assertIsNotNone(h, "bridge did not start")
                self.assertTrue(h["ok"])
                self.assertEqual(h["user"].lower(), os.environ["USERNAME"].lower())
                self.assertFalse(h["exec"])
                with self.assertRaisesRegex(agentdesk.AgentDeskError, "401"):
                    agentdesk.Desk(name="t", port=port, token="x" * 64, timeout=5).health()
                with self.assertRaisesRegex(agentdesk.AgentDeskError, "exec disabled"):
                    d.exec("whoami", timeout=5)
                with self.assertRaisesRegex(agentdesk.AgentDeskError, "unknown path"):
                    d.call("/nope")
            finally:
                proc.kill(); proc.wait(timeout=10)


if __name__ == "__main__":
    unittest.main(verbosity=2)
