"""What Hermes is doing, shown in the page it is doing it in.

Hermes drives its Chrome through DevTools: it opens pages and reads them without moving any pointer, so nothing on
screen says it is there. While it works in a tab, this draws over that tab a soft glow around the edge, a small
label at the bottom saying what it is doing, and a dot that moves to each place it clicks or types, with a ripple
on a click. The phone's live view is a picture of the same tab, so the phone shows it too.

It lives in a shadow root on the page's root element, outside the page's body: it takes no clicks, moves nothing,
and isn't in the text or the buttons Hermes reads from the page. It goes when the turn ends, and at once when the
person takes the browser. Every call is made beside the step, never in its way: a slow or closed tab costs the
step nothing.
"""
from __future__ import annotations

import json
import threading
import time
from urllib.parse import urlparse

SCRIPT = r"""
(() => {
  if (window.__hermsight) return;
  const host = document.createElement('hermsight-activity');
  host.style.cssText = 'all:initial;position:fixed;inset:0;pointer-events:none;z-index:2147483647;display:block';
  const root = host.attachShadow({mode: 'closed'});
  root.innerHTML = `<style>
    :host{all:initial}
    .edge{position:fixed;inset:0;pointer-events:none;border-radius:10px;opacity:0;transition:opacity .35s;
      box-shadow:inset 0 0 0 2px rgba(64,140,255,.85),inset 0 0 22px 4px rgba(64,140,255,.35)}
    .pill{position:fixed;left:50%;bottom:18px;transform:translate(-50%,12px);opacity:0;transition:all .3s;
      font:600 13px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;color:#fff;white-space:nowrap;
      max-width:70vw;overflow:hidden;text-overflow:ellipsis;padding:8px 14px;border-radius:999px;
      background:rgba(24,56,120,.92);box-shadow:0 4px 18px rgba(0,0,0,.25)}
    .dot{position:fixed;width:14px;height:14px;margin:-7px 0 0 -7px;border-radius:50%;opacity:0;
      background:rgba(64,140,255,.95);box-shadow:0 0 0 3px rgba(255,255,255,.9),0 2px 8px rgba(0,0,0,.3);
      transition:left .45s cubic-bezier(.2,.8,.2,1),top .45s cubic-bezier(.2,.8,.2,1),opacity .3s}
    .ring{position:fixed;width:14px;height:14px;margin:-7px 0 0 -7px;border-radius:50%;
      border:2px solid rgba(64,140,255,.9);animation:r .6s ease-out forwards}
    @keyframes r{to{transform:scale(4);opacity:0}}
    .box{position:fixed;border:2px solid rgba(64,140,255,.9);border-radius:6px;background:rgba(64,140,255,.08);
      opacity:0;transition:opacity .25s}
  </style><div class=edge></div><div class=box></div><div class=dot></div><div class=pill></div>`;
  const $ = s => root.querySelector(s);
  (document.documentElement || document).appendChild(host);
  let hideTimer = 0;
  window.__hermsight = {
    show(o) {
      clearTimeout(hideTimer);
      if (!host.isConnected) (document.documentElement || document).appendChild(host);
      $('.edge').style.opacity = 1;
      const p = $('.pill');
      p.textContent = 'Hermes · ' + (o.label || 'Working');
      p.style.opacity = 1; p.style.transform = 'translate(-50%,0)';
      const d = $('.dot');
      if (typeof o.x === 'number' && typeof o.y === 'number') {
        d.style.opacity = 1; d.style.left = o.x + 'px'; d.style.top = o.y + 'px';
        if (o.click) setTimeout(() => {
          const r = document.createElement('div'); r.className = 'ring';
          r.style.left = o.x + 'px'; r.style.top = o.y + 'px';
          root.appendChild(r); setTimeout(() => r.remove(), 700);
        }, 450);
      }
      const b = $('.box');
      if (o.rect) {
        Object.assign(b.style, {left: o.rect.x + 'px', top: o.rect.y + 'px', width: o.rect.w + 'px',
                                height: o.rect.h + 'px', opacity: 1});
        setTimeout(() => { b.style.opacity = 0; }, 1400);
      }
    },
    hide(after) {
      clearTimeout(hideTimer);
      hideTimer = setTimeout(() => {
        $('.edge').style.opacity = 0; $('.dot').style.opacity = 0; $('.box').style.opacity = 0;
        const p = $('.pill'); p.style.opacity = 0; p.style.transform = 'translate(-50%,12px)';
      }, after || 0);
    },
    remove() { host.remove(); delete window.__hermsight; }
  };
})();
"""

# A click done in the page's own script, found by the element it names, so the dot can go to it.
FIND = r"""
(() => { try {
  const e = document.activeElement && document.activeElement !== document.body ? document.activeElement : null;
  const r = e && e.getBoundingClientRect();
  return r && r.width ? {x: r.x, y: r.y, w: r.width, h: r.height} : null;
} catch (_) { return null; } })()
"""

_lock = threading.Lock()
_ready: set[str] = set()  # tabs that have the script for every page they load
_shown: dict[str, float] = {}  # tab: when it was last shown
_said: dict[str, tuple[float, str]] = {}  # tab: what it last said, and when


def said(tab_id: str, within: float = 20.0) -> str:
    """What the overlay on this tab says now, for the phone's view of the same tab."""
    with _lock:
        at, label = _said.get(tab_id, (0.0, ""))
    return label if time.time() - at < within and tab_id in _shown else ""


def readable(url: str) -> str:
    """A page named the way a person would: the last parts of its path, not the address."""
    try:
        u = urlparse(str(url))
    except ValueError:
        return ""
    parts = [p for p in u.path.split("/") if p and any(c.isalpha() for c in p) and len(p) < 40
             and not all(c in "0123456789abcdefABCDEF-" for c in p)]
    named = [p.replace("-", " ").replace("_", " ") for p in parts[-2:]]
    named = [n[:1].upper() + n[1:] for n in named]
    return " › ".join(named) or (u.hostname or "")


def describe(tool: str, args) -> dict:
    """What the label says for one step, and where on the page it happens if the step says."""
    a = args if isinstance(args, dict) else {}
    if tool != "browser_cdp":
        return {"label": "Working in the page"}
    method = str(a.get("method") or "")
    p = a.get("params") if isinstance(a.get("params"), dict) else {}
    if method == "Page.navigate":
        place = readable(p.get("url", ""))
        return {"label": f"Opening {place}" if place else "Opening a page", "navigates": True}
    if method in ("Page.reload",):
        return {"label": "Reloading the page", "navigates": True}
    if method == "Page.captureScreenshot":
        return {"label": "Looking at the page"}
    if method in ("Runtime.evaluate", "Runtime.callFunctionOn"):
        code = str(p.get("expression") or p.get("functionDeclaration") or "").lower()
        if ".click(" in code:
            return {"label": "Clicking", "find": True, "click": True}
        if ".value" in code and "=" in code and "==" not in code:
            return {"label": "Typing", "find": True}
        if "button" in code or "a[href" in code or "links" in code:
            return {"label": "Checking the page for buttons and links"}
        return {"label": "Reading the page"}
    if method == "Input.dispatchMouseEvent":
        kind = str(p.get("type") or "")
        out = {"label": "Scrolling" if kind == "mouseWheel" else "Moving the pointer" if kind == "mouseMoved"
               else "Clicking"}
        if isinstance(p.get("x"), (int, float)) and isinstance(p.get("y"), (int, float)):
            out.update(x=float(p["x"]), y=float(p["y"]), click=kind == "mousePressed")
        return out
    if method in ("Input.insertText", "Input.imeSetComposition"):
        return {"label": "Typing", "find": True}
    if method == "Input.dispatchKeyEvent":
        return {"label": "Pressing a key"}
    if method.startswith("Target."):
        return {"label": "Switching tab"}
    return {"label": "Working in the page"}


def _evaluate(page, expression: str):
    return page.call("Runtime.evaluate", expression=expression, returnByValue=True, awaitPromise=False)


def show(tab: dict, page_for, what: dict) -> None:
    """Draws what Hermes is doing over one tab. `page_for(tab)` is the tab's DevTools connection."""
    page = page_for(tab)
    key = tab["id"]
    with _lock:
        first = key not in _ready
        _ready.add(key)
        _shown[key] = time.time()
    if first:  # every page this tab loads from now on brings the overlay with it
        page.call("Page.addScriptToEvaluateOnNewDocument", source=SCRIPT)
    _evaluate(page, SCRIPT)
    o = {"label": what.get("label", "Working")}
    with _lock:
        _said[key] = (time.time(), o["label"])
    for k in ("x", "y", "click"):
        if k in what:
            o[k] = what[k]
    if what.get("find"):
        r = (_evaluate(page, FIND).get("result") or {}).get("value")
        if isinstance(r, dict):
            o["rect"] = r
            o.setdefault("x", r["x"] + r["w"] / 2)
            o.setdefault("y", r["y"] + r["h"] / 2)
            o["click"] = bool(what.get("click"))
    _evaluate(page, f"window.__hermsight && window.__hermsight.show({json.dumps(o)})")


def hide(tab: dict, page_for, after_ms: int = 0, remove: bool = False) -> None:
    page = page_for(tab)
    with _lock:
        _shown.pop(tab["id"], None)
        if remove:
            _ready.discard(tab["id"])
    call = "remove()" if remove else f"hide({int(after_ms)})"
    _evaluate(page, f"window.__hermsight && window.__hermsight.{call}")


def shown() -> list[str]:
    with _lock:
        return list(_shown)


def later(work) -> None:
    """Beside the step, never in its way."""
    def run():
        try:
            work()
        except Exception:
            pass  # a closed tab or a busy browser: the next step draws again
    threading.Thread(target=run, name="hermsight-overlay", daemon=True).start()
