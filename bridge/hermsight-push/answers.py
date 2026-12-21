"""Answers to approvals, from an alert's buttons or the Lock Screen card, as small files the phone writes.

A phone woken for one button has seconds. Starting the app and opening its live connection takes too long and fails
when iOS has closed the connection the app had. So the phone sends one plain, signed-in request that writes a file
here, and this applies it, inside Hermes, the way Hermes's own approval.respond does: through its approval gate, by
the request's id. A request that is no longer waiting is left alone, and each answer is applied once.
"""
from __future__ import annotations

import json
import re
import time
from pathlib import Path

CHOICES = {"once", "deny", "session", "always"}
OLD = 3600  # an answer not applied within the hour is for a request long gone


def _gate():
    from approval import gate  # Hermes's own; absent where Hermes isn't
    return gate


def waiting_in(gate, request_id: str) -> str | None:
    """The chat whose queue holds this request, if it is still waiting."""
    queues = getattr(gate, "_gateway_queues", {})
    lock = getattr(gate, "_lock", None)
    keys = list(queues) if lock is None else _keys(lock, queues)
    for key in keys:
        if any(str(p.get("request_id") or "") == request_id for p in gate.list_gateway_approvals(key)):
            return key
    return None


def _keys(lock, queues):
    with lock:
        return list(queues)


def apply(root: Path, note, gate=None, now: float | None = None, applied=None, late=None) -> int:
    """Applies every answer the phone left. `note(fields)` records what became of each; `late(session, prompt)` hears
    of one whose request had already ended. Returns how many took."""
    folder = root / "answers"
    if not folder.is_dir():
        return 0
    now = now or time.time()
    done = 0
    for p in sorted(folder.glob("*.json")):
        try:
            a = json.loads(p.read_text("utf-8")[:2000])
        except (OSError, ValueError):
            p.unlink(missing_ok=True)
            continue
        rid = str(a.get("prompt") or "") if isinstance(a, dict) else ""
        choice = str(a.get("choice") or "") if isinstance(a, dict) else ""
        base = {"from": "hermes", "prompt": rid, "choice": choice, "via": str(a.get("from") or "phone")[:40]}
        if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,200}", rid) or choice not in CHOICES:
            note({**base, "step": "answer from the phone was not readable"})
            p.unlink(missing_ok=True)
            continue
        try:
            g = gate or _gate()
            key = waiting_in(g, rid)
            if key is None:
                note({**base, "step": "answer from the phone came after the request had ended"})
                if late:
                    late(str(a.get("session") or ""), rid)
            else:
                n = g.resolve_gateway_approval(key, choice, request_id=rid)
                note({**base, "step": "answer from the phone applied" if n else "answer from the phone not taken"})
                if n and applied:  # the Lock Screen card says what was decided
                    applied(str(a.get("session") or ""), rid, choice)
                done += 1 if n else 0
        except ImportError:
            return done  # not inside Hermes: the gateway's own copy of this applies it
        except Exception as ex:
            if now - p.stat().st_mtime < OLD:
                note({**base, "step": f"answer from the phone will be tried again ({type(ex).__name__})"})
                continue
            note({**base, "step": "answer from the phone gave up"})
        p.unlink(missing_ok=True)
    return done


# ---- answers that came by the relay -----------------------------------------------------------------------------
# A phone that can't reach this computer leaves its answer at the relay instead, sealed with the key only the two of
# them have, under a box name only they can work out. While an approval waits, this collects them.

def box(alert_key_b64: str) -> str:
    import base64
    import hashlib
    return hashlib.sha256(b"hermsight-answers|" + base64.b64decode(alert_key_b64)).hexdigest()[:32]


def unseal(alert_key_b64: str, item: str) -> dict | None:
    import base64
    try:
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        raw = base64.urlsafe_b64decode(item + "=" * (-len(item) % 4))
        v = json.loads(AESGCM(base64.b64decode(alert_key_b64)).decrypt(raw[:12], raw[12:], b"answer-1"))
        return v if isinstance(v, dict) else None
    except Exception:
        return None  # not sealed with this phone's key: not from this phone


def pull(devices: dict, root: Path, post) -> int:
    """Fetches what each phone left at the relay and lays it down beside the answers it sends directly, where
    apply() takes it. `post(url, body)` returns the relay's JSON."""
    got = 0
    folder = root / "answers"
    for d in devices.values():
        r, key = d.get("relay") or {}, d.get("alert_key")
        if not (isinstance(r, dict) and r.get("url") and key):
            continue
        try:
            items = (post(str(r["url"]).rstrip("/") + "/v1/answers", {"box": box(key)}) or {}).get("items") or []
        except Exception:
            continue
        for item in items[:20]:
            a = unseal(key, str(item))
            if not a or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,200}", str(a.get("prompt") or "")):
                continue
            folder.mkdir(exist_ok=True)
            (folder / f"{a['prompt']}-{a.get('choice', '')}-relay.json").write_text(
                json.dumps({**a, "from": str(a.get("from") or "alert") + " by the relay"}), "utf-8")
            got += 1
    return got
