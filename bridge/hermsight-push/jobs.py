"""Scheduled jobs. Hermes keeps what every run said in its own folder. A run with something to say becomes an alert
here, whether a script or the agent produced it, and wherever else Hermes sends it. An alert is short, so the whole
of what the run said is kept beside the log for the app to open: the phone can then stand in for any chat app the
job used to report to."""
from __future__ import annotations

import hashlib
import json
import os
import re
import time
import uuid
from pathlib import Path

MAX_DOC = 400_000
MAX_KEPT = 60_000  # characters of one result kept for the app to open
OLD = 6 * 3600  # a run this long ago is history, not news: the computer was off or asleep
SILENT = {"[silent]", "silent", "no_reply", "no reply"}
_FIELD = re.compile(r"\*\*(Job ID|Run Time|Mode|Schedule|Status|Prompt Characters):\*\*\s*(.*)")
_FRAME = re.compile(r"\*\*Response Characters:\*\* (\d+)\n## Response\n\n")


def _answer(rest: str, fields: dict) -> str | None:
    """What the agent said at the end of a run. The lengths Hermes writes down keep a prompt that quotes a heading
    from being mistaken for the answer."""
    try:
        start = rest.index("## Prompt\n\n") + len("## Prompt\n\n") + int(fields["prompt characters"])
        m = _FRAME.match(rest, start + 2)
        if m:
            return rest[m.end():m.end() + int(m.group(1))]
    except (KeyError, ValueError):
        pass
    return rest.rpartition("## Response")[2] if "## Response" in rest else None


def _quiet(answer: str) -> bool:
    lines = [x.strip() for x in answer.strip().splitlines() if x.strip()]
    whole = answer.strip()
    return not lines or whole.lower() in SILENT or whole == "(No response generated)" or "[SILENT]" in (lines[0], lines[-1])


def said(doc: str) -> dict | None:
    """{"name", "body", "failed"} for a run with something to say. None for a quiet one, or a file that isn't a run."""
    lines = doc.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    if not lines[0].startswith("# Cron Job:"):
        return None
    name = lines[0][len("# Cron Job:"):].strip()
    failed = name.endswith("(FAILED)")
    if failed:
        name = name[:-len("(FAILED)")].strip()
    fields, at = {}, 1
    while at < len(lines):
        m = _FIELD.fullmatch(lines[at].strip())
        if m:
            fields[m.group(1).lower()] = m.group(2).strip()
        elif lines[at].strip():
            break
        at += 1
    rest = "\n".join(lines[at:])
    status = fields.get("status", "").lower()
    if status.startswith(("silent", "no_change")):
        return None
    if rest.startswith("## Prompt"):
        answer = _answer(rest, fields)
        if answer is None:  # it never got to an answer
            why = rest.rpartition("## Error")[2].strip().strip("`").strip() if "## Error" in rest else ""
            return {"name": name, "failed": True, "body": why}
        if _quiet(answer):
            return None
        return {"name": name, "failed": failed, "body": answer.strip()}
    body = rest[3:].strip() if rest.startswith("---") else rest.strip()
    failed = failed or "failed" in status or status.startswith("blocked")
    if not body and not failed:
        return None
    return {"name": name, "failed": failed, "body": body}


def _load(p: Path):
    try:
        v = json.loads(p.read_text("utf-8"))
        return v if isinstance(v, dict) else None
    except (OSError, ValueError, RecursionError):
        return None


class Watcher:
    """Remembers on disk how far it has read, so a restart neither repeats an alert nor misses one."""

    def __init__(self, root: Path, record, write, clean=None):
        self.home, self.root, self.record, self.write = root.parent, root, record, write
        self.clean = clean or (lambda s: " ".join(str(s).split()))
        self.dirs: dict[str, float] = {}

    def _keep(self, event_id: str, text: str) -> bool:
        """The whole result, readable by this user only, named after its alert. False when it couldn't be kept."""
        try:
            d = self.root / "results"
            d.mkdir(mode=0o700, exist_ok=True)
            tmp = d / f".{event_id}.tmp"
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(text[:MAX_KEPT])
            os.replace(tmp, d / f"{event_id}.md")
            return True
        except OSError:
            return False

    def _jobs(self) -> dict:
        try:
            v = json.loads((self.home / "cron" / "jobs.json").read_text("utf-8"))
        except (OSError, ValueError, RecursionError):
            return {}
        v = v.get("jobs") if isinstance(v, dict) else v
        return {str(j.get("id")): j for j in v if isinstance(j, dict)} if isinstance(v, list) else {}

    def check(self, now: float | None = None) -> int:
        out = self.home / "cron" / "output"
        if not out.is_dir():
            return 0
        now = time.time() if now is None else now
        place = self.root / "watch" / ".jobs.json"
        st = _load(place)
        if st is None or not isinstance(st.get("since"), (int, float)):
            # The first look: everything that already ran stays in the past.
            place.parent.mkdir(mode=0o700, exist_ok=True)
            self.write(place, {"since": now, "seen": {}, "failed": {}})
            return 0
        since = float(st["since"])
        seen = st["seen"] if isinstance(st.get("seen"), dict) else {}
        failures = st["failed"] if isinstance(st.get("failed"), dict) else {}
        found = []
        for d in os.scandir(out):
            try:
                if not d.is_dir(follow_symlinks=False):
                    continue
                changed = d.stat().st_mtime
                if self.dirs.get(d.name) == changed:
                    continue
                settled = True
                for f in os.scandir(d.path):
                    if not f.name.endswith(".md") or f.name.startswith(".") or f.is_symlink():
                        continue
                    m = f.stat().st_mtime
                    if m <= since or f"{d.name}/{f.name}" in seen:
                        continue
                    if now - m < 1:  # still being put in place: read it next time
                        settled = False
                        continue
                    found.append((m, d.name, f.name, f.path))
                if settled:
                    self.dirs[d.name] = changed
            except OSError:
                continue
        if not found:
            return 0
        jobs, sent = self._jobs(), 0
        for m, job_id, name, path in sorted(found):
            seen[f"{job_id}/{name}"] = m
            try:
                with open(path, encoding="utf-8", errors="replace") as f:
                    r = said(f.read(MAX_DOC))
            except OSError:
                continue
            if r is None:
                failures.pop(job_id, None)
                continue
            if r["failed"]:  # the same failure every few minutes is one piece of news
                mark = hashlib.sha256(r["body"].encode()).hexdigest()[:16]
                if failures.get(job_id) == mark:
                    continue
                failures[job_id] = mark
            else:
                failures.pop(job_id, None)
            if now - m > OLD or sent >= 8:
                continue
            job = jobs.get(job_id) or {}
            title = str(job.get("name") or r["name"] or "Scheduled job")[:80]
            e = {"kind": "failed" if r["failed"] else "cron", "title": f"{title} failed" if r["failed"] else title,
                 "body": self.clean(r["body"])[:600] or "Open Hermsight to see what happened.", "job_id": job_id}
            whole = r["body"].strip()
            if whole:
                e["id"] = uuid.uuid4().hex
                if self._keep(e["id"], whole):
                    e["more"] = True
            self.record(e)
            sent += 1
        newest = max(m for m, *_ in found)
        since = max(since, newest - 120)
        self.write(place, {"since": since, "seen": {k: v for k, v in seen.items() if v > since},
                           "failed": failures})
        return sent
