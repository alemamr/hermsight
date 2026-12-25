"""What Hermes made for the person: pages, games, documents, pictures, sound. The app lists them in one place.

Hermes puts a file wherever the task is, and says so only in the chat. Each file it wrote or handed over is noted here
by its path, in hermsight/made.jsonl, readable only by the person, on this computer. Nothing is copied. A file that is
gone leaves the list, and a deleted chat leaves its files without the chat's name on them.
"""
from __future__ import annotations

import html
import json
import os
import re
import threading
import time
from pathlib import Path

FILE = "made.jsonl"
KEPT = 300  # files, the newest
KINDS = {
    "page": {"html", "htm"},
    "document": {"pdf", "docx", "xlsx", "pptx", "csv", "rtf", "epub", "md", "txt", "pages", "numbers", "key"},
    "picture": {"png", "jpg", "jpeg", "gif", "webp", "heic", "svg"},
    "sound": {"mp3", "m4a", "wav", "ogg", "opus", "flac", "aac"},
    "film": {"mp4", "mov", "m4v", "webm"},
}
# Written along the way in every kind of task. They count only when Hermes hands one over.
NOTES = {"md", "txt", "csv", "svg"}
# Where Hermes keeps what it makes, inside its own folder: also shows what is from before this list.
FOLDERS = ("games", "reports", "artifacts", "documents")
MAKERS = {"image_generate", "video_generate", "text_to_speech"}
OPENERS = {"desktop_preview", "open_preview"}
_GIVEN = re.compile(r"""::preview\{[^}\n]*?file=["']([^"'\n]+)["']|MEDIA:[ \t]*(?:"([^"\n]+)"|`([^`\n]+)`|(\S+))""")
_TITLE = re.compile(rb"(?is)<title[^>]*>(.{1,400}?)</title>")
_LOCK = threading.Lock()


def kind(path: str) -> str:
    ext = os.path.splitext(path)[1][1:].lower()
    return next((k for k, v in KINDS.items() if ext in v), "")


def _whole(path) -> str:
    """A full path, or nothing: what is relative to a folder nobody named can't be found again."""
    p = os.path.expanduser(str(path or "").strip().removeprefix("file://"))
    return os.path.normpath(p) if os.path.isabs(p) else ""


def _own(path: str, home: Path) -> bool:
    """Hermes's own keeping (skills, memory, caches) and the insides of a code project are not things it made to be
    looked at."""
    try:
        first = Path(path).relative_to(home).parts[0]
    except (ValueError, IndexError):
        parts = Path(path).parts
        return any(x in ("node_modules", ".git", "site-packages", "__pycache__") for x in parts)
    return first not in (*FOLDERS, "cron", "image_cache", "audio_cache", "video_cache", "images", "audio", "outputs",
                         "workspace")


def written(tool_name: str, args, result) -> list[str]:
    """The files one finished step left behind that are worth listing."""
    args = args if isinstance(args, dict) else {}
    try:
        r = json.loads(result) if isinstance(result, str) else result
    except ValueError:
        r = None
    r = r if isinstance(r, dict) else {}
    if r.get("error") or r.get("success") is False:
        return []
    if tool_name == "write_file":
        p = _whole(r.get("resolved_path") or args.get("path"))
        return [p] if p and kind(p) and os.path.splitext(p)[1][1:].lower() not in NOTES else []
    if tool_name in MAKERS:
        found = [r.get(k) for k in ("image", "video", "file_path", "path")]
        return [p for p in map(_whole, found) if p and kind(p)]
    if tool_name in OPENERS:
        p = _whole(args.get("url") or args.get("path") or args.get("file"))
        return [p] if p and kind(p) else []
    return []


def given(answer: str) -> list[str]:
    """The files an answer hands to the person."""
    out = []
    for m in _GIVEN.finditer(answer or ""):
        p = _whole(next(g for g in m.groups() if g).rstrip(".,;:)"))
        if p and kind(p) and p not in out:
            out.append(p)
    return out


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
        if isinstance(v, dict) and isinstance(v.get("path"), str):
            out.append(v)
    return out


def _write(root: Path, rows: list[dict]) -> None:
    root.mkdir(parents=True, exist_ok=True)
    p = root / FILE
    tmp = p.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
    os.replace(tmp, p)


def note(root: Path, home: Path, paths: list[str], session: str, now: float | None = None) -> None:
    paths = [p for p in paths if not _own(p, home)]
    if not paths:
        return
    with _LOCK:
        rows = [r for r in _read(root) if r["path"] not in paths]
        rows += [{"path": p, "session": session, "at": round(now or time.time())} for p in paths]
        _write(root, rows[-KEPT:])


def forget(root: Path, session: str) -> None:
    """The chat is gone; the files are not."""
    with _LOCK:
        rows = _read(root)
        if any(r.get("session") == session for r in rows):
            _write(root, [{**r, "session": ""} if r.get("session") == session else r for r in rows])


def _older(home: Path) -> list[str]:
    out = []
    for name in FOLDERS:
        top = home / name
        for folder, inside, files in os.walk(top):
            deep = len(Path(folder).relative_to(top).parts)
            inside[:] = [] if deep >= 3 else [d for d in inside if not d.startswith((".", "node_modules"))]
            out += [os.path.join(folder, f) for f in files if not f.startswith(".") and kind(f)]
            if len(out) >= KEPT:
                return out[:KEPT]
    return out


def _title(path: str) -> str:
    """What a page calls itself. Its file is usually index.html, which says nothing in a list."""
    try:
        with open(path, "rb") as f:
            m = _TITLE.search(f.read(65536))
    except OSError:
        return ""
    return " ".join(html.unescape(m.group(1).decode("utf-8", "replace")).split())[:120] if m else ""


def listed(root: Path, home: Path) -> list[dict]:
    """The newest first, only what is still there."""
    with _LOCK:
        rows = _read(root)
    known = {r["path"]: r for r in rows}
    out = []
    for p in [*known, *(x for x in _older(home) if x not in known)]:
        try:
            s = os.stat(p)
        except OSError:
            continue
        if not os.path.isfile(p):
            continue
        k = kind(p)
        out.append({"path": p, "name": os.path.basename(p), "kind": k, "size": s.st_size, "at": round(s.st_mtime),
                    "session_id": str((known.get(p) or {}).get("session") or ""),
                    **({"title": t} if k == "page" and (t := _title(p)) else {})})
    return sorted(out, key=lambda r: -r["at"])[:KEPT]
