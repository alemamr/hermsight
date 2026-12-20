#!/usr/bin/env python3
"""Closes the tabs Hermes's own browser no longer needs, and leaves the browser open.

With a visible browser window, Hermes does not close a task's tabs when the task ends; it leaves that to a timer
that also quits the browser. Keep the timer long so the browser stays, and the tabs pile up: every helper opens one
and a helper that fails or is cut off never closes it.

This looks at Hermes's browser only (the one whose profile folder is named in Hermes's config), and closes a tab when:

  * the helper that owns it has done nothing for an hour (the helper is stopped too),
  * it is blank and has been for ten minutes, with nothing using it,
  * nothing is attached to it and its address has not changed for an hour.

It never closes the last tab, never quits the browser, and never looks at any other browser. A tab it cannot
account for is left alone. While Hermes is waiting on the person (an approval or a question in the last two hours)
nothing is closed for being idle, because the page may be what the answer is for. Every close is written to
`<hermes home>/logs/tab-sweep.log` with its reason.

    python3 tab_sweep.py              run once
    python3 tab_sweep.py --dry-run    say what it would do, and do nothing
    python3 tab_sweep.py --quiet      say something only when a tab was closed (for a schedule that reports output)
    python3 tab_sweep.py --silent     say nothing; the log still records every close

Standard library only.
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import re
import signal
import socket
import struct
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

BLANK = ("", "about:blank", "chrome://newtab/", "chrome://new-tab-page/")
MARK = "browser_harness.daemon"


# ---- what to do ---------------------------------------------------------------------------------------------------

def decide(pages: list[dict], helpers: list[dict], seen: dict, now: float, *, waiting: bool,
           idle_s: float = 3600, blank_s: float = 600) -> list[dict]:
    """What to close and stop, and why. `pages` are the browser's tabs ({id, url, attached}); `helpers` are the
    browser helpers attached to this browser ({pid, name, tab, last}: `last` is when it last did anything, None if
    that can't be told); `seen` is what the last run recorded for each tab ({first, url, changed})."""
    out: list[dict] = []
    left = len(pages)
    by_id = {p["id"]: p for p in pages}
    owned = {h["tab"]: h for h in helpers if h.get("tab")}

    def hours(s: float) -> str:
        m = round(s / 60)
        return f"{m} min" if m < 120 else f"{round(m / 60)} h"

    def close(tab: str, why: str) -> bool:
        nonlocal left
        if tab not in by_id or left <= 1 or any(a["do"] == "close" and a["tab"] == tab for a in out):
            return False
        out.append({"do": "close", "tab": tab, "url": by_id[tab].get("url", ""), "why": why})
        left -= 1
        return True

    # A helper that has done nothing for an hour is finished, whatever became of the task that started it.
    for h in sorted(helpers, key=lambda h: h.get("last") or now):
        last = h.get("last")
        if last is None or waiting or now - last < idle_s:
            continue
        why = f"its helper “{h['name']}” has done nothing for {hours(now - last)}"
        tab = h.get("tab")
        if tab and tab in by_id and not close(tab, why):
            continue  # the last tab: the helper keeps it, and the browser keeps a window
        out.append({"do": "stop", "pid": h["pid"], "name": h["name"], "why": f"nothing done for {hours(now - last)}"})

    for p in pages:
        tab = p["id"]
        if tab in owned:
            continue  # a helper's own tab is judged by what the helper is doing, above
        s = seen.get(tab) or {}
        changed = s.get("changed", now)
        if p.get("url", "") in BLANK:
            # Counted from when it went blank, not from when the tab was opened: a tab that is between two pages
            # reads as blank for a moment, however long it has been open.
            if not p.get("attached") and now - changed >= blank_s:
                close(tab, f"blank for {hours(now - changed)} with nothing using it")
        elif p.get("attached"):
            continue  # something is attached that can't be identified from here: leave it
        elif not waiting and now - changed >= idle_s:
            close(tab, f"nothing attached and no change for {hours(now - changed)}")
    return out


def remember(pages: list[dict], seen: dict, now: float) -> dict:
    """Each tab's first sighting and when its address last changed. Tabs that are gone are forgotten."""
    out = {}
    for p in pages:
        s = dict(seen.get(p["id"]) or {"first": now, "url": p.get("url", ""), "changed": now})
        if s.get("url") != p.get("url", ""):
            s["url"], s["changed"] = p.get("url", ""), now
        out[p["id"]] = s
    return out


# ---- the browser ---------------------------------------------------------------------------------------------------

class Browser:
    """Just enough of a WebSocket client to ask Chrome which tabs it has and to close one."""

    def __init__(self, port: int, path: str, timeout: float = 5.0):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\n"
                        f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        self.f = self.s.makefile("rb")
        if b"101" not in self.f.readline():
            raise OSError("the browser refused the connection")
        while self.f.readline().strip():
            pass
        self.n = 0

    def _send(self, op: int, data: bytes) -> None:
        mask, n = os.urandom(4), len(data)
        head = bytes([0x80 | op]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n)
                                    if n < 65536 else bytes([0x80 | 127]) + struct.pack(">Q", n))
        self.s.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _read(self) -> str:
        text = b""
        while True:
            a, b = self.f.read(2)
            n = b & 127
            n = struct.unpack(">H", self.f.read(2))[0] if n == 126 else struct.unpack(">Q", self.f.read(8))[0] if n == 127 else n
            data = self.f.read(n)
            if a & 15 == 9:
                self._send(10, data)
            elif a & 15 == 8:
                raise OSError("the browser closed the connection")
            elif a & 15 in (0, 1):
                text += data
                if a & 0x80:
                    return text.decode("utf-8", "replace")

    def call(self, method: str, **params) -> dict:
        self.n += 1
        self._send(1, json.dumps({"id": self.n, "method": method, "params": params}).encode())
        while True:
            m = json.loads(self._read())
            if m.get("id") == self.n:
                if "error" in m:
                    raise OSError(str(m["error"].get("message", "refused")))
                return m.get("result") or {}

    def pages(self) -> list[dict]:
        return [{"id": t["targetId"], "url": t.get("url", ""), "title": t.get("title", ""), "attached": bool(t.get("attached"))}
                for t in self.call("Target.getTargets").get("targetInfos", []) if t.get("type") == "page"]

    def close(self) -> None:
        # The reader keeps the connection open for as long as it lives, so it is closed too. Until both are, the
        # browser goes on counting whatever this connection was attached to as held.
        for part in (self.f, self.s):
            try:
                part.close()
            except OSError:
                pass


def endpoint(profile: Path) -> tuple[int, str] | None:
    """Where Chrome says its own DevTools door is. No file means that browser isn't running."""
    try:
        port, path = (profile / "DevToolsActivePort").read_text("utf-8").split()[:2]
        return int(port), path
    except (OSError, ValueError):
        return None


# ---- the helpers ---------------------------------------------------------------------------------------------------

def _dirs(env: dict) -> tuple[Path, Path]:
    home = Path(env.get("BH_HOME") or env.get("BROWSER_HARNESS_HOME")
                or (Path(env["XDG_CONFIG_HOME"]) / "browser-harness" if env.get("XDG_CONFIG_HOME")
                    else Path(env.get("HOME") or Path.home()) / ".config" / "browser-harness")).expanduser()
    tmp = Path(env["BH_TMP_DIR"]).expanduser() if env.get("BH_TMP_DIR") else home / "tmp"
    run = Path(env.get("BH_RUNTIME_DIR") or env.get("BH_TMP_DIR")).expanduser() if (
        env.get("BH_RUNTIME_DIR") or env.get("BH_TMP_DIR")) else home / "runtime"
    return tmp, run


def _first(paths: list[Path]) -> Path | None:
    return next((p for p in paths if p.exists()), None)


def current_tab(sock: Path, timeout: float = 1.5) -> str | None:
    """The helper's own answer to "which tab are you on?"."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
            c.settimeout(timeout)
            c.connect(str(sock))
            c.sendall(b'{"meta": "current_tab"}\n')
            data = b""
            while not data.endswith(b"\n") and len(data) < 1 << 16:
                chunk = c.recv(1 << 12)
                if not chunk:
                    break
                data += chunk
        tab = json.loads(data or b"{}").get("targetId")
        return tab if isinstance(tab, str) and tab else None
    except (OSError, ValueError):
        return None


def helpers(port: int) -> list[dict]:
    """The browser helpers attached to the browser on `port`: who they are, which tab each is on, and when each
    last did anything (the time its own log was last written)."""
    try:
        listing = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    out = []
    for line in listing.splitlines():
        if MARK not in line:
            continue
        pid = line.split(None, 1)[0]
        try:
            full = subprocess.run(["ps", "eww", "-o", "command=", "-p", pid], capture_output=True, text=True, timeout=10).stdout
        except (OSError, subprocess.SubprocessError):
            continue
        env = dict(m.groups() for m in re.finditer(r"(?:^|\s)((?:BU|BH|XDG)_[A-Z_]+|HOME|BROWSER_HARNESS_HOME)=(\S*)", full))
        where = re.search(r"127\.0\.0\.1:(\d+)|localhost:(\d+)", env.get("BU_CDP_WS", ""))
        name = env.get("BU_NAME", "")
        if not where or int(where.group(1) or where.group(2)) != port or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", name):
            continue  # another browser's helper, or one that can't be identified
        tmp, run = _dirs(env)
        log = _first([tmp / f"bu-{name}.log", tmp / "bu.log"])
        sock = _first([run / f"bu-{name}.sock", run / "bu.sock"])
        out.append({"pid": int(pid), "name": name, "tab": current_tab(sock) if sock else None,
                    "last": log.stat().st_mtime if log else None})
    return out


# ---- Hermes --------------------------------------------------------------------------------------------------------

def profile_folder(home: Path) -> Path:
    """The folder Hermes keeps its own browser's profile in, as its config names it."""
    try:
        text = (home / "config.yaml").read_text("utf-8")
        block = re.search(r"^browser:\n((?:[ \t].*\n|\n)+)", text, re.M)
        named = re.search(r"^\s+user_data_dir:\s*['\"]?([^'\"\n#]+)", block.group(1), re.M) if block else None
        if named and named.group(1).strip():
            return Path(named.group(1).strip()).expanduser()
    except OSError:
        pass
    return home / "agent-browser-profile"


def waiting_on_the_person(home: Path, now: float, within_s: float = 7200) -> bool:
    """True when Hermes asked for an approval or an answer recently. The page it has open may be what that is for."""
    try:
        lines = (home / "hermsight" / "inbox.jsonl").read_text("utf-8", "replace").splitlines()[-200:]
    except OSError:
        return False
    for line in reversed(lines):
        try:
            e = json.loads(line)
            at = datetime.fromisoformat(str(e.get("ts"))).timestamp()
        except (ValueError, TypeError):
            continue
        if now - at > within_s:
            return False
        if e.get("kind") in ("approval", "question") or e.get("ask") is True:
            return True
    return False


def where_it_was(url: str) -> str:
    """The site a tab was on, for the log. Never the whole address: that can hold what was typed into a form."""
    if url in BLANK:
        return "a blank page"
    m = re.match(r"^([a-z][a-z0-9+.-]*):(?://([^/?#]*))?", url)
    if m and m.group(2):
        return m.group(2).split("@")[-1]
    return f"a page of the browser’s own ({m.group(1)})" if m else "a page"


def sweep(home: Path, *, dry: bool = False, now: float | None = None, idle_s: float = 3600, blank_s: float = 600,
          find_helpers=helpers, say=print) -> list[dict]:
    now = now or time.time()
    where = endpoint(profile_folder(home))
    if where is None:
        say("Hermes's browser isn't running. Nothing to do.")
        return []
    state_file = home / "hermsight" / "tab-sweep.json"
    try:
        seen = json.loads(state_file.read_text("utf-8")).get("tabs", {})
    except (OSError, ValueError):
        seen = {}
    try:
        browser = Browser(*where)
    except OSError as ex:
        say(f"Couldn't reach Hermes's browser ({ex}). Nothing done.")
        return []
    done: list[dict] = []
    try:
        pages = browser.pages()
        seen = remember(pages, seen, now)
        waiting = waiting_on_the_person(home, now)
        plan = decide(pages, find_helpers(where[0]), seen, now, waiting=waiting, idle_s=idle_s, blank_s=blank_s)
        stamp = datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")
        lines = []
        for a in plan:
            try:
                if a["do"] == "close":
                    if not dry:
                        browser.call("Target.closeTarget", targetId=a["tab"])
                    site = where_it_was(a["url"])
                    lines.append(f"{stamp} {'would close' if dry else 'closed'} a tab on {site}: {a['why']}")
                else:
                    if not dry:
                        os.kill(a["pid"], signal.SIGTERM)
                    lines.append(f"{stamp} {'would stop' if dry else 'stopped'} the helper “{a['name']}”: {a['why']}")
                done.append(a)
            except OSError as ex:
                lines.append(f"{stamp} could not {a['do']} ({ex})")
        kept = len(pages) - sum(1 for a in done if a["do"] == "close")
        if not lines:
            lines.append(f"{stamp} nothing to close: {len(pages)} tab(s) open" + (", and Hermes is waiting on you" if waiting else ""))
        else:
            lines.append(f"{stamp} {kept} tab(s) left open")
        for line in lines:
            say(line)
        if not dry:
            for a in done:
                if a["do"] == "close":
                    seen.pop(a["tab"], None)
            state_file.parent.mkdir(parents=True, exist_ok=True)
            state_file.write_text(json.dumps({"tabs": seen}), "utf-8")
            log = home / "logs" / "tab-sweep.log"
            log.parent.mkdir(parents=True, exist_ok=True)
            keep = (log.read_text("utf-8", "replace").splitlines()[-2000:] if log.exists() else []) + lines
            log.write_text("\n".join(keep) + "\n", "utf-8")
    finally:
        browser.close()
    return done


def main() -> int:
    p = argparse.ArgumentParser(description="Close the tabs Hermes's own browser no longer needs.")
    p.add_argument("--home", default=os.environ.get("HERMES_HOME") or str(Path.home() / ".hermes"))
    p.add_argument("--dry-run", action="store_true", help="say what would be closed, and close nothing")
    p.add_argument("--idle-minutes", type=float, default=60)
    p.add_argument("--blank-minutes", type=float, default=10)
    p.add_argument("--quiet", action="store_true", help="print only when something was closed or stopped")
    p.add_argument("--silent", action="store_true", help="print nothing; the log still records every close")
    a = p.parse_args()
    said: list[str] = []
    done = sweep(Path(a.home).expanduser(), dry=a.dry_run, idle_s=a.idle_minutes * 60, blank_s=a.blank_minutes * 60,
                 say=said.append)
    if not a.silent and (done or not a.quiet):
        print("\n".join(said))
    return 0


if __name__ == "__main__":
    sys.exit(main())
