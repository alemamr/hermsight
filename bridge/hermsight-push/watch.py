"""Board alerts: the computer-side twin of Watch.swift. `tests/watch_vectors.json` keeps the two in step."""
from __future__ import annotations

import hashlib
import json
import os
import time
from datetime import datetime
from pathlib import Path

MAX_BOARD = 2_000_000


def display(v) -> str:
    if v is None:
        return ""
    if isinstance(v, bool):
        return "Yes" if v else "No"
    if isinstance(v, (int, float)):
        try:
            return str(int(v)) if float(v).is_integer() and abs(v) < 9e15 else f"{v:g}"
        except (OverflowError, ValueError):
            return ""
    if isinstance(v, str):
        return v
    if isinstance(v, list):
        return ", ".join(display(x) for x in v)
    return json.dumps(v, ensure_ascii=False, separators=(",", ":"))


def number(v):
    if isinstance(v, bool) or v is None:
        return None
    if isinstance(v, (int, float)):
        try:
            return float(v)
        except OverflowError:
            return None
    if not isinstance(v, str):
        return None
    digits, neg, scale, started = "", False, 1.0, False
    for c in v:
        if c.isascii() and c.isdigit():
            digits += c
            started = True
        elif c == "." and started:
            digits += c
        elif c == "," and started:
            continue
        elif not started and c in "-−":
            neg = True
        elif started:
            scale = {"k": 1e3, "m": 1e6}.get(c.lower(), 1.0)
            break
    digits = digits.rstrip(".")
    if not started:
        return None
    try:
        n = float(digits)
    except ValueError:
        return None
    return (-n if neg else n) * scale


def stamp(v):
    if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 < v < 1e16:
        s = float(v) / (1000 if v > 1e12 else 1)
        return s if s < 253_402_300_800 else None
    try:
        return datetime.fromisoformat(str(v)).timestamp()
    except (TypeError, ValueError, OverflowError, OSError):
        return None


def _entries(items):
    out = []
    for i, e in enumerate(items):
        o = e if isinstance(e, dict) else {}
        t = e if isinstance(e, str) else next((o[k] for k in ("title", "text") if isinstance(o.get(k), str)), None)
        if t is None:
            continue
        detail = next((o[k] for k in ("detail", "subtitle") if isinstance(o.get(k), str)), "")
        out.append((display(o.get("id")) or f"{i}-{t}", t, detail, o.get("done")))
    return out


def facts(board: dict) -> list[tuple[str, str, dict]]:
    """[(widget id, kind, {item id: (title, fields)})], in board order."""
    out, seen = [], set()
    for n, w in enumerate(board.get("widgets") if isinstance(board.get("widgets"), list) else []):
        if not isinstance(w, dict) or not isinstance(w.get("type"), str):
            continue
        t, items = w["type"], w.get("items") if isinstance(w.get("items"), list) else []
        wid = w["id"] if isinstance(w.get("id"), str) else f"{t}-{n}"
        rows: dict = {}
        if t == "stats":
            kind = "stats"
            for s in items:
                if isinstance(s, dict) and isinstance(s.get("label"), str):
                    rows.setdefault(s["label"], (s["label"], {"value": display(s.get("value"))}))
        elif t == "progress":
            kind = "progress"
            for s in items:
                if not isinstance(s, dict) or not isinstance(s.get("label"), str) or isinstance(s.get("value"), str):
                    continue
                if number(s.get("value")) is not None:
                    rows.setdefault(s["label"], (s["label"], {"value": s["value"], "total": s.get("total", 100)}))
        elif t in ("table", "kanban"):
            kind = "rows"
            cols = w["columns"] if isinstance(w.get("columns"), list) else []
            cols = [c.get("key") if isinstance(c, dict) else c for c in cols]
            cols = [c for c in cols if isinstance(c, str)]
            if not cols:
                continue
            for i, r in enumerate(w.get("rows") if isinstance(w.get("rows"), list) else []):
                if isinstance(r, list):
                    r = dict(zip(cols, r))
                if not isinstance(r, dict):
                    continue
                rid = display(r.get("id")) or display(r.get(cols[0])) or str(i)
                if rid in rows:
                    rid += f"#{i}"
                rows[rid] = (display(r.get(cols[0])), {k: v for k, v in r.items() if k != "id"})
        elif t in ("list", "links", "timeline"):
            kind = "list"
            for i, title, detail, _ in _entries(items):
                rows.setdefault(i, (title, {"detail": detail}))
        elif t == "checklist":
            kind = "checklist"
            for i, title, _, done in _entries(items):
                rows.setdefault(i, (title, {"done": "Yes" if done else "No"}))
        elif t in ("chart", "markdown", "text", "actions"):
            kind = ""
        else:
            continue
        if wid in seen:
            wid += f"-{n}"
        seen.add(wid)
        if kind:
            out.append((wid, kind, rows))
    return out


def hits(rule: dict, old: dict | None, new: dict, edits: dict | None = None,
         now: float | None = None) -> list[tuple[str, str]]:
    """[(event id, text)] for what has just become true."""
    if rule.get("enabled") is False or rule.get("deleted"):
        return []
    kind = rule.get("kind")
    want_w, want_i, field = (rule[k] if isinstance(rule.get(k), str) else "" for k in ("widget", "item", "field"))
    at = stamp(new.get("updated_at"))
    try:
        limit = float(rule.get("number") or 0)
    except (TypeError, ValueError, OverflowError):
        return []
    if not limit == limit or abs(limit) > 1e15:  # not a number
        return []

    def hit(key, text):
        raw = f"{rule.get('id')}|{key}|{int(at) if at else ''}"
        return "w" + hashlib.sha256(raw.encode()).hexdigest()[:24], text

    if kind == "stale":
        if at and limit > 0 and (time.time() if now is None else now) - at > limit * 3600:
            return [hit("stale", f"Not updated for {int(limit)} hours")]
        return []
    if old is None:
        return []

    def ok(fields):
        if kind == "equals":
            return display(fields.get(field)).casefold() == str(rule.get("value") or "").casefold()
        n = number(fields.get(field))
        return n is not None and (n < limit if kind == "below" else n > limit if kind == "above" else False)

    before = {w: r for w, _, r in facts(old)}
    touched = edits["edits"] if isinstance(edits, dict) and isinstance(edits.get("edits"), dict) else {}
    out = []
    for w, k, rows in facts(new):
        if want_w and w != want_w or kind == "new_item" and k not in ("rows", "list", "checklist"):
            continue
        prev = before.get(w, {})
        for i, (title, fields) in rows.items():
            if want_i and i != want_i:
                continue

            def mine(f):
                e = touched
                for step in (w, i, f):
                    e = e.get(step) if isinstance(e, dict) else None
                return isinstance(e, dict) and f in fields and e.get("value") == fields[f]

            was = prev.get(i)
            if kind == "new_item":
                if was is None:
                    out.append(hit(f"{w}/{i}", f"New: {title}"))
            elif kind == "changed":
                if was is None:
                    continue
                names = sorted(fields) if not field else [field]
                ch = [f for f in names if fields.get(f) != was[1].get(f) and not mine(f)]
                if ch:
                    v = display(fields.get(ch[0]))
                    out.append(hit(f"{w}/{i}", f"{title}: {v}" if v else f"{title} changed"))
            elif kind in ("equals", "below", "above"):
                if ok(fields) and not (was and ok(was[1])) and not mine(field):
                    out.append(hit(f"{w}/{i}", f"{title}: {display(fields.get(field))}"))
    if len(out) > 4:
        return [hit("many", f"{len(out)} matches. {'; '.join(t for _, t in out[:3])} and more")]
    return out


def _load(p: Path):
    try:
        if p.is_symlink() or p.stat().st_size > MAX_BOARD:
            return None
        for left in range(50, -1, -1):
            try:
                v = json.loads(p.read_text("utf-8"))
                return v if isinstance(v, dict) else None
            except PermissionError:  # Windows, while another program has it open
                if os.name != "nt" or not left:
                    raise
                time.sleep(0.02)
    except (OSError, ValueError, RecursionError):
        return None


class Watcher:
    """Compares each board with the last version it saw, kept on disk so a restart misses nothing."""

    def __init__(self, root: Path, record, write):
        self.root, self.record, self.write = root, record, write
        self.mtimes: dict[str, float] = {}

    def _rules(self, app: dict) -> list[dict]:
        """The phone's alerts, with what Hermes changed about them since."""
        found: dict = {}
        for r in [*(app.get("rules") or []), *((_load(self.root / "from-hermes.json") or {}).get("rules") or [])]:
            if isinstance(r, dict) and r.get("board"):
                old = found.get(r.get("id"))
                if old is None or (stamp(r.get("updatedAt")) or 0) > (stamp(old.get("updatedAt")) or 0):
                    found[r.get("id")] = r
        return list(found.values())

    def check(self, now: float | None = None) -> int:
        boards, seen = self.root / "boards", self.root / "watch"
        if not boards.is_dir():
            return 0
        seen.mkdir(mode=0o700, exist_ok=True)
        app = _load(self.root / "app.json") or {}
        rules = self._rules(app)
        fired = (_load(seen / ".fired.json") or {}).get("ids") or []
        sent, dirty = 0, False
        for p in sorted(boards.glob("*.json")):
            if p.name.endswith(".edits.json") or p.name.startswith("."):
                continue
            mine = [r for r in rules if r["board"] == p.stem]
            try:
                m = p.stat().st_mtime
            except OSError:
                continue
            moved = self.mtimes.get(p.name) != m
            if not moved and not any(r.get("kind") == "stale" for r in mine):
                continue
            new = _load(p)
            if new is None:  # half written or broken: look again next time
                continue
            old = _load(seen / p.name)
            edits = _load(boards / f"{p.stem}.edits.json")
            found = []
            for r in mine:
                try:
                    found += hits(r, old, new, edits, now)
                except Exception:  # one strange board or rule must not hide the others
                    continue
            for i, text in found:
                if i in fired:
                    continue
                title = str(new.get("title") or p.stem)[:80]
                self.record({"id": i, "kind": "board", "title": title, "body": text[:400], "board_id": p.stem})
                fired.append(i)
                sent, dirty = sent + 1, True
            if moved:
                self.write(seen / p.name, new)
                self.mtimes[p.name] = m
        if dirty:
            self.write(seen / ".fired.json", {"ids": fired[-500:]})
        return sent
