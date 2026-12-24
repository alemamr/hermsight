"""Log, spool and send. Standard library only, so it can be tested without Hermes."""
from __future__ import annotations

import base64
import functools
import json
import logging
import os
import re
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlsplit

try:
    from . import h2
except ImportError:  # on its own, without the rest of the plugin
    h2 = None

try:
    import fcntl

    def _lock(f, wait=False):
        fcntl.flock(f, fcntl.LOCK_EX if wait else fcntl.LOCK_EX | fcntl.LOCK_NB)
except ImportError:  # Windows
    import msvcrt

    def _lock(f, wait=False):
        while True:
            f.seek(0)
            try:
                return msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
            except OSError:
                if not wait:
                    raise
                time.sleep(0.02)

VERSION = "1.23.0"
_LOG = logging.getLogger("hermes_plugins.hermsight_push")
_wake = threading.Event()
_jwt: tuple[float, str] | None = None
LOG_MAX, LOG_KEEP, LOG_DAYS = 200_000, 200, 14
STALE = {"approval": 600, "question": 3600, "expired": 3600}  # seconds; a day for everything else
URGENT = {"approval", "question", "test"}


def asks(e: dict) -> bool:
    """Hermes is waiting on the person: an approval, a question, or a note that asks for an answer."""
    return e.get("kind") in ("approval", "question") or e.get("ask") is True
NO_ROUTE = 900  # seconds an alert waits for a phone that has not yet said how to reach it


def _patient(do, *args):
    """Windows refuses to open or replace a file for the moment another program is using it."""
    for left in range(100, -1, -1):
        try:
            return do(*args)
        except PermissionError:
            if os.name != "nt" or not left:
                raise
            time.sleep(0.02)


def home() -> Path:
    try:
        from hermes_constants import get_hermes_home
        return Path(get_hermes_home())
    except Exception:
        return Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")


EARLIER = ("talaria", "handheld")  # folders of earlier names


def _adopt(old: Path, new: Path) -> None:
    """What an earlier version kept moves over, without replacing anything newer. The old place then leads here, so
    boards Hermes was told to keep up to date there still arrive."""
    if not old.is_dir() or old.is_symlink() or old == new:
        return
    try:
        for x in sorted(old.rglob("*")):
            to = new / x.relative_to(old)
            if x.is_file() and not x.is_symlink() and not to.exists():
                to.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                os.replace(x, to)
        kept = old.with_name(f"{old.name}-before-{new.name}")
        if not kept.exists():
            old.rename(kept)
            old.symlink_to(new, target_is_directory=True)
    except OSError as ex:  # in use, or no right to make links: what was moved stays moved
        _LOG.info("hermsight-push: earlier folder only partly moved (%s)", type(ex).__name__)


def root() -> Path:
    p = home() / "hermsight"
    for name in EARLIER:
        _adopt(home() / name, p)
    for d in (p, p / "spool", p / "devices", p / "requests"):
        d.mkdir(parents=True, exist_ok=True, mode=0o700)
    return p


def plain(text: str) -> str:
    text = re.sub(r"```.*?(```|\Z)", " ", str(text or ""), flags=re.S)
    text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"^\s*\|?[-:| ]{3,}\|?\s*$", " ", text, flags=re.M)
    return " ".join(re.sub(r"[#*_`>|]+", " ", text).split())


def headline(ask: str, cron: bool) -> str:
    line = next((x.strip() for x in str(ask or "").splitlines() if x.strip() and not x.strip().startswith("[")), "")
    m = re.match(r"(?:Update|Create).{0,20}dashboard.*?[“\"](.+?)[”\"]"
                 r"|Update my [“\"](.+?)[”\"] dashboard", line)
    if m:
        line = next(g for g in m.groups() if g)
    short = line[:70].rstrip() + ("…" if len(line) > 70 else "")
    return short or ("Automation finished" if cron else "Hermes finished")


def _write(path: Path, obj) -> None:
    tmp = path.with_name(f".{path.name}.{uuid.uuid4().hex[:8]}")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False)
        f.flush()
        os.fsync(f.fileno())
    _patient(os.replace, tmp, path)


def _read(path: Path, limit=200_000):
    try:
        if path.stat().st_size > limit:
            return None
        return json.loads(_patient(path.read_text, "utf-8"))
    except (OSError, ValueError, RecursionError):
        return None


def record(event: dict, log: bool = True) -> dict:
    """Logged first: whatever happens to the push, the app can still show it. A note about other alerts, such as
    the morning line, is not logged (log=False): those alerts are in the log already."""
    r = root()
    event = {"id": uuid.uuid4().hex, "ts": datetime.now(timezone.utc).isoformat(timespec="seconds"), **event}
    if log:
        with open(r / ".log.lock", "w") as lock:
            _lock(lock, wait=True)
            inbox = r / "inbox.jsonl"
            if inbox.exists() and inbox.stat().st_size > LOG_MAX:
                tail = inbox.read_text("utf-8", "replace").splitlines()[-LOG_KEEP:]
                tmp = r / ".inbox.tmp"
                tmp.write_text("\n".join(tail) + "\n", "utf-8")
                tmp.chmod(0o600)
                _patient(os.replace, tmp, inbox)
            fd = os.open(inbox, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as f:
                f.write(json.dumps(event, ensure_ascii=False) + "\n")
                f.flush()
                os.fsync(f.fileno())
    job = {"event": event, "created": time.time(), "tries": 0, "next": 0, "done": []}
    _write(r / "spool" / f"{event['id']}.json", job)
    _wake.set()
    return event


def note(e: dict, device: str, result: str, via: str = "") -> None:
    """What became of an alert, phone by phone: that it went, or why it didn't. Never a word of the alert itself."""
    try:
        r = root()
        line = {"ts": datetime.now(timezone.utc).isoformat(timespec="seconds"), "id": str(e.get("id") or "")[:64],
                "kind": str(e.get("kind") or "")[:20], "device": device, "result": result}
        if via:
            line["via"] = via
        with open(r / ".log.lock", "w") as lock:
            _lock(lock, wait=True)
            log = r / "sent.jsonl"
            if log.exists() and log.stat().st_size > LOG_MAX:
                tail = log.read_text("utf-8", "replace").splitlines()[-LOG_KEEP:]
                tmp = r / ".sent.tmp"
                tmp.write_text("\n".join(tail) + "\n", "utf-8")
                tmp.chmod(0o600)
                _patient(os.replace, tmp, log)
            fd = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as f:
                f.write(json.dumps(line) + "\n")
    except OSError:
        pass  # the alert matters more than the note about it


OUTCOMES = {"sent": "sent", "off": "not sent, because that kind of alert is turned off on the phone",
            "waiting": "waiting for the phone to say how to reach it. Open the app on it",
            "unreachable": "not sent: the phone never said how to reach it. Open the app on it",
            "gone": "not sent: the app was removed or reinstalled. Open it once", "retrying": "being sent again",
            "expired": "given up on after a day of trying",
            "same": "not sent again: an older record of the same phone already got it",
            "held": "kept for the morning: it came in during quiet hours",
            "silent": "not rung: nothing new since the last run, or a board that keeps itself up to date"}


def last() -> dict | None:
    """The most recent note, or nothing."""
    try:
        lines = (root() / "sent.jsonl").read_text("utf-8", "replace").splitlines()
        x = json.loads(lines[-1]) if lines else None
        return x if isinstance(x, dict) and x.get("result") in OUTCOMES else None
    except (OSError, ValueError):
        return None


def tidy(now: float | None = None) -> None:
    """What happened is kept for two weeks, on this computer only, so a missed alert can still be seen. Then it goes."""
    r, now = root(), time.time() if now is None else now
    with open(r / ".log.lock", "w") as lock:
        _lock(lock, wait=True)
        for log in (r / "inbox.jsonl", r / "sent.jsonl"):
            if not log.exists():
                continue
            keep = []
            for line in log.read_text("utf-8", "replace").splitlines():
                try:
                    if now - datetime.fromisoformat(json.loads(line)["ts"]).timestamp() < LOG_DAYS * 86400:
                        keep.append(line)
                except (ValueError, KeyError, TypeError):
                    continue
            tmp = r / ".tidy.tmp"
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write("".join(x + "\n" for x in keep))
            _patient(os.replace, tmp, log)
    for p in (r / "results").glob("*.md"):  # the whole text of a scheduled result goes when its alert does
        try:
            if now - p.stat().st_mtime > LOG_DAYS * 86400:
                p.unlink(missing_ok=True)
        except OSError:
            continue
    for p in (r / "devices-retired").glob("*.json"):  # an old record holds that phone's old alert key
        try:
            if now - p.stat().st_mtime > LOG_DAYS * 86400:
                p.unlink(missing_ok=True)
        except OSError:
            continue
    for p in (r / "watch").glob("*.json"):  # copies of boards that no longer exist
        if not p.name.startswith(".") and not (r / "boards" / p.name).exists():
            p.unlink(missing_ok=True)


def reaches(d: dict) -> set[str]:
    """What gets an alert to one phone. Two records that share any of these are the same phone."""
    out = set()
    a, r, n = d.get("apns"), d.get("relay"), d.get("ntfy")
    if isinstance(a, dict) and a.get("token"):
        out.add("apns:" + str(a["token"]))
    if isinstance(r, dict) and r.get("address"):
        out.add("relay:" + str(r["address"]))
    if isinstance(n, dict) and n.get("enabled") and n.get("topic"):
        out.add("ntfy:" + str(n.get("server") or "https://ntfy.sh").rstrip("/") + "/" + str(n["topic"]))
    return out


def _retire(p: Path) -> None:
    """An older record of a phone that registered again. It is moved aside, beside the others, never deleted."""
    to = root() / "devices-retired"
    to.mkdir(exist_ok=True, mode=0o700)
    dest = to / p.name
    if dest.exists():
        dest = to / f"{p.stem}-{int(time.time())}.json"
    try:
        _patient(os.replace, p, dest)
        os.utime(dest)  # the two weeks it is kept start now
        _LOG.info("hermsight-push: an older record of a phone was set aside")
    except OSError:
        pass  # in use: it is still sent to only once, see process_spool


def devices() -> dict[str, dict]:
    """One record per phone. A phone set up again (reinstalled, a new build, paired again) writes a new record
    under a new name; the newest one is kept and the older ones are set aside."""
    found = []
    for p in (root() / "devices").glob("*.json"):
        d = _read(p, 20_000)
        if isinstance(d, dict):
            try:  # it holds the phone's alert key
                st = p.stat()
                if st.st_mode & 0o077:
                    p.chmod(0o600)
                found.append((st.st_mtime, p, d))
            except OSError:
                continue
    out, seen = {}, set()
    for _, p, d in sorted(found, key=lambda x: (-x[0], x[1].name)):
        ways = reaches(d)
        if ways & seen:
            _retire(p)
            continue
        seen |= ways
        out[p.stem] = d
    return dict(sorted(out.items()))


def _zone(d: dict):
    """The phone's time zone. Windows has no list of them, so the phone also says how far it is from UTC."""
    try:
        from zoneinfo import ZoneInfo
        return ZoneInfo(str(d.get("timezone") or "UTC"))
    except Exception:
        return timezone(timedelta(minutes=int(d.get("utc_offset") or 0)))


QUIET = {"from": 22, "to": 7}  # where the phone is; an app that never said gets these


def _quiet(d: dict, now: datetime | None = None) -> bool:
    q = d.get("quiet", QUIET)
    if not isinstance(q, dict) or q.get("on") is False:
        return False
    try:
        h = (now or datetime.now(timezone.utc)).astimezone(_zone(d)).hour
        a, b = int(q.get("from", QUIET["from"])), int(q.get("to", QUIET["to"]))
    except Exception:
        return False
    return a <= h < b if a < b else (h >= a or h < b) if a != b else False


MODES = ("every", "changed", "failures", "never")  # how often an automation may ring, chosen on the phone


def decide(d: dict, e: dict, now: datetime | None = None) -> str:
    """send, off, silent (in the log and Today, no alert) or held (in the morning line, after quiet hours)."""
    kind = e.get("kind")
    if kind == "test":
        return "send"
    kinds = d.get("kinds") if isinstance(d.get("kinds"), dict) else {}
    # A note that asks for an answer is a question, whatever tool sent it.
    # An approval that ran out goes, or not, with approvals: it takes the place of one.
    if kinds.get("approval" if asks(e) or kind == "expired" else kind, True) is False:
        return "off"
    mode = "auto"
    if e.get("job_id"):  # each scheduled job has its own choice
        m = (d.get("jobs") if isinstance(d.get("jobs"), dict) else {}).get(e["job_id"])
        if m is False or m == "never":
            return "off"
        mode = m if m in MODES else "auto"
    if kind in URGENT or asks(e) or kind == "expired":
        return "send"
    if mode == "failures" and kind != "failed":
        return "off"
    if kind != "failed":
        if e.get("silent") and mode == "auto":
            return "silent"
        if e.get("same") and (mode == "changed" or mode == "auto" and e.get("often")):
            return "silent"
    if kind == "done" and float(e.get("seconds") or 0) < float(d.get("min_seconds") or 0):
        return "off"
    return "held" if _quiet(d, now) else "send"


def wants(d: dict, e: dict, now: datetime | None = None) -> bool:
    return decide(d, e, now) == "send"


def _held() -> dict:
    v = _read(root() / "held.json", 50_000)
    return v if isinstance(v, dict) else {}


def hold(name: str, e: dict) -> None:
    """Counts what quiet hours kept back for one phone. Only numbers: the alerts themselves are in the log."""
    h = _held()
    n = h.get(name) if isinstance(h.get(name), dict) else {}
    n = {"n": int(n.get("n") or 0) + 1, "failed": int(n.get("failed") or 0) + (e.get("kind") == "failed"),
         "since": n.get("since") or datetime.now(timezone.utc).isoformat(timespec="seconds")}
    h[name] = n
    _write(root() / "held.json", h)


def morning(devs: dict, now: datetime | None = None) -> None:
    """When quiet hours end, one line says what came in, in place of an alert for each."""
    h = _held()
    changed = False
    for name in list(h):
        d = devs.get(name)
        if d is None:
            h.pop(name)
            changed = True
            continue
        if _quiet(d, now):
            continue
        c = h.pop(name)
        changed = True
        n, f = int(c.get("n") or 0), int(c.get("failed") or 0)
        if not n:
            continue
        body = f"{n} result{'s' if n != 1 else ''} came in overnight" + (f", {f} failed" if f else "")
        body += ". They’re in Today." if n != 1 else ". It’s in Today."
        record({"kind": "digest", "title": "While you were away", "body": body, "for": name}, log=False)
    if changed:
        _write(root() / "held.json", h)


DISCREET = {
    "approval": "Approval needed",
    "expired": "Approval ran out",
    "question": "Hermes has a question",
    "failed": "Hermes stopped early",
    "test": "Hermsight test",
    "board": "A board changed",
    "cron": "A scheduled job has something for you",
    "note": "A note from Hermes",
    "digest": "While you were away",
}
NTFY_TAGS = {"approval": "raised_hand", "question": "question", "failed": "warning", "test": "bell"}


def message(d: dict, e: dict) -> tuple[str, str]:
    if d.get("preview", True):
        return str(e.get("title") or "Hermes"), str(e.get("body") or "Open to see the result.")[
            : 1200 if e.get("kind") == "approval" else 300]
    return DISCREET.get(e.get("kind"), "Hermes finished"), "Open to see the details."


def context() -> ssl.SSLContext:
    """What the system trusts, plus the list Hermes brings. A fresh Windows or a slim Linux may know few by itself."""
    c = ssl.create_default_context()
    try:
        import certifi
        c.load_verify_locations(certifi.where())
    except (ImportError, OSError):
        pass
    return c


trust = functools.cache(context)


def _post(url: str, data: bytes, headers: dict) -> int:
    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=12, context=trust()) as r:
        return r.status


def _post_json(url: str, body: dict) -> dict:
    u = urlsplit(url)
    if u.scheme != "https" and u.hostname not in ("127.0.0.1", "localhost"):
        raise ValueError("relay address must use https")
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "User-Agent": "hermsight-push"})
    with urllib.request.urlopen(req, timeout=12, context=trust()) as r:
        return json.loads(r.read(200_000) or b"{}")


def _link(place: str, name: str) -> str:
    return f"hermsight://{place}/" + urllib.parse.quote(name, safe="")


def send_ntfy(d: dict, e: dict) -> None:
    n = d["ntfy"]
    server, topic = str(n.get("server") or "https://ntfy.sh").rstrip("/"), str(n.get("topic") or "")
    u = urlsplit(server)
    if u.scheme != "https" and u.hostname not in ("127.0.0.1", "localhost"):
        raise ValueError("ntfy server must use https")
    if not re.fullmatch(r"[A-Za-z0-9_-]{8,64}", topic):
        raise ValueError("ntfy topic is not valid")
    # ntfy is someone else's server, so what happened stays out of it unless the person chose otherwise.
    title, body = message({**d, "preview": bool(d.get("preview", True) and n.get("contents") is True)}, e)
    priority = 5 if asks(e) else 4 if e["kind"] == "failed" else 3
    tag = NTFY_TAGS.get(e["kind"], "white_check_mark")
    out = {"topic": topic, "title": title, "message": body, "priority": priority, "tags": [tag]}
    if e.get("session_id") and n.get("contents") is True:
        out["click"] = _link("session", e["session_id"])
    elif e.get("board_id") and n.get("contents") is True:
        out["click"] = _link("board", e["board_id"])
    headers = {"Content-Type": "application/json"}
    if n.get("token"):
        headers["Authorization"] = f"Bearer {n['token']}"
    _post(server, json.dumps(out).encode(), headers)


class Gone(Exception):
    """The device token is no longer valid; stop using it."""


def _apns_token(cfg: dict) -> str:
    global _jwt
    if _jwt and time.time() - _jwt[0] < 2400:
        return _jwt[1]
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, utils
    key = serialization.load_pem_private_key(Path(cfg["key_path"]).expanduser().read_bytes(), None)
    b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")
    head = b64(json.dumps({"alg": "ES256", "kid": cfg["key_id"]}).encode())
    claims = b64(json.dumps({"iss": cfg["team_id"], "iat": int(time.time())}).encode())
    r, s = utils.decode_dss_signature(key.sign(head + b"." + claims, ec.ECDSA(hashes.SHA256())))
    tok = (head + b"." + claims + b"." + b64(r.to_bytes(32, "big") + s.to_bytes(32, "big"))).decode()
    _jwt = (time.time(), tok)
    return tok


def clear_ids(e: dict) -> dict:
    """What a phone needs to show an alert's buttons and answer it without unlocking anything: the kind of buttons,
    and which request they answer. Ids only; what was asked stays sealed."""
    out = {}
    category = {"approval": "approval", "expired": "expired"}.get(e.get("kind", ""))
    if category:
        out["category"] = category
    if e.get("prompt_id"):
        out["prompt"], out["generation"] = str(e["prompt_id"])[:200], int(e.get("generation") or 0)
    if e.get("session_id") and category:
        out["session"] = str(e["session_id"])[:200]
    return out


def card_shows(d: dict, e: dict) -> bool:
    """An approval this phone answers on its Lock Screen card: the alert only waits quietly in Notification Center,
    with no sound and no buttons. If the card can't be started, a full alert follows (see start_live)."""
    return e.get("kind") == "approval" and not e.get("loud") and isinstance(d.get("live_start"), dict)


def apns_payload(d: dict, e: dict) -> dict:
    quiet = card_shows(d, e)
    level = "passive" if quiet else "time-sensitive" if asks(e) else "active"
    if d.get("alert_key"):
        try:
            alert = {"title": "Hermes", "body": "Open Hermsight to see what’s new."}
            aps = {"alert": alert, "mutable-content": 1, "interruption-level": level, **({} if quiet else {"sound": "default"})}
            ids = clear_ids(e)
            if "category" in ids:
                category = ids.pop("category")
                if not quiet:
                    aps["category"] = category
            return {"aps": aps, "event": e["id"], **ids, "e": seal(d, e)}
        except (ImportError, KeyError, ValueError):
            d = {**d, "preview": False}
    title, body = message(d, e)
    aps = {"alert": {"title": title, "body": body}, "sound": "default", "mutable-content": 1,
           "interruption-level": level,
           "thread-id": e.get("job_id") or e.get("session_id") or e.get("board_id") or "hermes",
           "category": "approval" if e["kind"] == "approval" else "expired" if e["kind"] == "expired"
           else "chat" if e.get("session_id")
           else "result" if e.get("job_id") and e["kind"] in ("cron", "failed") else ""}
    if quiet:
        aps.pop("sound", None)
        aps["category"] = ""
    out = {"aps": aps, "event": e["id"]}
    if e.get("job_id"):
        out["job"] = e["job_id"]
    if e.get("session_id"):
        out["session"] = e["session_id"]
    if e.get("board_id"):
        out["board"] = e["board_id"]
    if e.get("prompt_id"):
        out["prompt"], out["generation"] = e["prompt_id"], e.get("generation", 0)
    return out


def send_apns(d: dict, e: dict) -> None:
    a, cfg = d["apns"], _read(root() / "apns.json")
    if not isinstance(cfg, dict):
        raise ValueError("Apple push isn't configured on this computer (hermsight/apns.json is missing)")
    token, topic = str(a.get("token") or ""), str(a.get("topic") or "")
    if not re.fullmatch(r"[0-9a-f]{32,200}", token) or not re.fullmatch(r"[A-Za-z0-9.-]{3,120}", topic):
        raise ValueError("device token is not valid")
    host = "api.push.apple.com" if a.get("environment") == "production" else "api.sandbox.push.apple.com"
    headers = {
        "authorization": "bearer " + _apns_token(cfg),
        "apns-topic": topic,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "apns-collapse-id": (e.get("replaces") or e["id"])[:64],
        "apns-expiration": str(int(time.time() + 86400)),
    }
    body = json.dumps(apns_payload(d, e), ensure_ascii=False).encode()
    code, raw = h2.post(host, f"/3/device/{token}", headers, body, context())
    text = raw.decode("utf-8", "replace")
    if code == 200:
        return
    if code == 410 or "BadDeviceToken" in text or "Unregistered" in text:
        raise Gone(text)
    raise OSError(f"Apple push answered {code}: {text[:200]}")


def seal(d: dict, e: dict) -> str:
    """The alert, locked with the key only this computer and that iPhone have. Padded, so its length says nothing."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    key = base64.b64decode(d["alert_key"])
    if len(key) != 32:
        raise ValueError("alert key is not valid")
    title, body = message(d, e)
    o = {"id": e["id"], "kind": e["kind"], "title": title[:120], "body": body, "ts": e.get("ts") or ""}
    if e.get("about") and d.get("preview", True):
        o["about"] = str(e["about"])[:140]
    if e.get("job_id"):  # lets "Fewer alerts like this" on the phone find its automation
        o["job"] = str(e["job_id"])[:200]
    thread = e.get("job_id") or e.get("board_id") or e.get("session_id")
    if thread:  # alerts from one automation stack as one on the phone
        o["thread"] = str(thread)[:200]
    for a, b in (("session", "session_id"), ("board", "board_id"), ("prompt", "prompt_id")):
        if e.get(b):
            o[a] = str(e[b])[:200]
    if e.get("prompt_id"):
        o["generation"] = e.get("generation", 0)
    raw = json.dumps(o, ensure_ascii=False).encode()
    while len(raw) > 2000:  # shorten by characters, never in the middle of one
        o["body"] = o["body"][: int(len(o["body"]) * 0.8)].rstrip() + "…" if len(o["body"]) > 20 else ""
        raw = json.dumps(o, ensure_ascii=False).encode()
        if not o["body"]:
            break
    raw += b" " * (-len(raw) % 512)
    nonce = os.urandom(12)
    return base64.urlsafe_b64encode(nonce + AESGCM(key).encrypt(nonce, raw, b"locked-alert-1")).rstrip(b"=").decode()


def send_relay(d: dict, e: dict) -> None:
    r = d["relay"]
    u = urlsplit(str(r.get("url") or ""))
    if u.scheme != "https" and u.hostname not in ("127.0.0.1", "localhost") or not u.hostname:
        raise ValueError("relay address must use https")
    # Under the id of the alert it replaces, when it replaces one: the phone then shows it in that one's place.
    out = {"to": str(r["address"]), "id": (e.get("replaces") or e["id"])[:64], "ttl": STALE.get(e["kind"], 86400),
           "urgent": asks(e), **clear_ids(e)}
    if card_shows(d, e):
        out.pop("category", None)
        out["urgent"], out["quiet"] = False, True
    try:
        out["data"] = seal(d, e)
    except (ImportError, KeyError, ValueError):
        pass  # can't be locked: the phone still hears that something happened, and nothing more
    headers = {"Content-Type": "application/json", "User-Agent": "hermsight-push"}
    try:
        _post(f"{u.scheme}://{u.netloc}/v1/push", json.dumps(out).encode(), headers)
    except urllib.error.HTTPError as ex:
        if ex.code == 410:
            raise Gone("relay no longer knows this phone") from ex
        raise


ACTIONS_KEPT = 500  # lines of hermsight/actions.jsonl


def action_note(fields: dict) -> None:
    """One line in hermsight/actions.jsonl: what happened to an approval, from Hermes's side or the phone's. Only
    ids, steps and errors, never what was asked. It stays on this computer."""
    _append_actions([json.dumps({"ts": datetime.now(timezone.utc).isoformat(timespec="seconds"), **fields},
                                ensure_ascii=False, sort_keys=True)])


def _append_actions(lines: list[str]) -> None:
    p = root() / "actions.jsonl"
    try:
        old = p.read_text("utf-8").splitlines() if p.exists() else []
    except OSError:
        old = []
    keep = (old + [x for x in lines if x.strip()])[-ACTIONS_KEPT:]
    tmp = p.with_suffix(".tmp")
    tmp.write_text("\n".join(keep) + "\n", "utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, p)


def collect_actions() -> None:
    """What phones wrote about their alert buttons, folded into actions.jsonl in order."""
    d = root() / "actions"
    pieces = sorted(d.glob("*.jsonl"), key=lambda x: x.stat().st_mtime) if d.is_dir() else []
    for piece in pieces[:20]:
        try:
            got = []
            for line in piece.read_text("utf-8", "replace").splitlines()[-400:]:
                try:
                    v = json.loads(line)
                except ValueError:
                    continue
                if isinstance(v, dict):
                    got.append(json.dumps({k: str(x)[:300] for k, x in v.items()}, ensure_ascii=False, sort_keys=True))
            _append_actions(got)
        except OSError:
            continue
        piece.unlink(missing_ok=True)


def deliver_live(d: dict, event: str, s: dict, now: float, stale, dismiss) -> None:
    """One Lock Screen card update, by the person's own key when this computer has one, else by the relay."""
    from . import live
    cfg = _read(root() / "apns.json")
    if isinstance(cfg, dict) and isinstance(d.get("apns"), dict) and d["apns"].get("token") and h2 is not None:
        try:
            return live.send_apns(d, event, s, now, stale, dismiss, cfg, _apns_token, h2, context)
        except LookupError:
            if not d.get("relay"):
                raise
    if not isinstance(d.get("relay"), dict):
        raise LookupError("no way to reach this card")
    live.send_relay(d, event, s, now, stale, dismiss, _post)


def start_live(route: dict, p: dict, now: float) -> None:
    """Starts a Lock Screen card on a phone, through the relay, with the phone's push-to-start address."""
    r = route.get("relay") or {}
    u = urlsplit(str(r.get("url") or ""))
    if not u.hostname or (u.scheme != "https" and u.hostname not in ("127.0.0.1", "localhost")):
        raise ValueError("relay address must use https")
    body = {"to": str(r.get("address") or ""), "event": "start", "state": p["state"], "attributes": p["attributes"],
            "alert": p["alert"], "ts": int(now), "stale": int(p["state"].get("until") or now + 600), "urgent": True}
    try:
        _post(f"{u.scheme}://{u.netloc}/v1/live", json.dumps(body).encode(),
              {"Content-Type": "application/json", "User-Agent": "hermsight-push"})
    except Exception:
        loud_again(str(p["attributes"].get("sessionID") or ""), str(p["state"].get("prompt") or ""),
                   int(p["state"].get("generation") or 0))
        raise


def loud_again(session_id: str, prompt_id: str, generation: int) -> None:
    """The card couldn't be started: the approval comes as a full alert after all, in the quiet one's place."""
    kept = sys.__dict__.get("_hermsight_push_kept", {}).get("open", {}).get(prompt_id)
    if not kept:
        return
    _, alert_id, body = kept
    record({"kind": "approval", "title": "Approval needed", "body": body, "session_id": session_id,
            "prompt_id": prompt_id, "generation": generation, "loud": True, "replaces": alert_id}, log=False)


def channels(d: dict) -> list[str]:
    out = []
    if isinstance(d.get("apns"), dict) and d["apns"].get("token") and (root() / "apns.json").exists():
        out.append("apns")
    r = d.get("relay")
    if isinstance(r, dict) and r.get("url") and r.get("address"):
        out.append("relay")
    if isinstance(d.get("ntfy"), dict) and d["ntfy"].get("enabled"):
        out.append("ntfy")
    return out


def send(d: dict, e: dict) -> str:
    """One delivered channel is enough. The next one is tried only when the first fails."""
    ch, problems, gone = channels(d), [], 0
    if not ch:
        raise ValueError("no push channel is turned on for this device")
    for c in ch:
        try:
            {"apns": send_apns, "relay": send_relay, "ntfy": send_ntfy}[c](d, e)
            return c
        except Gone as ex:
            gone += 1
            problems.append(f"{c}: this app install no longer accepts pushes")
        except Exception as ex:
            problems.append(f"{c}: {ex}")
    raise (Gone if gone == len(ch) else OSError)("; ".join(problems))


def _usable(job) -> bool:
    if not isinstance(job, dict) or not isinstance(job.get("done"), list):
        return False
    e = job.get("event")
    return (isinstance(e, dict) and all(isinstance(e.get(k), str) for k in ("id", "kind"))
            and all(isinstance(job.get(k), (int, float)) for k in ("created", "next", "tries")))


def process_spool(now: float | None = None) -> float:
    """Sends what is due. Returns seconds until something else is."""
    now = time.time() if now is None else now
    wait = 30.0
    devs = devices()
    at = datetime.fromtimestamp(now, timezone.utc)
    try:
        morning(devs, at)
    except Exception as ex:  # the morning line must never hold up the alerts themselves
        _LOG.info("hermsight-push: morning line failed (%s)", type(ex).__name__)
    for p in sorted((root() / "spool").glob("*.json"), key=lambda x: x.stat().st_mtime if x.exists() else 0):
        job = _read(p)
        if not _usable(job):  # one damaged file must not hold up the rest
            p.unlink(missing_ok=True)
            continue
        e = job["event"]
        if now - job["created"] > STALE.get(e.get("kind"), 86400):
            for name in devs:
                if name not in job["done"]:
                    note(e, name, "expired")
            p.unlink(missing_ok=True)
            continue
        if job["next"] > now:
            wait = min(wait, job["next"] - now)
            continue
        left, failed = [], False
        reached = set(job.get("reached") or [])
        for name, d in devs.items():
            if name in job["done"]:
                continue
            if reaches(d) & reached:  # never twice to one phone, however many records it left
                job["done"].append(name)
                note(e, name, "same")
                continue
            if e.get("for") and e["for"] != name:  # meant for another phone
                job["done"].append(name)
                continue
            try:
                choice = decide(d, e, at)
                if choice in ("off", "silent", "held"):
                    note(e, name, choice)
                    if choice == "held":
                        hold(name, e)
                elif not channels(d):
                    # The app writes how to reach it each time it opens, and for a moment that can be missing.
                    if now - job["created"] < NO_ROUTE:
                        left.append(name)
                        if name not in job.setdefault("waiting", []):
                            job["waiting"].append(name)
                            note(e, name, "waiting")
                        continue
                    note(e, name, "unreachable")
                else:
                    note(e, name, "sent", send(d, e))
                    reached |= reaches(d)
                    job["reached"] = sorted(reached)
                job["done"].append(name)
            except Gone as ex:  # retrying can't help; the app registers again the next time it opens
                job["done"].append(name)
                note(e, name, "gone")
                _LOG.info("hermsight-push: a phone is gone")
            except Exception as ex:
                left.append(name)
                if not job["tries"]:
                    note(e, name, "retrying")
                failed = True
                _LOG.info("hermsight-push: will retry (%s)", type(ex).__name__)
        if not left:
            p.unlink(missing_ok=True)
            continue
        if failed:
            job["tries"] += 1
            job["next"] = now + min(300, 5 * 2 ** min(job["tries"] - 1, 6))
        else:  # only waiting for a phone to say where it is: that can change any second
            job["next"] = now + 10
        wait = min(wait, job["next"] - now)
        _write(p, job)
    return max(1.0, wait)


def process_requests() -> None:
    d = root() / "requests"
    for p in d.glob("*.json"):
        if not re.fullmatch(r"[0-9a-f-]{36}", p.stem):
            p.unlink(missing_ok=True)
            continue
        req = _read(p, 5_000)
        req = req if isinstance(req, dict) else {}
        p.unlink(missing_ok=True)
        dev = devices().get(str(req.get("device") or ""))
        try:
            if req.get("type") != "test" or dev is None:
                raise ValueError("this iPhone isn't registered yet")
            e = {"id": uuid.uuid4().hex, "kind": "test", "title": "Alerts are on",
                 "body": "Hermes can reach this iPhone."}
            res = {"ok": True, "event": e["id"], "via": send(dev, e)}
        except Exception as ex:
            res = {"ok": False, "error": str(ex)[:300]}
        _write(d / f"{p.stem}.result", res)
    for p in d.glob("*.result"):
        if time.time() - p.stat().st_mtime > 3600:
            p.unlink(missing_ok=True)


def _heartbeat() -> None:
    _write(root() / "bridge.json", {
        "version": VERSION,
        "seen_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "apns": (root() / "apns.json").exists(),
    })


def _run(stop: threading.Event | None = None, watcher_type=None) -> None:
    lock = open(root() / ".worker.lock", "w")
    while True:  # another process may be sending; take over when it goes away
        try:
            _lock(lock)
            break
        except OSError:
            if stop is None:
                time.sleep(3)
            elif stop.wait(3):
                lock.close()
                return
    beat = due = look = tidied = spooled = pulled = 0.0
    types = watcher_type if isinstance(watcher_type, (list, tuple)) else [watcher_type] if watcher_type else []
    watchers = [t(root(), record, _write) for t in types]
    while not (stop and stop.is_set()):
        try:
            now = time.time()
            if now - beat > 60:
                _heartbeat()
                beat = now
            process_requests()
            if watchers and now - look > 10:
                look = now
                for w in watchers:
                    try:
                        w.check()
                    except Exception as ex:  # a strange board or job must never stop the sending
                        _LOG.warning("hermsight-push: a check failed (%s)", type(ex).__name__)
            try:  # a chat in a terminal is another program: it leaves its alerts here without waking this one
                changed = (root() / "spool").stat().st_mtime
            except OSError:
                changed = spooled
            if _wake.is_set() or now >= due or changed != spooled:
                _wake.clear()
                spooled = changed
                due = now + process_spool()
            try:  # answers from alert buttons, first: a request is waiting on them
                from . import answers, live
                waiting = sys.__dict__.get("_hermsight_push_kept", {}).get("open")
                if waiting and now - pulled > 8:  # what phones that couldn't reach this computer left at the relay
                    pulled = now
                    answers.pull(devices(), root(), _post_json)
                answers.apply(root(), action_note, applied=lambda s, r, c: live.decided(s, r, c),
                              late=live.late)
            except Exception as ex:
                _LOG.info("hermsight-push: a reply from the phone was not applied yet (%s)", type(ex).__name__)
            try:
                collect_actions()
            except Exception as ex:
                _LOG.info("hermsight-push: could not read a phone's action notes (%s)", type(ex).__name__)
            try:  # the Lock Screen cards: never allowed to hold up an alert
                from . import live
                live.tick(root(), deliver_live, now, devices, start_live)
            except Exception as ex:
                _LOG.info("hermsight-push: a card update failed (%s)", type(ex).__name__)
            if now - tidied > 6 * 3600:
                tidied = now
                tidy()
                try:
                    from . import live
                    live.tidy(root(), now)
                except Exception:
                    pass
        except Exception as ex:
            _LOG.warning("hermsight-push: worker error (%s)", type(ex).__name__)
        _wake.wait(2)
    lock.close()  # the next worker, in this process or another, takes over


def in_gateway() -> bool:
    """Only the long-running gateway sends. `hermes hermsight` and other short commands load plugins too."""
    return "gateway" in sys.argv[:4] and not {"status", "stop", "restart", "install", "uninstall"} & set(sys.argv[:4])


def start_worker(watcher_type=None) -> threading.Event:
    stop = threading.Event()
    threading.Thread(target=_run, args=(stop, watcher_type), name="hermsight-push", daemon=True).start()
    return stop
