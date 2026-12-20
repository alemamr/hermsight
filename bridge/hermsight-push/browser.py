"""Hermes's own browser, seen and driven from the phone.

The app asks for a picture of the page a few times a second and shows it. That is all, until the person taps Take
control. From then on their taps and typing go to the page, and every browser tool Hermes or a helper tries is
refused with a line telling it the person is driving. Control goes back when they hand it back, and by itself a
short while after the app stops asking, as it does when the phone is locked or the app is put away.

What this may reach, and how:
- Only the browser Hermes runs for itself, found through the profile folder Hermes's own config names. If Hermes
  has been set to use the person's own Chrome profile, there is no view of it and no control.
- Only on this computer: the browser's DevTools door on 127.0.0.1. That door is never opened to anything else.
- Only for the app: these are plugin calls on the gateway's own signed-in connection. Nothing here goes through
  the alert relay, and nothing is written to disk. A picture lives until the next one replaces it on the phone.
"""
from __future__ import annotations

import base64
import json
import os
import re
import secrets
import socket
import struct
import threading
import time
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

# How long control stays with the person after the app last asked for anything. The app asks several times a
# second while the view is open, so this is how soon a closed or locked phone gives the browser back.
LEASE = 45.0
# Hermes's tools that drive the browser. These wait while the person has it.
TOOLS = ("browser_exec", "browser_cdp", "browser_dialog", "browser_vault")
KEYS = {"Enter": 13, "Backspace": 8, "Tab": 9, "Escape": 27, "Delete": 46, "ArrowLeft": 37, "ArrowUp": 38,
        "ArrowRight": 39, "ArrowDown": 40}
# Said as fact, not as orders: Hermes hands a browser tool's result to the model marked as outside content, which a
# model is told not to take instructions from. That this call did nothing is true whatever the model makes of it.
HELD = ("Refused, and nothing was done to the page: the person is using the browser themselves from their phone right "
        "now. Every browser tool stays refused until they hand it back, so trying again will not help. They will say "
        "in this chat when to carry on.")

_lock = threading.RLock()
_lease: dict | None = None
_last: dict | None = None
_pages: dict[str, "Page"] = {}


class Wrong(Exception):
    """Something the app asked for can't be done. The words are for the person."""


def reset() -> None:
    global _lease, _last
    with _lock:
        _lease = _last = None
        for p in list(_pages.values()):
            p.close()
        _pages.clear()


# ---- who has it ----------------------------------------------------------------------------------------------------

def who(now: float | None = None) -> str:
    with _lock:
        return "you" if _lease and (now or time.time()) < _lease["until"] else "hermes"


def take(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """The person takes the browser. Any earlier key stops working."""
    global _lease
    now = now or time.time()
    with _lock:
        _lease = {"token": secrets.token_urlsafe(24), "until": now + LEASE}
        return {"control": "you", "token": _lease["token"], "seconds": LEASE}


def renew(token, now: float | None = None) -> None:
    """Checks the key and keeps control with the person a while longer. Anything else is refused."""
    now = now or time.time()
    with _lock:
        if not _lease or now >= _lease["until"]:
            raise Wrong("Hermes has the browser. Tap Take control to use it yourself.")
        if not isinstance(token, str) or not secrets.compare_digest(token, _lease["token"]):
            raise Wrong("Control was taken from another screen. Tap Take control to use it here.")
        _lease["until"] = now + LEASE


def give(params=None, home: Path | None = None, now: float | None = None) -> dict:
    global _lease
    renew((params or {}).get("token"), now)
    with _lock:
        _lease = None
    return {"control": "hermes"}


def hold(tool_name: str = "", args=None, session_id: str = "", now: float | None = None, **_) -> dict | None:
    """Before each tool Hermes runs. A browser tool is refused while the person has the browser. Otherwise it is
    only noted that Hermes is at work there, so the app can show its view without being asked to."""
    global _last
    if tool_name not in TOOLS:
        return None
    now = now or time.time()
    if who(now) == "you":
        return {"action": "block", "message": HELD}
    with _lock:
        _last = {"session": str(session_id or ""), "at": now}
    return None


def doing(now: float | None = None) -> dict | None:
    """Whether Hermes has used the browser lately, and in which chat. Never what it did there."""
    now = now or time.time()
    with _lock:
        if not _last or now - _last["at"] > 600:
            return None
        return {"session": _last["session"], "seconds_ago": int(now - _last["at"])}


# ---- finding the browser -------------------------------------------------------------------------------------------

def _home() -> Path:
    from . import delivery
    return delivery.home()


def _config(home: Path) -> str:
    try:
        text = (home / "config.yaml").read_text("utf-8")
    except OSError:
        return ""
    block = re.search(r"^browser:\n((?:[ \t].*\n|\n)+)", text + "\n", re.M)
    return block.group(1) if block else ""


def profile(home: Path) -> Path:
    named = re.search(r"^\s+user_data_dir:\s*['\"]?([^'\"\n#]+)", _config(home), re.M)
    return Path(named.group(1).strip()).expanduser() if named and named.group(1).strip() else home / "agent-browser-profile"


def door(home: Path) -> tuple[int, str] | None:
    """The DevTools door of Hermes's own browser, or None when it isn't running. Never the person's own Chrome."""
    if re.search(r"^\s+use_real_profile:\s*(true|yes|on)\s*$", _config(home), re.M | re.I):
        raise Wrong("Hermes is set to use your own Chrome profile, so there is no view of it here. "
                    "The view only ever shows the browser Hermes keeps for itself.")
    try:
        port, path = (profile(home) / "DevToolsActivePort").read_text("utf-8").split()[:2]
        return int(port), path
    except (OSError, ValueError):
        return None


def site(url: str) -> str:
    """A page's site and nothing else: not its path, not what was typed into it."""
    try:
        u = urlparse(url)
        return (u.hostname or "") if u.scheme in ("http", "https") else ""
    except ValueError:
        return ""


def _ask(port: int, what: str, timeout: float = 4.0):
    with urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}/json/{what}", method="PUT"),
                                timeout=timeout) as r:
        body = r.read()
    try:
        return json.loads(body)
    except ValueError:
        return body.decode("utf-8", "replace")


def _tabs(port: int) -> list[dict]:
    try:
        listed = _ask(port, "list")
    except OSError:
        return []
    return [t for t in listed if isinstance(t, dict) and t.get("type") == "page"] if isinstance(listed, list) else []


class Page:
    """A connection to one tab: enough of a WebSocket client to ask Chrome for a picture and pass on a tap."""

    def __init__(self, port: int, tab: str, timeout: float = 6.0):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f"GET /devtools/page/{tab} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\n"
                        f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        self.f = self.s.makefile("rb")
        if b"101" not in self.f.readline():
            raise OSError("the browser refused the connection")
        while self.f.readline().strip():
            pass
        self.n, self.used, self.lock = 0, time.time(), threading.Lock()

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
        with self.lock:
            self.n += 1
            self.used = time.time()
            self._send(1, json.dumps({"id": self.n, "method": method, "params": params}).encode())
            while True:
                m = json.loads(self._read())
                if m.get("id") == self.n:
                    if "error" in m:
                        raise OSError(str(m["error"].get("message", "refused")))
                    return m.get("result") or {}

    def close(self) -> None:
        for part in (self.f, self.s):
            try:
                part.close()
            except OSError:
                pass


def _page(port: int, tab: str) -> Page:
    """The connection to a tab, kept between pictures and dropped when nobody has asked for a while."""
    with _lock:
        for k, p in list(_pages.items()):
            if time.time() - p.used > 20 and k != tab:
                p.close()
                del _pages[k]
        p = _pages.get(tab)
        if p is None:
            p = _pages[tab] = Page(port, tab)
        return p


def _drop(tab: str) -> None:
    with _lock:
        p = _pages.pop(tab, None)
    if p:
        p.close()


def _on(home: Path | None, tab=None) -> tuple[int, dict, list[dict]]:
    """The browser's door, the tab meant, and all its tabs. Says so plainly when there is nothing to show."""
    where = door(home or _home())
    tabs = _tabs(where[0]) if where else []
    if not where or not tabs:
        raise Wrong("Hermes’s browser isn’t open right now.")
    if tab is None:
        return where[0], tabs[0], tabs
    for t in tabs:
        if t.get("id") == tab:
            return where[0], t, tabs
    raise Wrong("That tab has closed.")


def _try(tab: str, work):
    """A tab's connection goes stale when the page crashes or the tab closes. One fresh try, then say so."""
    for attempt in (1, 2):
        try:
            return work()
        except (OSError, ValueError, struct.error) as ex:
            _drop(tab)
            if attempt == 2:
                raise Wrong("The browser didn’t answer. It may be busy, or the tab may have closed.") from ex


# ---- what the app asks for -----------------------------------------------------------------------------------------

def status(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """Whether there is a browser to look at, who has it, and its tabs by title and site."""
    now = now or time.time()
    out = {"open": False, "control": who(now), "tabs": [], "doing": doing(now)}
    with _lock:
        if _lease and now < _lease["until"]:
            out["seconds_left"] = int(_lease["until"] - now)
    try:
        where = door(home or _home())
    except Wrong as ex:
        return {**out, "why": str(ex)}
    tabs = _tabs(where[0]) if where else []
    out["open"] = bool(tabs)
    out["tabs"] = [{"id": t["id"], "title": str(t.get("title") or "")[:120], "site": site(str(t.get("url") or ""))}
                   for t in tabs if t.get("id")]
    return out


def frame(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """A picture of one tab as it is now, small enough to send a few times a second."""
    q = params or {}
    port, tab, _ = _on(home, q.get("tab"))
    width = q.get("width") if isinstance(q.get("width"), int) and not isinstance(q.get("width"), bool) else 720
    width = max(160, min(1600, width))
    quality = q.get("quality") if isinstance(q.get("quality"), int) and not isinstance(q.get("quality"), bool) else 55
    quality = max(20, min(90, quality))
    if q.get("token"):
        try:  # the person is driving and the view is open: that keeps the browser theirs
            renew(q.get("token"), now)
        except Wrong:
            pass

    def shoot():
        page = _page(port, tab["id"])
        view = page.call("Page.getLayoutMetrics").get("cssVisualViewport") or {}
        w, h = float(view.get("clientWidth") or 0), float(view.get("clientHeight") or 0)
        if w < 1 or h < 1:
            raise OSError("the page has no size yet")
        scale = min(1.0, width / w)
        shot = page.call("Page.captureScreenshot", format="jpeg", quality=quality, optimizeForSpeed=True, clip={
            "x": float(view.get("pageX") or 0), "y": float(view.get("pageY") or 0), "width": w, "height": h,
            "scale": scale})
        return {"jpeg": shot["data"], "width": int(w * scale), "height": int(h * scale)}
    return {**_try(tab["id"], shoot), "tab": tab["id"], "title": str(tab.get("title") or "")[:120],
            "site": site(str(tab.get("url") or "")), "control": who(now), "at": int((now or time.time()) * 1000)}


def _share(v, name: str) -> float:
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not 0 <= v <= 1:
        raise Wrong(f"A touch needs a place on the page ({name} from 0 to 1).")
    return float(v)


def act(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """One thing the person did on the picture, passed to the page. Refused unless they hold the browser."""
    q = params or {}
    renew(q.get("token"), now)
    do = q.get("do")
    if do not in ("tap", "scroll", "text", "key", "back", "forward", "reload", "switch", "close"):
        raise Wrong("The app asked for something the browser view doesn’t do.")
    port, tab, tabs = _on(home, q.get("tab"))
    tid = tab["id"]
    if do == "switch":
        _ask(port, f"activate/{tid}")
        return {"ok": True, "tab": tid}
    if do == "close":
        if len(tabs) <= 1:
            raise Wrong("That is the browser’s last tab. It stays, so the browser keeps a window.")
        _drop(tid)
        _ask(port, f"close/{tid}")
        return {"ok": True}
    if do == "text":
        text = q.get("text")
        if not isinstance(text, str) or not text or len(text) > 2000:
            raise Wrong("Type up to 2,000 characters at a time.")
    if do == "key" and q.get("key") not in KEYS:
        raise Wrong("That key isn’t one the browser view sends.")
    if do in ("tap", "scroll"):
        x, y = _share(q.get("x"), "x"), _share(q.get("y"), "y")

    def work():
        page = _page(port, tid)
        if do in ("tap", "scroll"):
            view = page.call("Page.getLayoutMetrics").get("cssVisualViewport") or {}
            px, py = x * float(view.get("clientWidth") or 0), y * float(view.get("clientHeight") or 0)
            if do == "tap":
                page.call("Input.dispatchMouseEvent", type="mouseMoved", x=px, y=py)
                for kind in ("mousePressed", "mouseReleased"):
                    page.call("Input.dispatchMouseEvent", type=kind, x=px, y=py, button="left", clickCount=1)
            else:
                dy = q.get("dy")
                dy = float(dy) if isinstance(dy, (int, float)) and not isinstance(dy, bool) else 0.0
                page.call("Input.dispatchMouseEvent", type="mouseWheel", x=px, y=py, deltaX=0,
                          deltaY=max(-3000.0, min(3000.0, dy)))
        elif do == "text":
            page.call("Input.insertText", text=q["text"])
        elif do == "key":
            key, code = q["key"], KEYS[q["key"]]
            more = {"text": "\r"} if key == "Enter" else {}
            page.call("Input.dispatchKeyEvent", type="keyDown" if more else "rawKeyDown", key=key, code=key,
                      windowsVirtualKeyCode=code, nativeVirtualKeyCode=code, **more)
            page.call("Input.dispatchKeyEvent", type="keyUp", key=key, code=key, windowsVirtualKeyCode=code,
                      nativeVirtualKeyCode=code)
        elif do == "reload":
            page.call("Page.reload")
        else:
            h = page.call("Page.getNavigationHistory")
            entries, at = h.get("entries") or [], int(h.get("currentIndex") or 0)
            to = at - 1 if do == "back" else at + 1
            if not 0 <= to < len(entries):
                raise Wrong("There is no page to go back to." if do == "back" else "There is no page to go forward to.")
            page.call("Page.navigateToHistoryEntry", entryId=entries[to]["id"])
        return {"ok": True}
    return _try(tid, work)


# ---- joining Hermes ------------------------------------------------------------------------------------------------

def _rpc(work):
    """A call from the app. What can't be done comes back as words for the person, not as a crash."""
    def run(params=None, *, session_id=None, **_):
        try:
            return work(params if isinstance(params, dict) else {})
        except Wrong as ex:
            return {"error": str(ex)}
        except OSError:
            return {"error": "The browser didn’t answer. It may be busy, or it may have closed."}
    return run


def register(ctx) -> None:
    for name, work in (("status", status), ("frame", frame), ("take", take), ("give", give), ("act", act)):
        ctx.register_rpc(f"browser.{name}", _rpc(work))
    ctx.register_hook("pre_tool_call", hold)
