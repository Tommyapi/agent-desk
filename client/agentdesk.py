#!/usr/bin/env python3
"""AgentDesk client: drive an AI agent's own Windows desktop from your agent code or the shell.

Library:
    from agentdesk import Desk
    d = Desk.from_name("agent1")          # reads C:\\AgentDesk\\agent1\\desk.json
    d.require_ready()                     # refuses to act while you are watching the desk
    d.click(640, 400); d.type("你好 hello"); d.key("ctrl+s")

CLI:
    python agentdesk.py --desk agent1 health
    python agentdesk.py --desk agent1 click 640 400
    python agentdesk.py --desk agent1 type "你好 hello"

Standard library only. Every call has a hard timeout.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path

DEFAULT_ROOT = os.environ.get("AGENTDESK_ROOT", r"C:\AgentDesk")
NOT_READY_EXIT = 3


class AgentDeskError(RuntimeError):
    pass


class NotReady(AgentDeskError):
    pass


@dataclass
class Desk:
    name: str
    port: int
    token: str
    root: str = DEFAULT_ROOT
    host: str = "127.0.0.1"
    timeout: float = 120.0

    @classmethod
    def from_name(cls, name: str, root: str = DEFAULT_ROOT, timeout: float = 120.0) -> "Desk":
        cfg_path = Path(root) / name / "desk.json"
        try:
            cfg = json.loads(cfg_path.read_text(encoding="utf-8-sig"))
        except FileNotFoundError as e:
            raise AgentDeskError(f"no desk config at {cfg_path}; run New-AgentDesk.ps1 first") from e
        token = Path(cfg["token_file"]).read_text(encoding="ascii").strip()
        return cls(name=name, port=int(cfg["port"]), token=token, root=root, timeout=timeout)

    # -- transport -----------------------------------------------------------
    def call(self, path: str, body: dict | None = None, timeout: float | None = None) -> dict:
        data = json.dumps(body or {}, ensure_ascii=False).encode("utf-8")
        req = urllib.request.Request(
            f"http://{self.host}:{self.port}{path}",
            data=data,
            method="POST",
            headers={"X-Token": self.token, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout or self.timeout) as r:
                return json.loads(r.read().decode("utf-8-sig"))
        except urllib.error.HTTPError as e:
            try:
                detail = json.loads(e.read().decode("utf-8-sig")).get("error", "")
            except Exception:
                detail = ""
            finally:
                e.close()
            raise AgentDeskError(f"{path} -> HTTP {e.code} {detail}".strip()) from e
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            raise AgentDeskError(f"{path} -> bridge unreachable on port {self.port}: {e}") from e

    # -- safety gate ---------------------------------------------------------
    def check(self) -> dict:
        """Run Test-AgentDesk.ps1 (read-only). Returns its JSON verdict."""
        script = Path(__file__).resolve().parent.parent / "src" / "Test-AgentDesk.ps1"
        cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script),
               "-Name", self.name, "-Root", self.root]
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=30,
                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        line = (p.stdout.strip().splitlines() or ["{}"])[-1]
        try:
            verdict = json.loads(line)
        except json.JSONDecodeError:
            verdict = {"inputReady": False, "error": (p.stderr or p.stdout).strip()[:300]}
        verdict["exit_code"] = p.returncode
        return verdict

    def require_ready(self) -> dict:
        v = self.check()
        if not v.get("inputReady") or v.get("exit_code") != 0:
            raise NotReady(f"desk {self.name} not ready: {json.dumps(v, ensure_ascii=False)}")
        return v

    # -- actions -------------------------------------------------------------
    def health(self) -> dict:
        return self.call("/health", timeout=10)

    def shot(self, name: str | None = None) -> dict:
        return self.call("/shot", {"name": name} if name else {})

    def move(self, x: int, y: int) -> dict:
        return self.call("/move", {"x": x, "y": y})

    def click(self, x: int, y: int, button: str = "left", count: int = 1, shot: bool = False) -> dict:
        return self.call("/click", {"x": x, "y": y, "button": button, "count": count, "shot": shot})

    def type(self, text: str) -> dict:
        return self.call("/type", {"text": text})

    def key(self, keys: str) -> dict:
        return self.call("/key", {"keys": keys})

    def scroll(self, clicks: int = -3, x: int | None = None, y: int | None = None) -> dict:
        body: dict = {"clicks": clicks}
        if x is not None and y is not None:
            body.update(x=x, y=y)
        return self.call("/scroll", body)

    def drag(self, x1: int, y1: int, x2: int, y2: int, ms: int = 900) -> dict:
        return self.call("/drag", {"x1": x1, "y1": y1, "x2": x2, "y2": y2, "ms": ms})

    def run(self, file: str, *args: str) -> dict:
        return self.call("/run", {"file": file, "args": list(args)})

    def exec(self, cmd: str, timeout: int = 60) -> dict:
        return self.call("/exec", {"cmd": cmd, "timeout": timeout}, timeout=timeout + 15)


def _build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="agentdesk", description="Drive an AgentDesk from the shell.")
    ap.add_argument("--desk", required=True, help="desk name, e.g. agent1")
    ap.add_argument("--root", default=DEFAULT_ROOT)
    ap.add_argument("--timeout", type=float, default=120.0)
    ap.add_argument("--no-check", action="store_true", help="skip the readiness gate (not recommended)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("health")
    sub.add_parser("check")
    s = sub.add_parser("shot"); s.add_argument("name", nargs="?")
    s = sub.add_parser("move"); s.add_argument("x", type=int); s.add_argument("y", type=int)
    s = sub.add_parser("click"); s.add_argument("x", type=int); s.add_argument("y", type=int)
    s.add_argument("--button", default="left"); s.add_argument("--count", type=int, default=1); s.add_argument("--shot", action="store_true")
    s = sub.add_parser("type"); s.add_argument("text")
    s = sub.add_parser("key"); s.add_argument("keys")
    s = sub.add_parser("scroll"); s.add_argument("clicks", type=int); s.add_argument("--x", type=int); s.add_argument("--y", type=int)
    s = sub.add_parser("drag")
    for k in ("x1", "y1", "x2", "y2"):
        s.add_argument(k, type=int)
    s.add_argument("--ms", type=int, default=900)
    s = sub.add_parser("run"); s.add_argument("file"); s.add_argument("args", nargs="*")
    s = sub.add_parser("exec"); s.add_argument("command"); s.add_argument("--exec-timeout", type=int, default=60)
    return ap


INPUT_COMMANDS = {"move", "click", "type", "key", "scroll", "drag", "run", "exec"}


def main(argv: list[str] | None = None) -> int:
    a = _build_parser().parse_args(argv)
    try:
        d = Desk.from_name(a.desk, a.root, a.timeout)
        if a.cmd == "check":
            v = d.check(); print(json.dumps(v, ensure_ascii=False)); return 0 if v.get("inputReady") else NOT_READY_EXIT
        if a.cmd in INPUT_COMMANDS and not a.no_check:
            d.require_ready()
        if a.cmd == "health": r = d.health()
        elif a.cmd == "shot": r = d.shot(a.name)
        elif a.cmd == "move": r = d.move(a.x, a.y)
        elif a.cmd == "click": r = d.click(a.x, a.y, a.button, a.count, a.shot)
        elif a.cmd == "type": r = d.type(a.text)
        elif a.cmd == "key": r = d.key(a.keys)
        elif a.cmd == "scroll": r = d.scroll(a.clicks, a.x, a.y)
        elif a.cmd == "drag": r = d.drag(a.x1, a.y1, a.x2, a.y2, a.ms)
        elif a.cmd == "run": r = d.run(a.file, *a.args)
        else: r = d.exec(a.command, a.exec_timeout)
    except NotReady as e:
        print(str(e), file=sys.stderr); return NOT_READY_EXIT
    except AgentDeskError as e:
        print(str(e), file=sys.stderr); return 1
    print(json.dumps(r, ensure_ascii=False))
    return 0 if r.get("ok", True) else 1


if __name__ == "__main__":
    sys.exit(main())
