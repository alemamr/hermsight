"""A pretend day of Hermes, read from a file. Only the reading and deciding is here: nothing in this file starts a
Hermes, opens a connection or writes anywhere. `lab.py` plays what this decides. The format is in docs/LAB.md.

A scenario says what the stand-in model does when something is said to it, and what happens by itself as time passes:

    {"name": "...", "speed": 1,
     "jobs":   [{"name": "Morning brief", "schedule": "0 7 * * *", "prompt": "...", "says": "..."}],
     "boards": {"seconds": 45, "each": [{"match": "price", "outcome": "fail", "says": "..."}]},
     "seed":   {"boards": {"job-search": {...}}, "inbox": [{"ago": 430, "kind": "note", "title": "...", "body": "..."}]},
     "events": [{"at": 30, "run": "Morning brief"}, {"at": "2m", "chat": "Plan my week", "steps": [...]},
                {"at": "4m", "offline": 90}],
     "replies": [{"match": "status|how is it going", "steps": [{"say": "All three are still running."}]}],
     "otherwise": [{"say": "Done."}]}
"""
import json
import re

# One step of work is never longer than this, so no single answer from the stand-in model outlasts Hermes's patience.
CHUNK = 20
# Hermes refuses a model with a smaller window than this (since the update of 2026-12-19).
LEAST_CONTEXT = 64000
KINDS = ("say", "wait", "run", "loop", "ask", "helpers", "note", "code", "board", "long", "preview", "fail", "tool",
         "browse", "make")
# Pages the lab serves itself, for Hermes's browser to open. A lab reaches nothing beyond this computer.
PAGES = ("sign-in", "fares")
MANY = [
    {"question": "What would help most right now? (I'll go deep on this)", "multi_select": True,
     "choices": ["Job search momentum, with follow-ups and new openings", "Game progress: push the next release forward",
                 "Clear my decision pile: store art and company questions", "Life admin and the weekend: passport, holidays, reset"]},
    {"question": "Eight applications have been silent for 15 to 17 days. Want follow-up emails sent?",
     "choices": ["Yes, draft them and I'll review before sending (Recommended)", "Yes, draft and send automatically",
                 "Wait until after the holidays (Jan 2)", "No follow-ups"]},
    {"question": "The 11 store-art sets waiting on your yes or no: how do you want to handle them?",
     "choices": ["You review all 11 and recommend yes or no with reasoning, I just approve (Recommended)",
                 "Show me the list, I'll decide each one", "Park them until January"]},
    {"question": "For the company's tax number: what name is printed EXACTLY on your card?"},
    {"question": "Company tax choice: the default, or something else?",
     "choices": ["Default: explain why it fits me, then confirm (Recommended)", "C-corp", "Show me the tradeoffs first"]},
]
ONE = [{"question": "Which city?", "choices": ["Austin", "Denver"]}]


class Wrong(ValueError):
    """The scenario file says something that can't be played. The message names the place."""


def seconds(v, where="a time"):
    """30, "30", "45s", "2m", "1m30s" or "1h" as seconds."""
    if isinstance(v, bool):
        raise Wrong(f"{where}: {v!r} is not a length of time")
    if isinstance(v, (int, float)):
        return float(v)
    m = re.fullmatch(r"\s*(?:(\d+)h)?\s*(?:(\d+)m)?\s*(?:(\d+(?:\.\d+)?)s?)?\s*", str(v))
    if not m or not any(m.groups()):
        raise Wrong(f"{where}: {v!r} is not a length of time. Write seconds, or something like \"2m\" or \"1m30s\".")
    h, mi, s = m.groups()
    return int(h or 0) * 3600 + int(mi or 0) * 60 + float(s or 0)


def _word(text):
    """One step in the short spelling used by hand: "RUN ls", "HELP 20", "SAY done"."""
    word, _, rest = text.strip().partition(" ")
    rest = rest.strip()
    w = word.upper()
    if w == "RUN":
        return {"run": rest}
    if w == "ASK":
        return {"ask": ONE}
    if w == "ASKMANY":
        return {"ask": MANY}
    if w == "HELP":
        n = seconds(rest or 10, "HELP")
        return {"helpers": [{"goal": "Review the store-art sets", "seconds": n, "says": "The art review is finished."},
                            {"goal": "Hunt fresh job leads", "seconds": n, "says": "Found three leads."}]}
    if w == "WAIT":
        return {"wait": seconds(rest or 1, "WAIT")}
    if w == "PREVIEW":
        return {"preview": True}
    if w == "LONG":
        return {"long": int(rest) if rest.isdigit() else True}
    if w == "BOARD":
        return {"board": rest}
    if w == "TOOL":
        return {"tool": {"name": rest.split()[0] if rest else "", "arguments": {}}}
    if w == "PLAN":
        # "PLAN +Open the dashboard | >Find Monetization | Add a pass": Hermes writes its todo list. + is done,
        # > under way, - dropped, nothing yet to do.
        marks = {"+": "completed", ">": "in_progress", "-": "cancelled"}
        todos = []
        for i, item in enumerate(x.strip() for x in rest.split("|") if x.strip()):
            status = marks.get(item[0], "pending")
            todos.append({"id": str(i + 1), "content": item[1:].strip() if item[0] in marks else item,
                          "status": status})
        return {"tool": {"name": "todo_list", "arguments": {"todos": todos}}}
    if w == "CODE":
        return {"code": rest or "the site"}
    if w == "MAKE":
        return {"make": rest or "page"}
    if w == "BROWSE":
        return {"browse": rest or "."}
    if w == "SAY":
        return {"say": rest or "Done."}
    return {"say": text.strip() or "Done."}


def steps(v, where="steps"):
    """Steps in any spelling, as a flat list of one-kind objects, with long waits cut into short ones."""
    if v is None:
        return []
    if isinstance(v, str):
        v = [s for s in v.split("DO ", 1)[-1].split(";;") if s.strip()]
    if isinstance(v, dict):
        v = [v]
    if not isinstance(v, list):
        raise Wrong(f"{where}: expected a list of steps")
    out = []
    for i, s in enumerate(v):
        here = f"{where}[{i}]"
        if isinstance(s, str):
            s = _word(s)
        if not isinstance(s, dict):
            raise Wrong(f"{here}: a step is a word like \"WAIT 20\" or an object like {{\"say\": \"…\"}}")
        kinds = [k for k in KINDS if k in s]
        if len(kinds) != 1:
            raise Wrong(f"{here}: a step needs exactly one of {', '.join(KINDS)}; this one has {sorted(s) or 'nothing'}")
        kind = kinds[0]
        if kind == "wait":
            left = seconds(s["wait"], here)
            while left > 0:
                out.append({"wait": min(CHUNK, left)})
                left -= CHUNK
        elif kind == "helpers":
            many = s["helpers"] if isinstance(s["helpers"], list) else None
            if not many or not all(isinstance(h, dict) and str(h.get("goal") or "").strip() for h in many):
                raise Wrong(f"{here}: helpers is a list of objects, each with a \"goal\"")
            out.append({"helpers": [{**h, "goal": str(h["goal"]).strip(),
                                     "steps": steps(h.get("steps") or [
                                         {"wait": seconds(h.get("seconds", 10), here)},
                                         {"say": str(h.get("says") or "Finished.")}], f"{here}.steps")}
                                    for h in many]})
        elif kind == "ask":
            q = MANY if s["ask"] == "many" else ONE if s["ask"] in (True, "one") else s["ask"]
            if not (isinstance(q, list) and q and all(isinstance(x, dict) and x.get("question") for x in q)):
                raise Wrong(f"{here}: ask is \"one\", \"many\" or a list of {{\"question\": …, \"choices\": […]}}")
            out.append({"ask": q[:5]})
        elif kind == "note":
            n = s["note"] if isinstance(s["note"], dict) else {"body": str(s["note"])}
            if not str(n.get("body") or n.get("text") or "").strip():
                raise Wrong(f"{here}: a note needs a \"body\"")
            out.append({"note": {"title": str(n.get("title") or "Hermes"), "body": str(n.get("body") or n.get("text")),
                                 "needs_reply": bool(n.get("needs_reply"))}})
        elif kind == "loop":
            # The same thing again and again: a run that has stopped getting anywhere and goes on spending.
            lp = s["loop"] if isinstance(s["loop"], dict) else {}
            times = lp.get("times", 20)
            again = {"run": str(lp["run"])} if str(lp.get("run") or "").strip() else \
                {"browse": "."} if lp.get("browse") == "." else None
            if again is None or isinstance(times, bool) or not isinstance(times, int) or not 2 <= times <= 200:
                raise Wrong(f"{here}: loop is {{\"run\": \"a command\", \"times\": 2 to 200, \"every\": seconds}}, "
                            "or the same with \"browse\": \".\" in place of the command")
            gap = min(CHUNK, seconds(lp.get("every", 3), here))
            for _ in range(times):
                if gap > 0:
                    out.append({"wait": gap})
                out.append(dict(again))
        elif kind == "tool":
            t = s["tool"] if isinstance(s["tool"], dict) else {}
            if not str(t.get("name") or "").strip() or not isinstance(t.get("arguments", {}), dict):
                raise Wrong(f"{here}: tool is {{\"name\": \"a tool Hermes has\", \"arguments\": {{…}}}}")
            out.append({"tool": {"name": str(t["name"]).strip(), "arguments": t.get("arguments") or {}}})
        elif kind == "browse":
            # Hermes's own browser opens one of the lab's pages, or with "." looks at the page as it is now.
            page = str(s["browse"] or ".").strip()
            if page != "." and page not in PAGES:
                raise Wrong(f"{here}: browse is one of the lab's pages ({', '.join(PAGES)}), or \".\" to look at "
                            "the page as it is")
            out.append({"browse": page})
        elif kind == "make":
            if s["make"] not in ("page", "script", "level", "show"):
                raise Wrong(f"{here}: make is page, script or level (the parts of a small game), or show")
            out.append({"make": s["make"]})
        elif kind == "long":
            parts = 12 if s["long"] is True else s["long"]
            if isinstance(parts, bool) or not isinstance(parts, int) or not 1 <= parts <= 400:
                raise Wrong(f"{here}: long is true, or a number of parts from 1 to 400")
            out.append({"long": parts})
        else:
            out.append({kind: s[kind]})
    return out


def said_last(messages):
    """What was last said to the model by a person, a parent, or the scheduler, and how many tool results came since."""
    at = [i for i, m in enumerate(messages) if m.get("role") == "user"]
    if not at:
        return None, 0
    text = messages[at[-1]].get("content") or ""
    text = text if isinstance(text, str) else " ".join(p.get("text", "") for p in text if isinstance(p, dict))
    return text, sum(1 for m in messages[at[-1]:] if m.get("role") == "tool")


class Scenario:
    def __init__(self, d=None, name="scenario"):
        d = d if d is not None else {}
        if not isinstance(d, dict):
            raise Wrong(f"{name}: the file must hold one object")
        unknown = sorted(set(d) - {"name", "speed", "context", "jobs", "boards", "seed", "events", "replies", "otherwise", "browser"})
        if unknown:
            raise Wrong(f"{name}: unknown key(s) {', '.join(unknown)}")
        self.name = str(d.get("name") or name)
        speed = d.get("speed", 1)
        if isinstance(speed, bool) or not isinstance(speed, (int, float)) or speed <= 0:
            raise Wrong(f"{name}: speed is a number more than 0")
        self.speed = float(speed)
        self.context = int(d["context"]) if d.get("context") else None
        if self.context is not None and self.context < LEAST_CONTEXT:
            raise Wrong(f"{name}: context is {self.context}, and Hermes will not run a model with fewer than "
                        f"{LEAST_CONTEXT} tokens. For a chat that gets summarized, make its answers long instead: "
                        "{\"long\": 60}.")
        self.jobs = [self._job(j, i) for i, j in enumerate(d.get("jobs") or [])]
        names = [j["name"] for j in self.jobs]
        if len(set(names)) != len(names):
            raise Wrong(f"{name}: two jobs share a name")
        self.boards = self._boards(d.get("boards") or {})
        # How Hermes's own browser runs in this lab: in a window, as on a desk, or without one.
        b = d.get("browser") or {}
        if not isinstance(b, dict) or set(b) - {"headed"} or not isinstance(b.get("headed", False), bool):
            raise Wrong(f"{name}: browser is {{\"headed\": true or false}}")
        self.headed = bool(b.get("headed", False))
        # Whether Hermes's browser is used at all. The lab opens one more door for it, and only then.
        self.browses = "browser" in d or '"browse"' in json.dumps(d) or "BROWSE" in json.dumps(d)
        self.seed = self._seed(d.get("seed") or {})
        self.events = sorted((self._event(e, i, names) for i, e in enumerate(d.get("events") or [])), key=lambda e: e["at"])
        self.replies = []
        for i, r in enumerate(d.get("replies") or []):
            try:
                self.replies.append((re.compile(str(r["match"]), re.I), steps(r.get("steps"), f"replies[{i}].steps")))
            except (KeyError, TypeError, re.error) as ex:
                raise Wrong(f"replies[{i}]: needs a \"match\" that is a valid pattern, and \"steps\" ({ex})") from None
        self.otherwise = steps(d.get("otherwise"), "otherwise")
        # Things that will be said word for word, each with what to do about it: chats the timeline starts, and the
        # goals handed to helpers. Filled in as the day is played.
        self.said: list[tuple[str, list]] = []
        self.titles: dict[str, str] = {}
        # How many tokens the model says it read on each turn of a chat or a run: what makes one expensive.
        self.tokens: dict[str, int] = {}
        # What each job's next run does. Set by the timeline just before it asks for the run.
        self.outcome: dict[str, dict] = {}

    @staticmethod
    def _job(j, i):
        if not isinstance(j, dict) or not str(j.get("name") or "").strip():
            raise Wrong(f"jobs[{i}]: a job needs a \"name\"")
        script = bool(j.get("script"))
        if not script and not str(j.get("prompt") or "").strip():
            raise Wrong(f"jobs[{i}] ({j['name']}): needs a \"prompt\", or \"script\": true for a job that is only a script")
        if j.get("catch_up") not in (None, "on", "off"):
            raise Wrong(f"jobs[{i}] ({j['name']}): catch_up is \"on\" or \"off\"")
        return {"name": str(j["name"]).strip(), "schedule": str(j.get("schedule") or "0 7 * * *"),
                "prompt": str(j.get("prompt") or "").strip(), "script": script,
                "says": str(j.get("says") or "Everything ran. Nothing needs you."),
                "catch_up": j.get("catch_up"),
                "paused": (str(j["paused"]) if isinstance(j.get("paused"), str) else "Paused") if j.get("paused") else None}

    @staticmethod
    def _boards(b):
        if not isinstance(b, dict):
            raise Wrong("boards: expected an object")
        each = []
        for i, e in enumerate(b.get("each") or []):
            if not isinstance(e, dict) or not e.get("match"):
                raise Wrong(f"boards.each[{i}]: needs a \"match\"")
            if e.get("outcome", "ok") not in ("ok", "fail", "stall", "ask"):
                raise Wrong(f"boards.each[{i}]: outcome is ok, fail, stall or ask")
            each.append({**e, "match": re.compile(str(e["match"]), re.I)})
        if b.get("outcome", "ok") not in ("ok", "fail", "stall", "ask"):
            raise Wrong("boards: outcome is ok, fail, stall or ask")
        return {"seconds": seconds(b.get("seconds", 20), "boards.seconds"), "outcome": b.get("outcome", "ok"),
                "says": b.get("says"), "board": b.get("board"), "each": each}

    @staticmethod
    def _seed(s):
        if not isinstance(s, dict):
            raise Wrong("seed: expected an object")
        inbox = []
        for i, e in enumerate(s.get("inbox") or []):
            if not isinstance(e, dict) or e.get("kind") not in ("cron", "failed", "note", "done"):
                raise Wrong(f"seed.inbox[{i}]: kind is cron, failed, note or done")
            if not str(e.get("title") or "").strip():
                raise Wrong(f"seed.inbox[{i}]: needs a \"title\"")
            # How long ago it happened: a bare number is minutes, since nothing in a day is timed in seconds.
            ago = e.get("ago", 0)
            ago = float(ago) * 60 if isinstance(ago, (int, float)) and not isinstance(ago, bool) else seconds(
                ago, f"seed.inbox[{i}].ago")
            inbox.append({**e, "ago": ago})
        boards = s.get("boards") or {}
        for k, v in boards.items():
            if not re.fullmatch(r"[a-z0-9-]{1,48}", k) or not isinstance(v, dict) or not isinstance(v.get("widgets"), list):
                raise Wrong(f"seed.boards.{k}: the key is a board id (a-z, 0-9, -) and the value a board with \"widgets\"")
        return {"inbox": inbox, "boards": boards}

    @staticmethod
    def _tokens(e, i):
        t = e.get("tokens")
        if t is None:
            return {}
        if isinstance(t, bool) or not isinstance(t, int) or not 1 <= t <= 2_000_000:
            raise Wrong(f"events[{i}]: tokens is how many the model reports reading on each turn, 1 to 2000000")
        return {"tokens": t}

    def _event(self, e, i, jobs):
        if not isinstance(e, dict) or "at" not in e:
            raise Wrong(f"events[{i}]: needs \"at\"")
        at = seconds(e["at"], f"events[{i}].at")
        if "offline" in e:
            how = e.get("how", "asleep")
            if how not in ("asleep", "closed"):
                raise Wrong(f"events[{i}]: how is \"asleep\" (nothing answers) or \"closed\" (Hermes is not running)")
            return {"at": at, "offline": seconds(e["offline"], f"events[{i}].offline"), "how": how}
        if "chat" in e:
            if not str(e["chat"]).strip():
                raise Wrong(f"events[{i}]: \"chat\" is what the person says to start it")
            turns = e.get("turns", 0)
            if not isinstance(turns, int) or not 0 <= turns <= 200:
                raise Wrong(f"events[{i}]: turns is a number from 0 to 200")
            return {"at": at, "chat": str(e["chat"]).strip(), "title": e.get("title"), "turns": turns,
                    "steps": steps(e.get("steps") or [{"say": "Done."}], f"events[{i}].steps"), **self._tokens(e, i)}
        if "run" in e:
            if e["run"] not in jobs:
                raise Wrong(f"events[{i}]: there is no job named {e['run']!r}. Jobs: {', '.join(jobs) or 'none'}")
            if sum(k in e for k in ("says", "fails", "steps")) > 1:
                raise Wrong(f"events[{i}]: a run has one of \"says\", \"fails\" or \"steps\"")
            job = next(j for j in self.jobs if j["name"] == e["run"])
            if job["script"] and ("steps" in e or "tokens" in e):
                raise Wrong(f"events[{i}]: {e['run']} is only a script, so it has no steps and reads no tokens")
            return {"at": at, "run": e["run"], **({"fails": str(e["fails"])} if "fails" in e else {}),
                    **({"says": str(e["says"])} if "says" in e else {}),
                    **({"steps": steps(e["steps"], f"events[{i}].steps")} if "steps" in e else {}),
                    **self._tokens(e, i)}
        raise Wrong(f"events[{i}]: needs \"chat\" (a conversation starts), \"run\" (a job runs) or "
                    "\"offline\" (the computer can't be reached for a while)")

    # ---- deciding ---------------------------------------------------------------------------------------------------

    def board_plan(self, text):
        """What to do about a request to build or update a board, if that is what `text` is."""
        m = re.search(r"/boards/([a-z0-9-]+)\.json", text)
        if not m:
            return None
        name = m.group(1)
        title = re.search(r"[“\"]([^”\"\n]{1,80})[”\"]", text)
        title = title.group(1) if title else name.replace("-", " ").capitalize()
        how = next((e for e in self.boards["each"] if e["match"].search(title) or e["match"].search(name)), self.boards)
        work = [{"wait": w["wait"]} for w in steps([{"wait": seconds(how.get("seconds", self.boards["seconds"]))}])]
        outcome = how.get("outcome", "ok")
        if outcome == "fail":
            return work + [{"say": how.get("says") or "I could not reach the site, so I did not save a board."}]
        if outcome == "stall":
            return steps([{"wait": 3600}]) + [{"say": "Still nothing."}]
        if outcome == "ask":
            return work[:1] + [{"ask": ONE if not how.get("ask") else how["ask"]}] + [
                {"board": {"id": name, "title": title, "board": how.get("board")}},
                {"say": how.get("says") or "The board is saved."}]
        return work + [{"board": {"id": name, "title": title, "board": how.get("board")}},
                       {"say": how.get("says") or "The board is saved: three numbers and a list of what is next."}]

    def script_for(self, text):
        """The steps for what was just said, or None when nothing here covers it."""
        if "DO " in text:
            return steps(text, "DO")
        hits = [(t, s) for t, s in self.said if t and t in text]
        if hits:
            return max(hits, key=lambda h: len(h[0]))[1]
        for j in self.jobs:
            if j["prompt"] and j["prompt"] in text:
                o = self.outcome.get(j["name"]) or {}
                if "steps" in o:
                    return o["steps"]
                return [{"fail": o["fails"]}] if "fails" in o else [{"say": o.get("says") or j["says"]}]
        board = self.board_plan(text)
        if board:
            return board
        for pattern, s in self.replies:
            if pattern.search(text):
                return s
        return self.otherwise or None

    def next(self, messages):
        """The one step to take now. Always something: with no script, it says back what it heard."""
        text, done = said_last(messages)
        if text is None:
            return {"say": "Hello."}
        script = self.script_for(text)
        if script is None:
            return {"say": "You said: " + text[-200:]}
        return script[done] if done < len(script) else {"say": "All steps done."}

    def tokens_for(self, text):
        """What the model reports having read this turn, for whatever was said. A small number unless told."""
        hits = [(t, n) for t, n in self.tokens.items() if t and t in text]
        return max(hits, key=lambda h: len(h[0]))[1] if hits else 900

    def title_for(self, text):
        """A chat's name, for the request Hermes makes to have one written."""
        for said, title in self.titles.items():
            if said in text:
                return title
        words = re.sub(r"[^\w\s'’-]", " ", text).split()
        return " ".join(words[:6]).capitalize() or "Chat"


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
    except OSError as ex:
        raise Wrong(f"{path}: can't be read ({ex.strerror or ex})") from None
    except ValueError as ex:
        raise Wrong(f"{path}: is not valid JSON ({ex})") from None
    return Scenario(d, str(path))
