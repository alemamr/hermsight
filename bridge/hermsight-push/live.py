"""The Lock Screen card, kept true while the phone is locked.

A locked iPhone doesn't run the app, so the app can't hear how a chat is going and its card would go quiet while
Hermes works on. Hermes knows, so this sends the card each step as it happens: at most one update every 20 seconds,
the newest winning, and a short "still going" every minute while a step or the model's thinking runs long.

What goes is only what the card shows: a few plain words for the kind of step ("Running a command", "Waiting for
the page"), how many steps so far, when Hermes was last heard from, and whether it is waiting for an answer. Never a
command, a page, a file name or anything typed. It goes the same way an alert goes, through the relay or straight to
Apple with the person's own key, and the relay keeps nothing.

The app writes where to send it when it starts a card, one small file per card under hermsight/live, and this
removes the file once the card has ended.
"""
from __future__ import annotations

import json
import logging
import re
import sys
import threading
import time
import urllib.error
from pathlib import Path
from urllib.parse import urlsplit

_LOG = logging.getLogger("hermes_plugins.hermsight_push")

EVERY = 20.0  # seconds between two updates of one card
KEEP = 60.0  # with nothing new to say, still said this often while Hermes works, so the card never looks stale
STALE = 180.0  # what the card is told: heard nothing for this long, it says when it last heard
QUIET = 600.0  # nothing running and nothing heard for this long: Hermes says so
SHOW_AFTER_END = 120.0  # a finished card stays on the Lock Screen this long

# Kept outside the module, like turns are, so a plugin reload in the middle of a task loses nothing.
_KEPT = sys.__dict__.setdefault("_hermsight_push_live", {"cards": {}, "lock": threading.RLock()})
_CARDS: dict[str, dict] = _KEPT["cards"]
_STARTS: list = _KEPT.setdefault("starts", [])  # approvals to put on a card that isn't up yet
_STARTED: set = _KEPT.setdefault("started", set())
_LOCK = _KEPT["lock"]

KINDS = (  # the first rule that matches a tool name wins; the same table as the app's WorkKind
    ("Running a command", ("terminal", "shell", "process", "shell_exec")),
    ("Running code", ("execute_code", "python", "code_execution")),
    ("Searching", ("web_search", "session_search", "x_search", "search_files")),
    ("Reading a page", ("web_extract", "web_fetch", "web")),
    ("Reading files", ("read_file", "list_files")),
    ("Editing a file", ("write_file", "patch", "edit_file")),
    ("Starting a helper", ("delegate_task", "mixture_of_agents")),
    ("Checking memory", ("memory", "honcho", "learning")),
    ("Using a skill", ("skill_view", "skill_manage", "skills_list", "tool_search", "tool_describe")),
    ("Making an image", ("image_generate", "image_gen", "video_generate")),
    ("Looking at an image", ("vision_analyze", "video_analyze")),
    ("Asking you", ("clarify",)),
    ("Updating automations", ("cronjob", "cron")),
    ("Sending a message", ("send_message", "message", "react_to_message")),
    ("Updating the plan", ("todo", "todo_list")),
    ("Preparing audio", ("text_to_speech", "tts", "transcribe")),
    ("Using a connected app", ("tool_call",)),
    ("Using your phone’s app", ("phone_overview", "phone_save", "phone_remove", "phone_notify")),
)
SCREEN = {  # what Hermes does on the Mac's own screen, by computer_use action
    "capture": "Looking at the screen", "click": "Clicking on the screen", "double_click": "Clicking on the screen",
    "right_click": "Clicking on the screen", "middle_click": "Clicking on the screen",
    "drag": "Dragging on the screen", "scroll": "Scrolling", "type": "Typing on the screen", "key": "Pressing keys",
    "set_value": "Choosing an option", "wait": "Waiting for the page", "list_apps": "Checking open apps",
    "list_windows": "Checking open apps", "focus_app": "Switching apps",
}


def glance(tool: str, args=None) -> str:
    """A step in a few words anyone may read over the person's shoulder. Nothing from its arguments but the kind
    of thing done on the screen."""
    tool = str(tool or "")
    for words, names in KINDS:
        if tool in names:
            return words
    if tool.startswith("browser"):
        return "Using the browser"
    if tool.startswith("computer"):
        action = args.get("action") if isinstance(args, dict) else None
        return SCREEN.get(str(action or ""), "Using the screen")
    if tool.startswith("mcp"):
        return "Using a connected app"
    return "Working"


# ---- what Hermes is doing, from its hooks ------------------------------------------------------------------------

def _card(session_id) -> dict | None:
    return _CARDS.get(str(session_id or ""))


def _key(text) -> str:
    return "".join(ch for ch in str(text).lower() if ch.isalnum())


def plan(old: list[dict], new: list, merge: bool) -> list[dict]:
    """Hermes's plan after a write, the way the app works it out: a step already checked stays checked."""
    items = [{"id": str(x.get("id", i)), "text": str(x.get("content") or x.get("text") or ""),
              "status": str(x.get("status") or "pending")} for i, x in enumerate(new) if isinstance(x, dict)]
    if merge:
        out = [dict(x) for x in old]
        for n in items:
            i = next((j for j, o in enumerate(out) if o["id"] == n["id"]), None)
            if i is None:
                out.append(n)
            else:
                out[i] = n
    else:
        out = items
    done = {_key(x["text"]) for x in old if x["status"] == "completed"}
    for x in out:
        if x["status"] not in ("completed", "cancelled", "canceled", "skipped", "failed") and _key(x["text"]) in done:
            x["status"] = "completed"
    return out


def turn(session_id: str, now: float | None = None) -> None:
    """A turn of the person's own began. Helpers never get here: their steps are part of the step that started
    them."""
    sid = str(session_id or "")
    if not sid:
        return
    now = now or time.time()
    with _LOCK:
        old = _CARDS.get(sid) or {}
        _CARDS[sid] = {"steps": 0, "status": "Thinking", "since": now, "tools": 0, "api": 0, "open": True,
                       "waiting": None, "end": None, "sent_at": old.get("sent_at", 0.0), "sent": None}
        if len(_CARDS) > 100:
            for k in sorted(_CARDS, key=lambda k: _CARDS[k]["since"])[:50]:
                _CARDS.pop(k, None)


def step(tool_name: str = "", args=None, session_id: str = "", now: float | None = None, **_) -> None:
    with _LOCK:
        c = _card(session_id)
        if not c and session_id:
            # A turn that began before this plugin was loaded, or a helper's. A helper's never has a card to go to;
            # the person's own picks up the count the app last showed (see tick).
            turn(session_id, now)
            c = _card(session_id)
            c["adopted"] = True
        if not c or not c["open"]:
            return
        c["steps"] += 1
        c["tools"] += 1
        c["status"] = glance(tool_name, args)
        c["since"] = now or time.time()
        if tool_name in ("todo", "todo_list") and isinstance(args, dict) and isinstance(args.get("todos"), list):
            c["plan"] = plan(c.get("plan") or [], args["todos"], bool(args.get("merge")))


def stepped(session_id: str = "", now: float | None = None, **_) -> None:
    with _LOCK:
        c = _card(session_id)
        if not c or not c["open"]:
            return
        c["tools"] = max(0, c["tools"] - 1)
        c["since"] = now or time.time()
        if c.get("decided"):
            c["decided"]["ran"] = True  # the step that was allowed has run
        if not c["tools"]:
            c["status"] = "Thinking"


def asking(session_id: str = "", now: float | None = None, **_) -> None:
    """The model was asked for its next move."""
    with _LOCK:
        c = _card(session_id)
        if c and c["open"]:
            c["api"] += 1
            c["since"] = now or time.time()
            if not c["tools"]:
                c["status"] = "Thinking"


def answered(session_id: str = "", now: float | None = None, **_) -> None:
    with _LOCK:
        _TROUBLE.pop(str(session_id or ""), None)
        c = _card(session_id)
        if c and c["open"]:
            c["api"] = max(0, c["api"] - 1)
            c["since"] = now or time.time()


_TROUBLE: dict[str, str] = {}  # chat -> why the model last failed there, when it is something the person can act on


def _memory(error) -> bool:
    msg = str((error or {}).get("message") if isinstance(error, dict) else error or "").lower()
    return "memory guard" in msg or "prefill would require" in msg


def trouble(session_id: str) -> str:
    """Why the last call to the model failed in this chat, once, for the alert that says the task stopped."""
    return _TROUBLE.pop(str(session_id or ""), "")


def failed(session_id: str = "", retry_count=None, max_retries=None, retryable=None, error=None, now=None, **_) -> None:
    """A call to the model failed and Hermes will try again: the card says so, as Hermes's own window does, with the
    try it is on. What the model's service said stays on the computer, except an out-of-memory refusal, which the
    person can do something about."""
    low = _memory(error)
    with _LOCK:
        if len(_TROUBLE) > 200:
            _TROUBLE.clear()
        if low:
            _TROUBLE[str(session_id or "")] = ("The model ran out of memory on your computer. Close other apps there, "
                                               "then open the chat and tap Continue.")
        else:
            _TROUBLE.pop(str(session_id or ""), None)
        c = _card(session_id)
        if not c or not c["open"]:
            return
        c["api"] = max(0, c["api"] - 1)
        c["since"] = now or time.time()
        why = ": out of memory on your computer" if low else ""
        try:
            n, m = int(retry_count or 0), int(max_retries or 0)
        except (TypeError, ValueError):
            n = m = 0
        if retryable is False:
            c["status"] = "The model refused the request" + why
        elif m:
            c["status"] = f"Waiting for the model{why}, retrying (try {min(n + 1, m)} of {m})"
        else:
            c["status"] = f"Waiting for the model{why}, retrying"


ENDS_AFTER_ANSWER = 4.0  # a card the computer started for an approval leaves this soon after the answer has run
EXPIRED_SHOWS = 60.0  # one that ran out says so this long
DECIDED_SHOWS = 30.0  # on a card the app started, "Allowed" shows this long at most, then the work again


WORDS = 340  # enough for a script's first lines, which say what it is for and what it touches
SEALED = 400  # what the relay lets through, once locked


def seal_words(alert_key_b64: str, words: str) -> str:
    """What the card asks, locked with the phone's own alert key, for its widget to open as it draws the card.
    Padded, so its length says nothing."""
    import base64
    import json
    import os

    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    key = base64.b64decode(alert_key_b64)
    if len(key) != 32:
        raise ValueError("alert key is not valid")
    raw = json.dumps({"w": str(words)[:WORDS]}, ensure_ascii=False).encode()
    while len(raw) > SEALED:
        words = str(words)[: int(len(words) * 0.8)]
        raw = json.dumps({"w": words}, ensure_ascii=False).encode()
    raw += b" " * (SEALED - len(raw))
    nonce = os.urandom(12)
    return base64.urlsafe_b64encode(nonce + AESGCM(key).encrypt(nonce, raw, b"card-words-1")).rstrip(b"=").decode()


_REV = _KEPT.setdefault("rev", [0])


def revision(now: float) -> int:
    """Rises with every update sent, across reloads too: a phone can tell an older update from a newer one."""
    with _LOCK:
        _REV[0] = max(_REV[0] + 1, int(now * 1000))
        return _REV[0]


def card_key(d: dict):
    """The key a phone's card opens its words with; none when the phone hides details."""
    return d.get("alert_key") if d.get("preview", True) else None


def for_phone(s: dict, alert_key_b64, rev: int | None = None) -> dict:
    """The state as one phone gets it: the words sealed with its key, or left out when it has none. A phone set
    to show no details on its Lock Screen is given no key here, so its card says only that Hermes asks."""
    out = {k: v for k, v in s.items() if not k.startswith("_")}
    if rev is not None:
        out["rev"] = rev
    words = s.get("_words")
    if words and alert_key_b64:
        try:
            out["askLocked"] = seal_words(alert_key_b64, words)
        except Exception as ex:
            _LOG.info("hermsight-push: a card's words could not be locked (%s)", type(ex).__name__)
    return out


APPLE_EPOCH = 978307200  # a card's dates count from 2001, as Apple's own coding does


def start_payload(session_id: str, prompt_id: str, generation: int, steps: int, now: float, words: str = "",
                  until: float | None = None) -> dict:
    """A card started from the computer for an approval: Deny and Allow once on the Lock Screen at once, even with
    the app closed. Its title and line say only that Hermes asks; the alert sent beside it says what."""
    return {
        "state": {"status": "Waiting for you", "step": int(steps), "finished": False, "waiting": True,
                  "ask": "Hermes wants to run something. Open Hermsight to see what.", "prompt": str(prompt_id),
                  "generation": int(generation or 0), "since": round(now, 3), **({"until": round(until)} if until else {}),
                  **({"_words": words} if words else {})},
        "attributes": {"title": "Hermes needs your OK", "sessionID": str(session_id),
                       "startedAt": round(now - APPLE_EPOCH, 3)},
        "alert": {"title": "Approval needed", "body": "Hermes is waiting for your answer."},
    }


def waiting(session_id: str, prompt_id: str = "", generation: int = 0, approval: bool = False, words: str = "",
            until: float | None = None) -> None:
    """`until` is when Hermes stops waiting: the card then says so by itself, even with no signal."""
    words = str(words or "")[:WORDS]
    if approval and prompt_id:
        with _LOCK:
            key = (str(session_id), str(prompt_id))
            if key not in _STARTED:
                _STARTED.add(key)
                _STARTS.append((str(session_id), str(prompt_id), int(generation or 0), time.time(), words, until))
                del _STARTS[:-20]
    with _LOCK:
        c = _card(session_id)
        if c and c["open"]:
            c["waiting"] = {"prompt": str(prompt_id or ""), "generation": int(generation or 0), "approval": approval,
                            "words": words, "until": until}
            c["decided"] = None


def decided(session_id: str = "", prompt_id: str = "", choice: str = "", now: float | None = None) -> None:
    """An answer from the phone was applied: the card says which, in the request's own words, sealed."""
    with _LOCK:
        c = _card(session_id)
        if not c or not c["open"]:
            return
        w = c["waiting"] or c.get("last_ask") or {}
        if prompt_id and w.get("prompt") and w["prompt"] != str(prompt_id):
            return
        c["decided"] = {"allow": str(choice) != "deny", "words": w.get("words") or "", "at": now or time.time(),
                        "ran": False}


def expired(session_id: str = "", prompt_id: str = "", now: float | None = None) -> None:
    """Hermes stopped waiting for this one: the card says it ran out, with nothing left to tap."""
    with _LOCK:
        c = _card(session_id)
        if not c or not c["open"]:
            return
        w = c["waiting"] or c.get("last_ask") or {}
        if w.get("prompt") != str(prompt_id):
            return
        c["last_ask"], c["waiting"], c["since"] = w, None, now or time.time()
        c["decided"] = {"allow": False, "expired": True, "prompt": str(prompt_id), "words": w.get("words") or "",
                        "at": c["since"], "ran": False}


def late(session_id: str = "", prompt_id: str = "") -> None:
    """A tap arrived after its request ran out. The phone has shown it as sent, so the card is told again."""
    with _LOCK:
        c = _card(session_id)
        d = c.get("decided") if c else None
        if d and d.get("expired") and d["prompt"] == str(prompt_id):
            c["sent"] = None


def settled(session_id: str = "", prompt_id: str = "") -> None:
    with _LOCK:
        c = _card(session_id)
        if c and c["waiting"] and (not prompt_id or c["waiting"]["prompt"] == str(prompt_id)):
            c["last_ask"] = c["waiting"]
            c["waiting"] = None
            c["since"] = c["settled"] = time.time()


def end(session_id: str, how: str) -> None:
    """The turn is over: "Done", "Stopped" or "Didn't finish"."""
    with _LOCK:
        c = _card(session_id)
        if c and c["open"]:
            c["open"] = False
            c["waiting"] = None
            c["end"] = how


def activity(params=None, now: float | None = None) -> dict:
    """For the app, asked while a chat runs: whether Hermes is at work on it this moment, from the hooks that see
    every step and every call to the model. A long think sends nothing the app can hear; this knows it is going."""
    now = now or time.time()
    want = str((params or {}).get("session_id") or "")
    out = {}
    with _LOCK:
        for sid, c in _CARDS.items():
            if not c["open"] or (want and sid != want):
                continue
            out[sid] = {"busy": bool(c["tools"] or c["api"]), "step": bool(c["tools"]), "model": bool(c["api"]),
                        "quiet_s": round(max(0.0, now - c["since"]), 1), "status": c["status"]}
    return {"sessions": out, "at": round(now, 3)}


# ---- what the card is told ---------------------------------------------------------------------------------------

def state(c: dict, now: float, previews: bool = False) -> dict:
    """The card's content state, exactly as the app's RunActivityAttributes.ContentState reads it. The step of the
    plan is named only when every phone this card is on shows what alerts say."""
    s = {"status": c["end"] or c["status"], "step": int(c["steps"]) + int(c.get("base") or 0), "finished": not c["open"],
         "waiting": bool(c["waiting"]), "since": round(c["since"], 3)}
    p = [x for x in c.get("plan") or [] if x["text"]]
    if p:
        s["planDone"] = sum(x["status"] == "completed" for x in p)
        s["planTotal"] = len(p)
        current = next((x for x in p if x["status"] == "in_progress"), None) or next(
            (x for x in p if x["status"] not in ("completed", "cancelled", "canceled", "skipped", "failed")), None)
        if previews and current:
            s["planNow"] = current["text"][:80]
    w = c["waiting"]
    if w and w["approval"] and w["prompt"]:
        # The card can answer it. What it asks is in the locked alert sent with it; the card only says that it asks.
        s.update(ask="Hermes wants to run something. Open Hermsight to see what.", prompt=w["prompt"],
                 generation=w["generation"])
        if w.get("until"):
            s["until"] = round(w["until"])
        if w.get("words"):
            s["_words"] = w["words"]  # sealed for each phone as it is sent
    d = c.get("decided")
    if d and not w and c["open"]:
        s["answered"] = "expired" if d.get("expired") else "allowed" if d["allow"] else "denied"
        s["status"] = "Ran out" if d.get("expired") else "Allowed" if d["allow"] else "Denied"
        if d["words"]:
            s["_words"] = d["words"]
    if c["open"] and not w and not c["tools"] and not c["api"] and now - c["since"] > QUIET:
        s["quiet"] = True
    return s


def routes(root: Path) -> dict[str, list[tuple[Path, dict]]]:
    """Where each card goes, by chat: what the app wrote when it started the card."""
    out: dict[str, list[tuple[Path, dict]]] = {}
    for p in (root / "live").glob("*.json"):
        try:
            d = json.loads(p.read_text("utf-8")[:4000])
        except (OSError, ValueError):
            continue
        if isinstance(d, dict) and isinstance(d.get("session"), str) and d["session"]:
            out.setdefault(d["session"], []).append((p, d))
    return out


def _gone(p: Path) -> None:
    try:
        p.unlink()
    except OSError:
        pass


def payload(event: str, s: dict, now: float, stale: float | None = None, dismiss: float | None = None) -> dict:
    """What Apple gets for one card: the same whichever way it goes."""
    # On top when there are several: one that needs an answer, then work, then what is over.
    aps = {"timestamp": int(now), "event": event, "content-state": s,
           "relevance-score": 0 if s.get("finished") else 100 if s.get("waiting") else 50}
    if stale:
        aps["stale-date"] = int(stale)
    if dismiss:
        aps["dismissal-date"] = int(dismiss)
    return {"aps": aps}


def send_relay(d: dict, event: str, s: dict, now: float, stale, dismiss, post) -> None:
    r = d.get("relay") or {}
    u = urlsplit(str(r.get("url") or ""))
    if not u.hostname or (u.scheme != "https" and u.hostname not in ("127.0.0.1", "localhost")):
        raise ValueError("relay address must use https")
    body = {"to": str(r.get("address") or ""), "event": event, "state": s, "ts": int(now)}
    if stale:
        body["stale"] = int(stale)
    if dismiss:
        body["dismiss"] = int(dismiss)
    body["urgent"] = event == "end" or bool(s.get("waiting"))
    try:
        post(f"{u.scheme}://{u.netloc}/v1/live", json.dumps(body).encode(),
             {"Content-Type": "application/json", "User-Agent": "hermsight-push"})
    except urllib.error.HTTPError as ex:
        if ex.code in (404, 410):
            # 404: a relay older than cards. Either way this card can't be reached by this road.
            raise LookupError(str(ex.code)) from ex
        raise


def send_apns(d: dict, event: str, s: dict, now: float, stale, dismiss, cfg: dict, token_for, h2, context) -> None:
    a = d.get("apns") or {}
    token, topic = str(a.get("token") or ""), str(a.get("topic") or "")
    if not re.fullmatch(r"[0-9a-f]{32,400}", token) or not re.fullmatch(r"[A-Za-z0-9.-]{3,120}\.push-type\.liveactivity",
                                                                          topic):
        raise ValueError("card token is not valid")
    host = "api.push.apple.com" if a.get("environment") == "production" else "api.sandbox.push.apple.com"
    urgent = event == "end" or bool(s.get("waiting"))
    headers = {"authorization": "bearer " + token_for(cfg), "apns-topic": topic, "apns-push-type": "liveactivity",
               "apns-priority": "10" if urgent else "5", "apns-expiration": str(int(now + 600))}
    body = json.dumps(payload(event, s, now, stale, dismiss), ensure_ascii=False).encode()
    code, raw = h2.post(host, f"/3/device/{token}", headers, body, context())
    if code == 200:
        return
    text = raw.decode("utf-8", "replace")
    if code == 410 or "BadDeviceToken" in text or "Unregistered" in text:
        raise LookupError(text[:80])
    raise OSError(f"Apple answered {code}")


def start_cards(found: dict, devices: dict, start, now: float) -> int:
    """Approvals waiting in a chat with no card up: each phone that gave a start address gets one."""
    with _LOCK:
        due = [s for s in _STARTS if now - s[3] < 300]
        _STARTS.clear()
    sent = 0
    for sid, prompt, generation, _, words, until in due:
        if found.get(sid):
            continue  # a card is up: the update already asks
        with _LOCK:
            c = _CARDS.get(sid)
            steps = int(c["steps"]) if c else 0
            if c:
                c["started"] = True
        p = start_payload(sid, prompt, generation, steps, now, words, until)
        for d in devices.values():
            if isinstance(d.get("live_start"), dict):
                try:
                    start(d["live_start"], {**p, "state": for_phone(p["state"], card_key(d), revision(now))},
                          now)
                    sent += 1
                except Exception as ex:
                    _LOG.info("hermsight-push: a card could not be started (%s)", type(ex).__name__)
    return sent


def tick(root: Path, deliver, now: float | None = None, devices=None, start=None) -> None:
    """Sends what is due. `deliver(route, event, state, now, stale, dismiss)` sends one; it raises LookupError when
    that card can't be reached any more. With `devices` and `start`, approvals waiting with no card up start one."""
    now = now or time.time()
    found = routes(root)
    phones = devices() if devices is not None else {}
    if start is not None and _STARTS:
        start_cards(found, phones, start, now)
    answered = {p.name.rsplit("-", 1)[0] for p in (root / "answers").glob("*.json")} if (root / "answers").is_dir() \
        else set()
    with _LOCK:
        due = []
        for sid, c in list(_CARDS.items()):
            if c["waiting"] and c["waiting"]["prompt"] in answered:
                continue  # an answer is here and about to be applied: never "needs your answer" again for it
            ways = found.get(sid)
            if not ways:
                if not c["open"] and now - c["since"] > 3600:
                    _CARDS.pop(sid, None)
                continue
            if c.get("adopted") and "base" not in c:
                c["base"] = max((int(d.get("steps") or 0) for _, d in ways if isinstance(d.get("steps"), int)),
                                default=0)
            d = c.get("decided")
            if d and not c["waiting"] and not c.get("started") and now - d["at"] > (
                    EXPIRED_SHOWS if d.get("expired") else DECIDED_SHOWS):
                c["decided"] = None
            s = state(c, now, previews=all(d.get("previews") is True for _, d in ways))
            if (c.get("started") and d and not c["waiting"] and now - d["at"] >= (
                        EXPIRED_SHOWS if d.get("expired") else ENDS_AFTER_ANSWER)
                    and (d["ran"] or not d["allow"] or now - d["at"] > 60)):
                due.append((sid, "close", {**s, "finished": True}, ways))
            elif not c["open"]:
                due.append((sid, "end", s, ways))
            elif c.get("started") and not d and not c["waiting"] and now - (c.get("settled") or now) >= 2:
                # Answered in the app or on the computer: a card that was only there to ask has nothing left to say.
                due.append((sid, "close", {**s, "status": "Answered", "finished": True}, ways))
            elif s != c["sent"] and (now - c["sent_at"] >= EVERY or s["waiting"] != (c["sent"] or {}).get("waiting")):
                due.append((sid, "update", s, ways))
            elif now - c["sent_at"] >= KEEP:
                due.append((sid, "update", s, ways))
    for sid, event, s, ways in due:
        closing = event == "close"  # the answer has run: the card leaves within seconds, the turn goes on
        event = "end" if closing else event
        # While an approval waits, only its own deadline takes the buttons away, not a gap between updates.
        stale = None if event == "end" else s.get("until") or now + STALE
        dismiss = (now + ENDS_AFTER_ANSWER if closing else now + SHOW_AFTER_END) if event == "end" else None
        for p, d in ways:
            try:
                key = card_key(phones.get(str(d.get("device") or "")) or {})
                deliver(d, event, for_phone(s, key, revision(now)), now, stale, dismiss)
            except LookupError:
                _gone(p)
            except Exception as ex:  # tried again at the next tick; never the words, which are the person's
                _LOG.info("hermsight-push: a card update will be retried (%s)", type(ex).__name__)
                continue
            if event == "end":
                _gone(p)
        with _LOCK:
            c = _CARDS.get(sid)
            if c is None:
                continue
            c["sent"], c["sent_at"] = s, now
            if closing:
                c["decided"], c["started"], c["sent"] = None, False, None  # a new request starts a new card
            elif event == "end":
                _CARDS.pop(sid, None)


def tidy(root: Path, now: float | None = None) -> None:
    """A card lasts at most twelve hours on an iPhone; a file for one older than that leads nowhere."""
    now = now or time.time()
    for p in (root / "live").glob("*.json"):
        try:
            if now - p.stat().st_mtime > 12 * 3600:
                p.unlink()
        except OSError:
            pass
