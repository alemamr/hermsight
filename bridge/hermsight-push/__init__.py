"""hermsight-push: durable notifications for the Hermsight iPhone app.

Hooks only append to a log and drop a file in a spool, so they never slow a turn. One worker thread, held by
whichever gateway process owns the lock, does the sending and keeps retrying until it works or goes stale.
"""
from __future__ import annotations

import functools
import logging
import re
import sys
import threading
import time
from pathlib import Path

from . import answers, browser, decisions, delivery, jobs, live, made, phone, watch  # now: a reload may take the modules away while the worker starts

_LOG = logging.getLogger("hermes_plugins.hermsight_push")
# Hermes reloads every plugin when any one of them changes, which can be in the middle of a task. Turns in progress
# are kept outside this module so a reload doesn't lose them.
_KEPT = sys.__dict__.setdefault("_hermsight_push_kept", {"turns": {}, "lock": threading.Lock()})
_TURNS: dict[str, dict] = _KEPT["turns"]
# Approvals waiting on the person: when each was asked, the alert it went out as, and what it asked.
_OPEN: dict[str, tuple[float, str, str]] = _KEPT.setdefault("open", {})
# The same approvals, for ringing once more shortly before one runs out: when, and the alert to send.
_REMIND: dict[str, dict] = _KEPT.setdefault("reminders", {})
# When the person last wrote or answered in each chat: a finish in a chat they are using rings at any hour.
_TOUCHED: dict[str, float] = _KEPT.setdefault("touched", {})
# The wait that just ended on this thread. Hermes says next, on the same thread, what was decided.
_HERE = _KEPT.setdefault("here", threading.local())
_LOCK = _KEPT["lock"]
LAST_CALL = 120  # seconds before an approval runs out that it rings again
_REASONS = {"max_iterations_reached": "It hit the step limit.", "budget_exhausted": "It ran out of its run budget.",
            "context_overflow": "It ran out of context space."}


def _key(session_id="", turn_id="", **_):
    return str(turn_id or session_id or "")


def _touch(session_id) -> None:
    with _LOCK:
        _TOUCHED[str(session_id or "")] = time.time()
        for k in sorted(_TOUCHED, key=_TOUCHED.get)[:-200]:
            _TOUCHED.pop(k, None)


def _start(session_id="", turn_id="", user_message="", parent_session_id="", **_):
    k = _key(session_id, turn_id)
    if not k or parent_session_id:  # helpers and subagents are not the person's own turns
        return None
    with _LOCK:
        t = _TURNS.setdefault(k, {"started": time.time(), "ask": user_message if isinstance(user_message, str) else ""})
        t.setdefault("session", str(session_id or ""))
        if len(_TURNS) > 200:
            for old in sorted(_TURNS, key=lambda x: _TURNS[x]["started"])[:100]:
                _TURNS.pop(old, None)
    live.turn(session_id)
    # Hermes's own nudges (a heartbeat, a standing goal, a helper's report) all begin with a bracket.
    if isinstance(user_message, str) and user_message.strip() and not user_message.lstrip().startswith("["):
        _touch(session_id)
    return None


def _answer(session_id="", turn_id="", assistant_response="", **_):
    k = _key(session_id, turn_id)
    if k and assistant_response:
        with _LOCK:
            if k in _TURNS:
                _TURNS[k]["answer"] = str(assistant_response)
    if assistant_response:
        _made(session_id, made.given(str(assistant_response)))
    return None


def _made(session_id, paths: list[str]) -> None:
    try:
        if paths:
            made.note(delivery.root(), delivery.home(), paths, str(session_id or ""))
    except Exception as ex:  # never the path: it is the person's
        _LOG.warning("hermsight-push: could not note a file Hermes made (%s)", type(ex).__name__)


def _stepped(tool_name="", args=None, result=None, session_id="", **kw):
    live.stepped(session_id=session_id, **kw)
    _made(session_id, made.written(str(tool_name), args, result))


def _done(session_id="", turn_id="", completed=False, failed=False, interrupted=False, platform="",
          turn_exit_reason="", **_):
    try:
        with _LOCK:
            t = _TURNS.pop(_key(session_id, turn_id), None) or (_TURNS.pop(str(session_id), None) if turn_id else None)
        live.end(session_id, "Stopped" if interrupted else "Didn't finish" if failed or not completed else "Done")
        try:
            browser.quiet()
        except Exception:
            pass
        if t is None or interrupted:  # a helper run, or the person pressed Stop
            return None
        secs = time.time() - t["started"]
        with _LOCK:
            touched = _TOUCHED.get(str(session_id or ""))
        bad = bool(failed or not completed)
        cron = str(platform or "").lower() == "cron"
        if cron and (delivery.home() / "cron" / "output").is_dir():
            return None  # what a scheduled run said is read from where Hermes keeps it, silence and all
        body = delivery.plain(t.get("answer", ""))
        why = live.trouble(session_id)
        if bad and why:
            body = why
        if bad and not body:
            reason = str(turn_exit_reason or "").split("(", 1)[0].strip()
            body = _REASONS.get(reason, "Open the chat to see how far it got.")
        delivery.record({"kind": "failed" if bad else "cron" if cron else "done",
                         "title": delivery.headline(t.get("ask", ""), cron),
                         "body": body[:600], "session_id": str(session_id or ""), "seconds": round(secs),
                         **({"around_s": round(time.time() - touched)} if touched else {})})
    except Exception as ex:  # never the text: it is the person's
        _LOG.warning("hermsight-push: could not record the end of a turn (%s)", type(ex).__name__)
    return None


_SCRIPT = re.compile(r"(?s)^(.*?<<\s*['\"]?(\w+)['\"]?[^\n]*\n)(.*)$")
_TELLS = re.compile(r"https?://|\bopen\(|write|read_|remove|unlink|rmtree|rmdir|mkdir|shutil|rename|subprocess|os\.system|popen|"
                    r"requests|httpx|urlopen|fetch\(|smtplib|sqlite3|terminal\(|web_|patch\(|glob|listdir|walk\(|to_csv|to_json|"
                    r"\beval\(|\bexec\(|^\s*#|^\s*[\"']{3}|^\s*\w+\s*=\s*(?:\w+\()*[rf]?['\"]", re.I)


def _gist(command: str, most: int) -> str:
    """A command short enough for an alert. One with a script inside keeps the lines that say what the script touches;
    cut at the front like any other text, it would be its imports. The phone puts these lines into words."""
    if len(command) <= most:
        return command
    m = _SCRIPT.match(command)
    if not m:
        return command[:most]
    out, left = [], most - len(m[1])
    for line in m[3].splitlines():
        if line.strip() == m[2]:
            break
        line = line.rstrip()[:240]
        if _TELLS.search(line):
            if len(line) + 1 > left:
                break
            out.append(line)
            left -= len(line) + 1
    return (m[1] + "\n".join(out))[:most] if out else command[:most]


def _asked_for(session_id: str) -> str:
    """What the person had asked for in this chat's running turn, first line only."""
    with _LOCK:
        t = next((t for t in reversed(list(_TURNS.values())) if t.get("session") == str(session_id)), None)
    line = next((x.strip() for x in str((t or {}).get("ask") or "").splitlines() if x.strip()), "")
    return line[:140]


def _prompt(session_id="", kind="", prompt_id="", execution_generation=0, params=None, **kw):
    try:
        p = params if isinstance(params, dict) else kw
        if kind not in ("approval", "clarify", "sudo", "secret"):
            return None
        question = p.get("question") or ""
        if not question and isinstance(p.get("questions"), list) and p["questions"]:
            question = str((p["questions"][0] or {}).get("question", ""))
        body = str(p.get("command") or question or p.get("description") or p.get("prompt")
                   or "Open the chat to answer.")
        approval = kind == "approval"
        now = time.time()
        wait = _wait(p) if approval else 0.0
        live.waiting(session_id, prompt_id, execution_generation, approval, _gist(body, live.WORDS) if approval else "",
                     until=now + wait if approval else None)
        title = {"approval": "Approval needed", "clarify": "Hermes has a question"}.get(kind, "Hermes needs a password")
        if approval:
            body = _gist(body, 1200)
        about = _asked_for(session_id) if approval else ""
        e = delivery.record({"kind": "approval" if approval else "question",
                             "title": title, **({"about": about} if about else {}),
                             "body": body[:1200 if approval else 400], "session_id": str(session_id or ""),
                             "prompt_id": str(prompt_id or ""), "generation": int(execution_generation or 0)})
        delivery.action_note({"from": "hermes", "step": "asked", "kind": kind, "prompt": str(prompt_id or ""),
                              "session": str(session_id or ""), "generation": str(execution_generation or 0),
                              "alert": e["id"]})
        if approval and prompt_id:
            o = (now, e["id"], body[:1200])
            with _LOCK:
                _OPEN[str(prompt_id)] = o
                for k in list(_OPEN)[:-50]:
                    _OPEN.pop(k, None)
                if wait >= 2 * LAST_CALL:
                    _REMIND[str(prompt_id)] = {"at": now + wait - LAST_CALL, "event": {
                        **{k: v for k, v in e.items() if k not in ("id", "ts")}, "title": "Still needs your OK",
                        "replaces": e["id"], "reminds": str(prompt_id)}}
            _hear_the_end(str(session_id or ""), str(prompt_id), o)
    except Exception as ex:
        _LOG.warning("hermsight-push: could not record a prompt (%s)", type(ex).__name__)
    return None


def _hear_the_end(session_id: str, prompt_id: str, o: tuple[float, str, str]) -> None:
    """Asks Hermes's approval gate to say when this wait ends. Its settled hook comes only when the prompt next leaves
    a list it keeps for its own windows, which for one that timed out can be the end of the turn, many minutes on.
    A Hermes without this still has that hook."""
    try:
        gate = answers._gate()
        key = answers.waiting_in(gate, prompt_id)
        if key is not None:
            gate.observe_gateway_settle(key, prompt_id, lambda reason: _ended(session_id, prompt_id, reason, o))
    except Exception as ex:
        _LOG.info("hermsight-push: a timeout will be noticed late (%s)", type(ex).__name__)


def _ended(session_id: str, prompt_id: str, reason, asked: tuple[float, str, str]) -> None:
    """The wait is over, told by the gate itself, on the thread that was waiting."""
    _HERE.ended = (session_id, prompt_id, asked[2])
    try:
        with _LOCK:
            o = _OPEN.pop(prompt_id, None)
        if str(reason) == "timeout" and o:
            _ran_out(session_id, prompt_id, o)
    except Exception as ex:
        _LOG.warning("hermsight-push: could not record an approval that ran out (%s)", type(ex).__name__)


def _decided(choice="", coalesced=False, **_):
    """What was decided, by whichever screen it was: said right after the wait ended, on the same thread. One decided
    without the person (another model, a rule) had no wait, so it isn't taken for theirs."""
    try:
        ended, _HERE.ended = getattr(_HERE, "ended", None), None
        if ended is None or coalesced:
            return None
        session_id, prompt_id, command = ended
        if choice in decisions.CHOICES - {"timeout"}:
            _touch(session_id)
        decisions.note(delivery.root(), prompt_id, session_id, str(choice), command)
    except Exception as ex:
        _LOG.warning("hermsight-push: could not keep what was decided (%s)", type(ex).__name__)
    return None


def _told(params=None, **_) -> dict:
    """For the app: what was allowed and denied in one chat."""
    want = str((params if isinstance(params, dict) else {}).get("session_id") or "")
    return {"decisions": decisions.of(delivery.root(), want) if want else []}


def _deleted(session_id="", **_):
    try:
        decisions.forget(delivery.root(), str(session_id or ""))
        made.forget(delivery.root(), str(session_id or ""))
    except Exception as ex:
        _LOG.warning("hermsight-push: could not forget a deleted chat (%s)", type(ex).__name__)
    return None


def _ran_out(session_id: str, prompt_id: str, o: tuple[float, str, str]) -> None:
    """The card and the alert both stop offering Allow, and say why."""
    asked, alert, body = o
    live.expired(session_id, prompt_id)
    delivery.record({"kind": "expired", "title": "Approval ran out",
                     "body": f"Hermes stopped waiting after {max(1, round((time.time() - asked) / 60))} min, so it "
                             f"didn't run this: {body}"[:500],
                     "session_id": session_id, "replaces": alert}, log=False)
    delivery.action_note({"from": "hermes", "step": "ran out", "prompt": prompt_id, "session": session_id})


def _wait(prompt: dict | None = None) -> float:
    """How long Hermes waits for an approval: what it said with the request, else approvals.timeout in its config,
    else five minutes."""
    try:
        said = float((prompt or {}).get("timeout_s") or 0)
        if said > 0:
            return said
    except (TypeError, ValueError):
        pass
    try:
        text = (delivery.home() / "config.yaml").read_text("utf-8")
        m = re.search(r"(?m)^approvals:[ \t]*\n(?:[ \t]+.*\n)*?[ \t]+timeout:[ \t]*(\d+)", text + "\n")
        return float(m.group(1)) if m else 300.0
    except (OSError, ValueError):
        return 300.0


def _settled(session_id="", kind="", prompt_id="", execution_generation=0, reason="", **kw):
    """An approval stopped waiting. Answered, the phone already knows. Run out, its alert still offers Allow on
    the Lock Screen, so it is replaced with one that says it ran out."""
    try:
        live.settled(session_id, prompt_id)
        delivery.action_note({"from": "hermes", "step": "settled", "kind": str(kind or ""), "prompt": str(prompt_id or ""),
                              "session": str(session_id or ""), "reason": str(reason or ""),
                              **{k: str(v)[:60] for k, v in kw.items() if k in ("choice", "source", "surface", "state")}})
        with _LOCK:
            o = _OPEN.pop(str(prompt_id or ""), None)
        if kind != "approval" or not o:
            return None
        if time.time() - o[0] >= _wait() - 5:
            _ran_out(str(session_id or ""), str(prompt_id or ""), o)
    except Exception as ex:
        _LOG.warning("hermsight-push: could not record an approval that ran out (%s)", type(ex).__name__)
    return None


def _cli_setup(parser):
    from . import pair
    pair.arguments(parser)


def _cli_run(args):
    from . import pair
    raise SystemExit(pair.main(args))


def _skill(ctx):
    """How to write a board. Skipped when an earlier install left its own copy, so it isn't listed twice."""
    try:
        p = Path(__file__).parent / "skills" / "hermsight-boards" / "SKILL.md"
        if p.exists() and not (delivery.home() / "skills" / "productivity" / "hermsight-boards" / "SKILL.md").exists():
            lines = p.read_text("utf-8").splitlines()
            d = next((x.split(":", 1)[1].strip().strip('"') for x in lines if x.startswith("description:")), "")
            ctx.register_skill("hermsight-boards", p, d)
    except Exception as ex:  # an older Hermes without plugin skills still gets alerts
        _LOG.info("hermsight-push: board skill not added (%s)", type(ex).__name__)


def _quietly(work):
    """A hook that can never slow or stop a step."""
    def run(*a, **kw):
        try:
            work(*a, **kw)
        except Exception as ex:
            _LOG.debug("hermsight-push: card hook failed (%s)", type(ex).__name__)
        return None
    return run


def _cards(ctx):
    """Each step Hermes takes, for the Lock Screen card. An older Hermes without a hook just updates less."""
    for name, work in (("on_tool_start", live.step), ("post_tool_call", _stepped),
                       ("pre_api_request", live.asking), ("post_api_request", live.answered),
                       ("api_request_error", live.failed)):
        try:
            ctx.register_hook(name, _quietly(work))
        except Exception as ex:
            if name == "on_tool_start":
                try:
                    ctx.register_hook("pre_tool_call", _quietly(live.step))
                    continue
                except Exception:
                    pass
            _LOG.info("hermsight-push: cards won't hear %s (%s)", name, type(ex).__name__)


def register(ctx):
    _skill(ctx)
    ctx.register_hook("pre_llm_call", _start)
    ctx.register_hook("post_llm_call", _answer)
    ctx.register_hook("on_session_end", _done)
    ctx.register_hook("on_session_prompt", _prompt)
    try:
        ctx.register_hook("on_session_prompt_settled", _settled)
    except Exception as ex:  # an older Hermes doesn't say when a prompt closes; approvals still alert
        _LOG.info("hermsight-push: approvals that run out won't be marked (%s)", type(ex).__name__)
    for name, work in (("post_approval_response", _decided), ("on_session_delete", _deleted)):
        try:
            ctx.register_hook(name, work)
        except Exception as ex:  # an older Hermes: the app still keeps what was answered on this phone
            _LOG.info("hermsight-push: won't hear %s (%s)", name, type(ex).__name__)
    _cards(ctx)
    try:
        ctx.register_rpc("decisions", _told)
    except Exception as ex:
        _LOG.info("hermsight-push: decisions call not added (%s)", type(ex).__name__)
    try:
        ctx.register_rpc("made", lambda params=None, **_: {"files": made.listed(delivery.root(), delivery.home())})
    except Exception as ex:
        _LOG.info("hermsight-push: list of files not added (%s)", type(ex).__name__)
    try:
        ctx.register_rpc("activity", lambda params=None, **_: live.activity(params if isinstance(params, dict) else {}))
    except Exception as ex:  # an older Hermes without plugin calls: the app keeps its own reckoning
        _LOG.info("hermsight-push: activity call not added (%s)", type(ex).__name__)
    try:
        phone.register(ctx)
    except Exception as ex:  # an older Hermes without plugin tools still gets alerts
        _LOG.info("hermsight-push: phone tools not added (%s)", type(ex).__name__)
    try:
        browser.register(ctx)
    except Exception as ex:  # an older Hermes without plugin calls still gets alerts and the phone tools
        _LOG.info("hermsight-push: browser view not added (%s)", type(ex).__name__)
    ctx.register_cli_command("hermsight", "Connect the Hermsight iPhone app", _cli_setup, _cli_run)
    if delivery.in_gateway():
        stop = delivery.start_worker([watch.Watcher, functools.partial(jobs.Watcher, clean=delivery.plain)])
        ctx.on_unload(stop.set)
    _LOG.info("hermsight-push %s loaded", delivery.VERSION)
