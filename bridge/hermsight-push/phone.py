"""What Hermes can do with the phone app: see what's in it, add goals, alerts and playbooks, and send a note.

Hermes writes only `from-hermes.json` and the app writes only `app.json`, so neither can overwrite the other. Both are
lists of things with an id and a time, and the newer one of each counts.
"""
from __future__ import annotations

import json
import re
import time
import uuid
from datetime import datetime, timezone

from . import delivery, watch

KINDS = {"goal": "goals", "alert": "rules", "playbook": "playbooks", "name": "names"}
RULES = ("new_item", "equals", "below", "above", "changed", "stale")
PERIODS = ("week", "month", "total")
LIMIT, MOST = 100, 2_000_000
_notes: list[float] = []


class Wrong(ValueError):
    """Something to tell Hermes, in words it can act on."""


def _now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _file(name: str) -> dict:
    v = delivery._read(delivery.root() / name, MOST)
    return v if isinstance(v, dict) else {}


def merged() -> dict[str, list[dict]]:
    """Everything that counts now, from both sides."""
    a, b = _file("app.json"), _file("from-hermes.json")
    out = {}
    for key in KINDS.values():
        found: dict[str, dict] = {}
        for x in [*(a.get(key) or []), *(b.get(key) or [])]:
            if not isinstance(x, dict) or not isinstance(x.get("id"), str):
                continue
            old = found.get(x["id"])
            if old is None or (watch.stamp(x.get("updatedAt")) or 0) > (watch.stamp(old.get("updatedAt")) or 0):
                found[x["id"]] = x
        out[key] = [x for x in found.values() if x.get("deleted") is not True]
    return out


def _boards() -> dict[str, dict]:
    out = {}
    folder = delivery.root() / "boards"
    for p in sorted(folder.glob("*.json")) if folder.is_dir() else []:
        if p.name.endswith(".edits.json") or p.name.startswith("."):
            continue
        b = delivery._read(p, MOST)
        if isinstance(b, dict):
            out[p.stem] = b
    return out


def _keeps_a_board(job: dict) -> bool:
    prompt = str(job.get("prompt") or "")
    return str(job.get("name") or "").startswith("Board: ") or ("/boards/" in prompt and ".json" in prompt)


def _job_names() -> set[str]:
    """What each scheduled job is called on this computer, in small letters."""
    try:
        v = json.loads((delivery.home() / "cron" / "jobs.json").read_text("utf-8"))
    except (OSError, ValueError):
        return set()
    v = v.get("jobs") if isinstance(v, dict) else v
    return {str(j.get("name") or "").strip().lower() for j in v if isinstance(j, dict)} - {""} if isinstance(v, list) else set()


def jobs_without_a_board() -> list[dict]:
    """Scheduled jobs that are running and that no board is built from. The same rule as `BoardIdeas.ideas` in the app."""
    try:
        v = json.loads((delivery.home() / "cron" / "jobs.json").read_text("utf-8"))
    except (OSError, ValueError):
        return []
    v = v.get("jobs") if isinstance(v, dict) else v
    jobs = [j for j in v if isinstance(j, dict) and isinstance(j.get("id"), str)] if isinstance(v, list) else []
    keepers = [str(j.get("prompt") or "") for j in jobs if _keeps_a_board(j)]
    out = []
    for j in jobs:
        if j.get("enabled") is False or j.get("state") == "paused" or _keeps_a_board(j):
            continue
        if any(f"/{j['id']}/" in k for k in keepers):
            continue
        s = j.get("schedule")
        out.append({"id": j["id"], "name": str(j.get("name") or "")[:120],
                    "schedule": j.get("schedule_display") or (s.get("display") if isinstance(s, dict) else s),
                    "results_folder": f"~/.hermes/cron/output/{j['id']}/"})
    return out[:LIMIT]


def countable(board: dict) -> dict[str, float]:
    """What a goal can aim at; the same names as `BoardFacts.numbers`."""
    out: dict[str, float] = {}
    status = {}
    for n, w in enumerate(board.get("widgets") if isinstance(board.get("widgets"), list) else []):
        if isinstance(w, dict) and isinstance(w.get("columns"), list):
            wid = w["id"] if isinstance(w.get("id"), str) else f"{w.get('type')}-{n}"
            status[wid] = [c["key"] for c in w["columns"]
                           if isinstance(c, dict) and c.get("kind") == "status" and isinstance(c.get("key"), str)]
    for wid, kind, items in watch.facts(board):
        if kind in ("stats", "progress"):
            for i, (_, f) in items.items():
                if (v := watch.number(f.get("value"))) is not None:
                    out[f"stat/{i}"] = v
        elif kind in ("rows", "list"):
            out[f"rows/{wid}"] = len(items)
            for c in status.get(wid, []):
                for _, f in items.values():
                    if s := watch.display(f.get(c)):
                        out[f"status/{wid}/{c}/{s}"] = out.get(f"status/{wid}/{c}/{s}", 0) + 1
        elif kind == "checklist":
            out[f"done/{wid}"] = sum(1 for _, f in items.values() if f.get("done") == "Yes")
    return out


def _put(key: str, thing: dict) -> None:
    path = delivery.root() / "from-hermes.json"
    with open(delivery.root() / ".from-hermes.lock", "w") as lock:
        delivery._lock(lock, wait=True)
        try:
            doc = json.loads(delivery._patient(path.read_text, "utf-8"))
        except FileNotFoundError:
            doc = {}
        except (ValueError, RecursionError):
            doc = None
        if not isinstance(doc, dict):  # damaged: kept aside, never written over
            delivery._patient(path.replace, path.with_name(f"from-hermes-unreadable-{int(time.time())}.json"))
            doc = {}
        rows = [x for x in doc.get(key) or [] if isinstance(x, dict) and x.get("id") != thing["id"]]
        doc[key] = [*rows, thing][-LIMIT:]
        delivery._write(path, doc)


def _text(a: dict, name: str, most: int, need=True) -> str:
    v = a.get(name)
    v = " ".join(v.split()) if isinstance(v, str) else ""
    if need and not v:
        raise Wrong(f"`{name}` is missing")
    return v[:most]


def _number(a: dict, name: str) -> float:
    n = watch.number(a.get(name))
    if n is None or n != n or abs(n) > 1e15:
        raise Wrong(f"`{name}` must be a number")
    return n


def _board(a: dict) -> tuple[str, dict]:
    boards, name = _boards(), _text(a, "board", 80)
    if name not in boards:
        raise Wrong(f"there is no board {name!r}. Boards: {', '.join(boards) or 'none yet'}")
    return name, boards[name]


def _old(key: str, a: dict) -> dict:
    i = a.get("id")
    if not i:
        return {}
    for x in merged()[key]:
        if x["id"] == i:
            return x
    raise Wrong(f"nothing has the id {i!r}")


def overview(_a: dict | None = None) -> dict:
    m, phone = merged(), _file("phone.json")
    return {
        "boards": [{"id": i, "title": b.get("title"), "summary": b.get("summary"), "updated_at": b.get("updated_at"),
                    "can_be_counted": countable(b)}
                   for i, b in _boards().items()],
        "goals": m["goals"], "alerts": m["rules"], "playbooks": m["playbooks"],
        "automation_names": {x["id"]: x.get("title") for x in m["names"]},
        "scheduled_jobs_without_a_board": jobs_without_a_board(),
        "waiting_for_the_user": phone.get("loose") or [], "progress": phone.get("progress") or [],
        "phone_last_seen": phone.get("at"), "phones": len(delivery.devices()),
    }


def save(a: dict) -> dict:
    kind = a.get("kind")
    if kind not in KINDS:
        raise Wrong("`kind` must be goal, alert, playbook or name")
    key = KINDS[kind]
    if kind == "name":
        # What the person's phone calls a scheduled job. The job itself keeps its name.
        job, known = _text(a, "job", 120).strip().lower(), _job_names()
        if job not in known:
            raise Wrong(f"there is no automation named {job!r}. Automations: {', '.join(sorted(known)) or 'none'}")
        title = _text(a, "title", 60)
        if re.search(r"[_/\\]|\w-\w+-\w", title) or title == title.lower():
            raise Wrong("`title` should read as a name a person would use: a few plain words, capitalised, no ids")
        _put(key, {"id": job, "title": title, "updatedAt": _now(), "deleted": False})
        return {"saved": kind, "id": job}
    old = _old(key, a)
    if not old and len(merged()[key]) >= LIMIT:
        raise Wrong(f"there are already {LIMIT}. Remove one first")
    thing = {**old, "id": old.get("id") or str(uuid.uuid4()), "updatedAt": _now(), "deleted": False}
    if kind == "goal":
        board, b = _board({**old, **a})
        period = a.get("period") or old.get("period") or "total"
        if period not in PERIODS:
            raise Wrong("`period` must be week, month or total")
        metric, known = _text({**old, **a}, "metric", 200), countable(b)
        if metric not in known and not metric.startswith("status/"):
            raise Wrong(f"`metric` must be one of {', '.join(sorted(known)[:40]) or 'none: this board counts nothing'}")
        thing.update(title=_text({**old, **a}, "title", 80), board=board, period=period, metric=metric,
                     target=_number({**old, **a}, "target"))
    elif kind == "alert":
        board, b = _board({**old, **a})
        when = a.get("when") or old.get("kind")
        if when not in RULES:
            raise Wrong("`when` must be one of " + ", ".join(RULES))
        both = {**old, **a}
        if when in ("below", "above") and both.get("number") is None:
            raise Wrong("`number` is missing")
        if when == "equals" and not both.get("value"):
            raise Wrong("`value` is missing")
        thing.update(board=board, boardTitle=str(b.get("title") or board)[:80], kind=when,
                     widget=_text(both, "widget", 80, False), item=_text(both, "item", 120, False),
                     field=_text(both, "field", 80, False), value=_text(both, "value", 200, False),
                     number=_number(both, "number") if both.get("number") is not None else 0,
                     enabled=both.get("enabled") is not False)
    else:
        steps = a.get("steps") or old.get("steps")
        steps = [steps] if isinstance(steps, str) else steps
        if not isinstance(steps, list) or not steps or not all(isinstance(s, str) and s.strip() for s in steps):
            raise Wrong("`steps` must be a list of messages")
        icon = str(a.get("icon") or old.get("icon") or "bolt.fill")
        thing.update(title=_text({**old, **a}, "title", 80), steps=[s.strip()[:4000] for s in steps[:12]],
                     icon=icon if re.fullmatch(r"[a-z0-9.]{1,60}", icon) else "bolt.fill",
                     accent=str(old.get("accent") or "indigo"), uses=int(old.get("uses") or 0))
    _put(key, thing)
    return {"saved": kind, "id": thing["id"]}


def remove(a: dict) -> dict:
    kind = a.get("kind")
    if kind not in KINDS:
        raise Wrong("`kind` must be goal, alert, playbook or name")
    if not a.get("id"):
        raise Wrong("`id` is missing")
    old = _old(KINDS[kind], a)
    _put(KINDS[kind], {**old, "deleted": True, "updatedAt": _now()})
    return {"removed": kind, "id": old["id"]}


def notify(a: dict, session_id: str = "") -> dict:
    now = time.time()
    _notes[:] = [t for t in _notes if now - t < 3600]
    if len(_notes) >= 12:
        raise Wrong("that's 12 notes in the last hour, which is enough. Say it in the chat instead")
    if not delivery.devices():
        raise Wrong("no phone is connected for alerts")
    _notes.append(now)
    e = {"kind": "note", "title": _text(a, "title", 80), "body": _text(a, "body", 400, False),
         "session_id": str(session_id or "")}
    # A helper can't put a question on the person's screen, so it sends a note and waits. Sent as any other note,
    # that request looked like news and went unanswered: four times in one night, for one six-digit code.
    if a.get("needs_reply") is True or _asks(e["title"] + " " + e["body"]):
        e["ask"] = True
    board = a.get("board")
    if isinstance(board, str) and board in _boards():
        e["board_id"] = board
    delivery.record(e)
    return {"sent": True}


_ASKS = ("reply", "respond", "answer me", "tell me", "send me", "let me know", "what is it", "which one",
         "need your", "needs your", "need you", "needs you", "waiting for you", "waiting on you", "your go-ahead",
         "confirm", "choose", "pick one", "?")


def _asks(text: str) -> bool:
    t = text.lower()
    return any(cue in t for cue in _ASKS)


def _tool(work):
    def run(args=None, **kw):
        try:
            a = args if isinstance(args, dict) else {}
            r = work(a, kw.get("session_id") or "") if work is notify else work(a)
            return json.dumps(r, ensure_ascii=False)
        except Wrong as ex:
            return json.dumps({"error": str(ex)}, ensure_ascii=False)
        except Exception as ex:  # never the text: it is the person's
            return json.dumps({"error": f"that didn't work ({type(ex).__name__})"})
    return run


def _schema(name: str, description: str, properties: dict, required: list[str]) -> dict:
    return {"name": name, "description": description,
            "parameters": {"type": "object", "properties": properties, "required": required}}


_S, _KIND = {"type": "string"}, {"type": "string", "enum": list(KINDS)}
TOOLS = [
    ("phone_overview", overview, _schema(
        "phone_overview", "What is in the user's phone app: boards, goals and their progress, alerts, playbooks, "
        "what is waiting for the user, and which scheduled jobs have no board yet.", {}, [])),
    ("phone_save", save, _schema(
        "phone_save", "Add or change something in the user's phone app. Give `id` only to change an existing one. "
        "A goal counts something on a board; an alert tells the phone when a board changes in a certain way; a "
        "playbook is one or more messages the user sends again and again, with {{blanks}} they fill in; a name is "
        "what the phone calls a scheduled automation whose own name was made for a program (give `job`, its current "
        "name, and `title`, two to four plain words). Use it when the user asks.",
        {"kind": _KIND, "id": _S, "title": _S, "board": {**_S, "description": "board id"},
         "job": {**_S, "description": "name: the automation's current name"},
         "metric": {**_S, "description": "goal: one of the board's `can_be_counted` names"},
         "target": {"type": "number"}, "period": {"type": "string", "enum": list(PERIODS)},
         "when": {"type": "string", "enum": list(RULES)}, "widget": {**_S, "description": "alert: widget id"},
         "item": {**_S, "description": "alert: one item's id or label, empty for any"}, "field": _S, "value": _S,
         "number": {"type": "number"}, "enabled": {"type": "boolean"},
         "steps": {"type": "array", "items": _S}, "icon": {**_S, "description": "SF Symbol name"}}, ["kind"])),
    ("phone_remove", remove, _schema(
        "phone_remove", "Remove a goal, alert or playbook from the user's phone app. Only when the user asks.",
        {"kind": _KIND, "id": _S}, ["kind", "id"])),
    ("phone_notify", notify, _schema(
        "phone_notify", "Send the user's phone a short note. They already hear when a task ends or needs an answer, so "
        "use it for something worth knowing meanwhile, or when they asked to be told. If you are waiting for "
        "something only they have (a code, a choice, a yes), set needs_reply: it reaches them as a question they can "
        "answer, and their answer arrives in the main chat, not in a helper's.",
        {"title": _S, "body": _S, "board": {**_S, "description": "board id to open"},
         "needs_reply": {"type": "boolean", "description": "true when you are waiting for their answer"}}, ["title"])),
]


def register(ctx) -> None:
    for name, work, schema in TOOLS:
        ctx.register_tool(name=name, toolset="phone", schema=schema, handler=_tool(work),
                          description=schema["description"], emoji="📱")
