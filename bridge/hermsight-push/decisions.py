"""What was allowed and what was denied, so the chat on the phone can show it where it happened.

Hermes keeps the step an approval was for, not that the person was asked or what they said. One line per request in
hermsight/decisions.jsonl, readable only by the person, on this computer; it goes when its chat is deleted.
"""
from __future__ import annotations

import json
import os
import threading
import time
from pathlib import Path

FILE = "decisions.jsonl"
KEPT = 1000  # requests, the newest
CHOICES = {"once", "session", "always", "deny", "timeout"}  # what a person did, or didn't in time
_LOCK = threading.Lock()


def _read(root: Path) -> list[dict]:
    try:
        lines = (root / FILE).read_text("utf-8", "replace").splitlines()
    except OSError:
        return []
    out = []
    for line in lines:
        try:
            v = json.loads(line)
        except ValueError:
            continue
        if isinstance(v, dict):
            out.append(v)
    return out


def _write(root: Path, rows: list[dict]) -> None:
    p = root / FILE
    tmp = p.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
    os.replace(tmp, p)


def note(root: Path, prompt: str, session: str, choice: str, command: str, now: float | None = None) -> None:
    if choice not in CHOICES or not prompt or not session:
        return
    row = {"prompt": prompt, "session": session, "choice": choice, "command": command[:1200],
           "at": round(now or time.time())}
    with _LOCK:
        _write(root, [r for r in _read(root) if r.get("prompt") != prompt][-(KEPT - 1):] + [row])


def of(root: Path, session: str) -> list[dict]:
    with _LOCK:
        return [{k: v for k, v in r.items() if k != "session"} for r in _read(root) if r.get("session") == session]


def forget(root: Path, session: str) -> None:
    with _LOCK:
        rows = _read(root)
        left = [r for r in rows if r.get("session") != session]
        if len(left) != len(rows):
            _write(root, left)
