"""Hermes's own browser, seen and driven from the phone.

The app asks for a picture of the page a few times a second and shows it. That is all, until the person taps Take
control. From then on their taps and typing go to the page, and every browser tool Hermes or a helper tries is
refused with a line telling it the person is driving. Control goes back when they hand it back, and by itself a
short while after the app stops asking, as it does when the phone is locked or the app is put away.

What this may reach, and how:
- Only the browsers Hermes drives. They are found where Hermes's config and folders say: the browser its
  browser.cdp_url points at on this computer, the copy of the person's profile it runs when set to use their own
  browser, the profile folder its config names, or the throwaway profiles it makes under its own cache folder.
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

try:
    from . import overlay
except ImportError:  # on its own, as the tests load it
    import overlay  # type: ignore

# How long control stays with the person after the app last asked for anything. The app asks several times a
# second while the view is open, so this is how soon a closed or locked phone gives the browser back.
LEASE = 45.0
# How long control stays with the person when they are looking and not touching. A phone left open on a table
# must not keep Hermes waiting all afternoon.
IDLE = 180.0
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
_stayed = 0.0
_lease: dict | None = None
_last: dict | None = None
_waiting: dict | None = None
_pages: dict[str, "Page"] = {}


class Wrong(Exception):
    """Something the app asked for can't be done. The words are for the person."""


def reset() -> None:
    global _lease, _last, _waiting
    with _lock:
        _lease = _last = _waiting = None
        _known.clear()
        for p in list(_pages.values()):
            p.close()
        _pages.clear()


# ---- who has it ----------------------------------------------------------------------------------------------------

def _stay(now: float, at_once: bool = False) -> None:
    """Hermes closes a browser it has not used for a couple of minutes. While the person is in it, Hermes is
    not using it, so without this the page would shut under their fingers in the middle of a sign-in. Hermes is
    told the browser is in use for as long as they hold it, and once more as they hand it back, so it has the
    usual while to get going again. If a later Hermes keeps this somewhere else, the view still works; the
    browser then only stays open as long as Hermes itself would keep it."""
    global _stayed
    if not at_once and now - _stayed < 10:
        return
    _stayed = now
    try:
        from browser import session as theirs, session_lifecycle as life  # Hermes's own, not this file
        with theirs._cleanup_lock:
            keys = list(theirs._session_last_activity)
        for key in keys:
            life.update_session_activity(key)
    except Exception:
        pass


def _left(now: float) -> float:
    """Seconds until control goes back by itself: when the app stops asking, or when nothing has been touched."""
    return min(_lease["until"], _lease["touched"] + IDLE) - now if _lease else 0.0


def who(now: float | None = None) -> str:
    with _lock:
        return "you" if _left(now or time.time()) > 0 else "hermes"


def take(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """The person takes the browser. Any earlier key stops working."""
    global _lease, _waiting
    now = now or time.time()
    with _lock:
        _lease = {"token": secrets.token_urlsafe(24), "until": now + LEASE, "touched": now}
        _waiting = None
        _stay(now, at_once=True)

    def clear():  # the person has the page: nothing of Hermes's is left on it
        for tab in _tabs(home or _home()):
            overlay.hide(tab, _page, remove=True)
    overlay.later(clear)
    with _lock:
        return {"control": "you", "token": _lease["token"], "seconds": LEASE, "idle_seconds": IDLE}


def renew(token, now: float | None = None, touch: bool = False) -> None:
    """Checks the key and keeps control with the person a while longer. Anything else is refused. Looking keeps
    it only so long; a touch starts that count again."""
    global _lease
    now = now or time.time()
    with _lock:
        if not _lease or now >= _lease["until"]:
            raise Wrong("Hermes has the browser. Tap Take control to use it yourself.")
        if not isinstance(token, str) or not secrets.compare_digest(token, _lease["token"]):
            raise Wrong("Control was taken from another screen. Tap Take control to use it here.")
        if now >= _lease["touched"] + IDLE:
            _lease = None
            raise Wrong("Control went back to Hermes after 3 minutes without a touch. Tap Take control to carry on.")
        _lease["until"] = now + LEASE
        if touch:
            _lease["touched"] = now
    _stay(now)


def give(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """The person hands the browser back. Says whether Hermes tried to use it meanwhile, so the app can offer to
    tell it to carry on. Handing back what has already gone back is not an error."""
    global _lease
    now = now or time.time()
    with _lock:
        held = _left(now) > 0
        if held:
            renew((params or {}).get("token"), now)
        _lease = None
    if held:
        _stay(now, at_once=True)
    return {"control": "hermes", "waiting": waiting(now)}


def hold(tool_name: str = "", args=None, session_id: str = "", now: float | None = None, **_) -> dict | None:
    """Before each tool Hermes runs. A browser tool is refused while the person has the browser. Otherwise it is
    only noted that Hermes is at work there, so the app can show its view without being asked to."""
    global _last, _waiting
    if tool_name not in TOOLS:
        return None
    now = now or time.time()
    if who(now) == "you":
        with _lock:  # which chat was turned away and how often, never what it was trying to do
            _waiting = {"session": str(session_id or ""), "count": (_waiting or {}).get("count", 0) + 1, "at": now}
        return {"action": "block", "message": HELD}
    with _lock:
        _last = {"session": str(session_id or ""), "at": now}
        _waiting = None  # it is back in the browser, so it is no longer waiting to hear
    what = overlay.describe(tool_name, args)
    overlay.later(lambda: _draw(args, what))
    return None


def _target(args) -> dict | None:
    """The tab a step works in: the one it names, or the one Hermes is on."""
    tabs = _tabs(_home())
    want = str((args or {}).get("target_id") or "") if isinstance(args, dict) else ""
    return next((t for t in tabs if t["tab"] == want), None) if want else (tabs[0] if tabs else None)


def _draw(args, what: dict) -> None:
    tab = _target(args)
    if tab is not None and who() != "you":
        overlay.show(tab, _page, what)


def stepped(tool_name: str = "", args=None, **_) -> None:
    """After a step: a page that loaded is drawn on again, since a new page starts without the overlay."""
    if tool_name not in TOOLS or who() == "you":
        return None
    what = overlay.describe(tool_name, args)
    if what.get("navigates"):
        def again():
            time.sleep(0.6)
            _draw(args, {"label": what["label"].replace("Opening", "Opened", 1)})
        overlay.later(again)
    return None


def quiet(after_ms: int = 2000) -> None:
    """The turn is over: the overlay fades out of every tab it is on."""
    def work():
        for tab in _tabs(_home()):
            if tab["id"] in overlay.shown():
                overlay.hide(tab, _page, after_ms)
    overlay.later(work)


def waiting(now: float | None = None) -> dict | None:
    """The chat whose browser steps were turned away and has not been back since. Old news after half an hour."""
    now = now or time.time()
    with _lock:
        if not _waiting or now - _waiting["at"] > 1800:
            return None
        return {"session": _waiting["session"], "count": _waiting["count"]}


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
    if block:
        return block.group(1)
    # Written on one line, as YAML also allows: browser: {cdp_url: "…", user_data_dir: …}
    flow = re.search(r"^browser:\s*\{(.*)\}\s*$", text, re.M)
    return "".join(f"  {x.strip()}\n" for x in flow.group(1).split(",")) if flow else ""


def profile(home: Path) -> Path | None:
    """The one profile every chat shares, when Hermes's config names one. A relative name is inside Hermes's own
    folder, as Hermes reads it."""
    named = re.search(r"^\s+user_data_dir:\s*['\"]?([^'\"\n#]+)", _config(home), re.M)
    if not named or not named.group(1).strip():
        return None
    place = Path(named.group(1).strip()).expanduser()
    return place if place.is_absolute() else home / place


def cdp(home: Path) -> tuple[int, str] | None:
    """The browser Hermes's config points it at with browser.cdp_url, when that is on this computer: its port, and
    the path of its DevTools door as the browser itself says it. Anything not on 127.0.0.1 or localhost is left
    alone."""
    m = re.search(r"^\s+cdp_url:\s*['\"]?([^'\"\n#]+)", _config(home), re.M)
    u = urlparse(m.group(1).strip()) if m else None
    if not u or u.hostname not in ("127.0.0.1", "localhost") or not u.port:
        return None
    if u.scheme in ("ws", "wss") and u.path.startswith("/devtools/browser/"):
        return u.port, u.path
    try:
        told = _ask(u.port, "version", timeout=2.0)
        path = urlparse(str(told.get("webSocketDebuggerUrl") or "")).path
    except (OSError, ValueError, AttributeError):
        return None
    return (u.port, path) if path.startswith("/devtools/browser/") else None


def doors(home: Path) -> list[tuple[int, str]]:
    """The DevTools doors of the browsers Hermes drives, the newest first: the one its config points it at, the
    copy of the person's profile it runs when set to use their own browser, its shared profile, or the throwaway
    profiles it makes per chat. Never the person's own browser window: Hermes doesn't drive that one."""
    found = {}
    pointed = cdp(home)
    if pointed:
        found[pointed] = time.time() + 1  # what Hermes is told to use comes first
    places = [p for p in (profile(home), home / "agent-browser-profile") if p]
    for folder in (home / "browser-profile", home / "cache" / "browser" / "chromium"):
        try:
            places += [p for p in folder.iterdir() if p.is_dir()]
        except OSError:
            pass
    for place in places:
        try:
            note = place / "DevToolsActivePort"
            port, path = note.read_text("utf-8").split()[:2]
            found[(int(port), path)] = max(found.get((int(port), path), 0), note.stat().st_mtime)
        except (OSError, ValueError):
            continue
    return sorted(found, key=found.get, reverse=True)


_known: dict[tuple[int, str], float] = {}


def _is(port: int, path: str, now: float | None = None) -> bool:
    """Whether the browser answering at this door is the one that wrote the note. A browser that died leaves its
    note behind, and its port can be handed to something else."""
    now = now or time.time()
    if now - _known.get((port, path), 0) < 15:
        return True
    try:
        told = _ask(port, "version", timeout=2.0)
    except (OSError, ValueError):
        return False
    if not isinstance(told, dict) or not str(told.get("webSocketDebuggerUrl") or "").endswith(path):
        return False
    _known[(port, path)] = now
    return True


def _title(tab: dict) -> str:
    """A page's title. Hermes marks the tab it is working in with a horse at the front, which is taken off."""
    title = str(tab.get("title") or "")
    return (title[1:].lstrip() if title[:1] == "\U0001F434" else title)[:120]


def site(url: str) -> str:
    """A page's site and nothing else: not its path, not what was typed into it."""
    try:
        u = urlparse(url)
        return (u.hostname or "") if u.scheme in ("http", "https") else ""
    except ValueError:
        return ""


# Straight to this computer. A proxy set for the rest of the system is never asked to carry a word of this.
_direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def _ask(port: int, what: str, timeout: float = 4.0):
    with _direct.open(urllib.request.Request(f"http://127.0.0.1:{port}/json/{what}", method="PUT"),
                      timeout=timeout) as r:
        body = r.read()
    try:
        return json.loads(body)
    except ValueError:
        return body.decode("utf-8", "replace")


def _tabs(home: Path) -> list[dict]:
    """Every tab of every browser Hermes has open. A tab's name here carries which browser it is in, and only a
    name from this list is ever acted on."""
    out = []
    for port, path in doors(home):
        if not _is(port, path):
            continue
        try:
            listed = _ask(port, "list")
        except (OSError, ValueError):
            continue
        for t in listed if isinstance(listed, list) else []:
            if isinstance(t, dict) and t.get("type") == "page" and t.get("id"):
                out.append({**t, "port": port, "tab": str(t["id"]), "id": f"{port}:{t['id']}"})
    return out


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


def _page(tab: dict) -> Page:
    """The connection to a tab, kept between pictures and dropped when nobody has asked for a while."""
    with _lock:
        for k, p in list(_pages.items()):
            if time.time() - p.used > 20 and k != tab["id"]:
                p.close()
                del _pages[k]
        p = _pages.get(tab["id"])
        if p is None:
            p = _pages[tab["id"]] = Page(tab["port"], tab["tab"])
        return p


def _drop(tab: str) -> None:
    with _lock:
        p = _pages.pop(tab, None)
    if p:
        p.close()


def _on(home: Path | None, tab=None) -> tuple[dict, list[dict]]:
    """The tab meant, and the tabs of the browser it is in. Says so plainly when there is nothing to show."""
    tabs = _tabs(home or _home())
    if not tabs:
        raise Wrong("Hermes’s browser isn’t open right now.")
    mine = tabs[0] if tab is None else next((t for t in tabs if t["id"] == tab), None)
    if mine is None:
        raise Wrong("That tab has closed.")
    return mine, [t for t in tabs if t["port"] == mine["port"]]


def _try(tab: str, work):
    """A tab's connection goes stale when the page crashes or the tab closes. One fresh try, then say so."""
    for attempt in (1, 2):
        try:
            return work()
        except (OSError, ValueError, struct.error) as ex:
            _drop(tab)
            if attempt == 2:
                raise Wrong("The browser didn’t answer. It may be busy, or the tab may have closed.") from ex


# What a tap landed in. `this` is what had focus before it. A field counts when the tap gave it focus or fell inside it,
# so a button pressed while some field keeps its focus is still only a button. Follows shadow roots and frames of the
# same site. Says what kind of field it is and never what is written in it.
_BEFORE = """(() => { let d = document, a = d.activeElement;
  for (;;) { if (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
    else if (a && a.tagName === 'IFRAME' && a.contentDocument) a = a.contentDocument.activeElement;
    else return a || d; } })()"""
_LANDED = """function (x, y) {
  let a, ox = 0, oy = 0;
  try { a = window.top.document.activeElement; } catch (e) { if (!document.hasFocus()) return null; a = document.activeElement; }
  for (;;) { if (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
    else if (a && a.tagName === 'IFRAME') {
      const r = a.getBoundingClientRect(); ox += r.left + a.clientLeft; oy += r.top + a.clientTop;
      if (!a.contentDocument) return { type: 'frame', x: x - ox, y: y - oy };
      a = a.contentDocument.activeElement; }
    else break; }
  if (!a || !a.tagName || !a.contentDocument && a.tagName !== 'INPUT' && a.tagName !== 'TEXTAREA') {
    let at = null; try { at = window.top.document.elementFromPoint(x, y); } catch (e) {}
    if (at && at.tagName === 'IFRAME' && !at.contentDocument) return { type: 'wait' }; }
  if (!a || !a.tagName) return null;
  const plain = ['button', 'submit', 'reset', 'checkbox', 'radio', 'file', 'image', 'color', 'range', 'hidden'];
  const input = a.tagName === 'INPUT' && !plain.includes(a.type);
  if (!(input || a.tagName === 'TEXTAREA' || a.isContentEditable) || a.readOnly || a.disabled) return null;
  const inside = [a, ...(a.labels || [])].some(e => { const r = e.getBoundingClientRect();
    return x >= r.left + ox && x <= r.right + ox && y >= r.top + oy && y <= r.bottom + oy; });
  if (!inside && (a === this || this === window)) return null;
  const say = v => String(v || '').slice(0, 80), out = { type: input ? a.type : 'text' };
  for (const k of ['name', 'id', 'autocomplete', 'inputmode', 'placeholder']) {
    const v = a.getAttribute(k); if (v) out[k] = say(v); }
  const label = a.getAttribute('aria-label') || (a.labels && a.labels[0] && a.labels[0].innerText);
  if (label) out.label = say(label);
  if (a.maxLength > 0) out.maxlength = a.maxLength;
  return out; }"""


def _focused(page: Page) -> str | None:
    """What has focus before a tap, as Chrome's own handle to it."""
    try:
        return (page.call("Runtime.evaluate", expression=_BEFORE, objectGroup="hermsight").get("result") or {}).get("objectId")
    except (OSError, ValueError, struct.error):
        return None


def _in_frame(tab: dict, x: float, y: float) -> dict | None:
    """A sign-in or payment box is often another site's page inside this one, which only Chrome can look into."""
    listed = _ask(tab["port"], "list")
    for t in listed if isinstance(listed, list) else []:
        if not isinstance(t, dict) or t.get("type") != "iframe" or not t.get("id"):
            continue
        frame = Page(tab["port"], str(t["id"]), timeout=2.0)
        try:
            got = frame.call("Runtime.evaluate", expression=f"({_LANDED}).call(window, {x:.1f}, {y:.1f})", returnByValue=True)
            field = (got.get("result") or {}).get("value")
            if isinstance(field, dict) and field.get("type") != "frame":
                return field
        finally:
            frame.close()
    return None


_LISTEN = """(() => { const stop = new AbortController(), o = { seen: false, stop: () => stop.abort() };
  addEventListener('mousemove', () => { o.seen = true; }, { capture: true, signal: stop.signal }); return o; })()"""


def _point(page: Page, tab: dict, x: float, y: float) -> None:
    """Puts the pointer where a tap is about to go. For a moment after another site's box has loaded, Chrome still
    gives what happens over it to the page around it, and a press then is lost. So the pointer is moved until the box
    itself has noticed. Moving it again is harmless; pressing again might not be."""
    def move():
        page.call("Input.dispatchMouseEvent", type="mouseMoved", x=x, y=y)
    move()
    boxes = []
    try:
        got = page.call("Runtime.evaluate", returnByValue=True, expression=(
            f"(() => {{ const e = document.elementFromPoint({x:.1f}, {y:.1f});"
            " return !!e && e.tagName === 'IFRAME' && !e.contentDocument; })()"))
        if (got.get("result") or {}).get("value") is not True:
            return
        listed = _ask(tab["port"], "list")
        for t in listed if isinstance(listed, list) else []:
            if isinstance(t, dict) and t.get("type") == "iframe" and t.get("id"):
                box = Page(tab["port"], str(t["id"]), timeout=2.0)
                boxes.append([box, None])
                boxes[-1][1] = (box.call("Runtime.evaluate", expression=_LISTEN).get("result") or {}).get("objectId")
        until = time.monotonic() + 1.0
        while boxes and time.monotonic() < until:
            move()
            for box, ear in boxes:
                if ear and (box.call("Runtime.callFunctionOn", objectId=ear, returnByValue=True,
                                     functionDeclaration="function () { return this.seen; }").get("result") or {}).get("value"):
                    return
            time.sleep(0.03)
    except (OSError, ValueError, struct.error):
        pass  # the box may have gone; the tap goes ahead as it would have
    finally:
        for box, ear in boxes:
            try:
                if ear:
                    box.call("Runtime.callFunctionOn", objectId=ear, functionDeclaration="function () { this.stop(); }")
            except (OSError, ValueError, struct.error):
                pass
            box.close()


def _landed(page: Page, tab: dict, before: str | None, x: float, y: float) -> dict | None:
    """The field a tap landed in, or None. The tap has already happened, so nothing here may raise: a raise would have
    it done again. A page that moves on to another address takes the old one's handle with it, which also means None."""
    if not before:
        return None
    try:
        framed = False
        # A page may move the focus itself a moment later, as a search button does. Another site's box runs in a
        # process of its own and, on a busy computer, takes longer to say it has the focus.
        for wait in (0, 0.15, 0.25, 0.4):
            if wait > 0.15 and not framed:
                break
            time.sleep(wait)
            got = page.call("Runtime.callFunctionOn", functionDeclaration=_LANDED, objectId=before, returnByValue=True,
                            arguments=[{"value": x}, {"value": y}])
            field = (got.get("result") or {}).get("value")
            if isinstance(field, dict) and field.get("type") == "frame":
                framed = True
                field = _in_frame(tab, float(field["x"]), float(field["y"]))
            elif isinstance(field, dict) and field.get("type") == "wait":
                framed, field = True, None
            if isinstance(field, dict):
                return field
        page.call("Runtime.releaseObjectGroup", objectGroup="hermsight")
    except Exception:  # whatever went wrong, the tap itself was fine
        pass
    return None


# ---- what the app asks for -----------------------------------------------------------------------------------------

def status(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """Whether there is a browser to look at, who has it, and its tabs by title and site."""
    now = now or time.time()
    out = {"open": False, "control": who(now), "tabs": [], "doing": doing(now)}
    out["waiting"] = waiting(now)
    with _lock:
        if _left(now) > 0:
            out["idle_left"] = int(_lease["touched"] + IDLE - now)
    try:
        tabs = _tabs(home or _home())
    except Wrong as ex:
        return {**out, "why": str(ex)}
    out["open"] = bool(tabs)
    out["tabs"] = [{"id": t["id"], "title": _title(t), "site": site(str(t.get("url") or ""))}
                   for t in tabs]
    return out


def frame(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """A picture of one tab as it is now, small enough to send a few times a second."""
    q = params or {}
    tab, _ = _on(home, q.get("tab"))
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
        page = _page(tab)
        view = page.call("Page.getLayoutMetrics").get("cssVisualViewport") or {}
        w, h = float(view.get("clientWidth") or 0), float(view.get("clientHeight") or 0)
        if w < 1 or h < 1:
            raise OSError("the page has no size yet")
        scale = min(1.0, width / w)
        shot = page.call("Page.captureScreenshot", format="jpeg", quality=quality, optimizeForSpeed=True, clip={
            "x": float(view.get("pageX") or 0), "y": float(view.get("pageY") or 0), "width": w, "height": h,
            "scale": scale})
        return {"jpeg": shot["data"], "width": int(w * scale), "height": int(h * scale), "view_width": int(w),
                "view_height": int(h)}
    return {**_try(tab["id"], shoot), "tab": tab["id"], "title": _title(tab), "doing": overlay.said(tab["id"]),
            "site": site(str(tab.get("url") or "")), "control": who(now), "at": int((now or time.time()) * 1000),
            "idle_left": _idle_left(now)}


def _idle_left(now: float | None) -> int | None:
    now = now or time.time()
    with _lock:
        return int(_lease["touched"] + IDLE - now) if _left(now) > 0 else None


def _share(v, name: str) -> float:
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not 0 <= v <= 1:
        raise Wrong(f"A touch needs a place on the page ({name} from 0 to 1).")
    return float(v)


def act(params=None, home: Path | None = None, now: float | None = None) -> dict:
    """One thing the person did on the picture, passed to the page. Refused unless they hold the browser."""
    q = params or {}
    renew(q.get("token"), now, touch=True)
    do = q.get("do")
    if do not in ("tap", "scroll", "text", "key", "back", "forward", "reload", "switch", "close"):
        raise Wrong("The app asked for something the browser view doesn’t do.")
    tab, tabs = _on(home, q.get("tab"))
    tid = tab["id"]
    if do == "switch":
        _ask(tab["port"], f"activate/{tab['tab']}")
        return {"ok": True, "tab": tid}
    if do == "close":
        if len(tabs) <= 1:
            raise Wrong("That is the browser’s last tab. It stays, so the browser keeps a window.")
        _drop(tid)
        _ask(tab["port"], f"close/{tab['tab']}")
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
        page = _page(tab)
        if do in ("tap", "scroll"):
            view = page.call("Page.getLayoutMetrics").get("cssVisualViewport") or {}
            px, py = x * float(view.get("clientWidth") or 0), y * float(view.get("clientHeight") or 0)
            if do == "tap":
                before = _focused(page)
                _point(page, tab, px, py)
                for kind in ("mousePressed", "mouseReleased"):
                    page.call("Input.dispatchMouseEvent", type=kind, x=px, y=py, button="left", clickCount=1)
                return {"ok": True, "focus": _landed(page, tab, before, px, py)}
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
    ctx.register_hook("post_tool_call", stepped)
