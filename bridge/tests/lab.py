"""Keeps a throwaway Hermes running with a scripted stand-in model, for the app and for probing the gateway.

    tools/lab.sh up --home <empty folder> --port 9300 --scenario day.json     the way to run it: see docs/LAB.md
    python bridge/tests/lab.py            runs until stopped; sign in at http://lab.localhost:9240 as tester / lab-pass-1
    python bridge/tests/lab.py probe      also prints what a second client sees when it joins a chat mid-run

With a scenario (LAB_SCENARIO) the day in that file is played: jobs run, chats start, boards take a while.

The model does what the last message tells it, one step per turn of the tool loop:

    DO ASKMANY ;; RUN rm -rf nothing ;; HELP 20 ;; WAIT 5 ;; PREVIEW ;; LONG ;; SAY finished

    RUN <command>   asks to run it (a risky one waits for approval)
    ASK             one question          ASKMANY     five questions at once (the most Hermes allows)
    HELP <seconds>  two helpers that each work for that long
    WAIT <seconds>  thinks for that long  SAY <text>  says it
    BOARD <id>      saves a small board under that id
    PREVIEW         an answer with a preview line        LONG   a long answer
    MAKE <part>     writes one part of a small game with Hermes's own file tool: page, script or level. MAKE show
                    hands it over. The game also tries to reach the internet; if it ever does, steps.log says LEAK.

A request from the app for a board is answered without a script: 20 seconds of work, then the file. A scenario
can make boards slower, make some fail, or make one never finish.

Everything lives in a throwaway HERMES_HOME. Never point it at a Hermes you use.
"""
import json
import os
import pathlib
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone

# The app reads and writes "~/.hermes/hermsight/…" on the computer it is connected to. So the lab's Hermes gets a home
# folder of its own, with its Hermes folder at ~/.hermes inside it. Without this, an app signed in to the lab would
# reach the real ~/.hermes of whoever runs the lab: their alerts, their devices, their settings.
ROOT = pathlib.Path(os.environ.get("LAB_ROOT") or tempfile.mkdtemp(prefix="hermsight-lab-")).resolve()
os.environ["LIVE_HOME"] = str(ROOT / ".hermes")
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import live  # noqa: E402

import labctl  # noqa: E402
import scenario  # noqa: E402

live.ENV["HOME"] = str(ROOT)
live.ENV.setdefault("TMPDIR", str(ROOT / "tmp"))
assert live.HOME == ROOT / ".hermes" and pathlib.Path.home() != ROOT, "the lab must not share a home folder with its user"
assert not any(live.HOME == real or real in live.HOME.parents or live.HOME in real.parents for real in labctl.real_hermes()), \
    "the lab must not run in, or around, a real Hermes folder"
# Confined by macOS when tools/lab.sh started it: every Hermes program the lab runs, and every command those run,
# can write only inside the lab's folder and can't reach past this computer.
if os.environ.get("LAB_SANDBOX"):
    live.HERMES = ["sandbox-exec", "-f", os.environ["LAB_SANDBOX"], *live.HERMES]
DAY = scenario.load(os.environ["LAB_SCENARIO"]) if os.environ.get("LAB_SCENARIO") else scenario.Scenario()
if DAY.context:
    os.environ.setdefault("LAB_CONTEXT", str(DAY.context))

def long_answer(parts=12):
    """An answer in that many parts. Twelve is a long read; sixty, a few times over, fills a model's window and makes
    Hermes summarize what came before."""
    return "\n\n".join(
        f"## Part {n}\n\n" + " ".join(f"Sentence {i} of part {n} says a little more about the plan." for i in range(1, 9))
        for n in range(1, int(parts) + 1))


def board_command(spec):
    """Writes a board the way the app asks for it: to a temporary name, then renamed into place."""
    spec = spec if isinstance(spec, dict) else {"id": str(spec)}
    name = spec["id"]
    board = spec.get("board") or {
        "version": 1, "title": spec.get("title") or name.replace("-", " ").capitalize(), "icon": "briefcase.fill",
        "accent": "blue", "summary": "Three applications moved this week.",
        "widgets": [
            {"id": "numbers", "type": "stats", "title": "This week", "items": [
                {"label": "Applied", "value": "12", "delta": "+3", "trend": "up", "tone": "good"},
                {"label": "Interviews", "value": "2"}, {"label": "Offers", "value": "0"}]},
            {"id": "next", "type": "list", "title": "Next", "items": [
                {"id": "a", "title": "Reply to the recruiter at Northwind", "detail": "Asked for times on Tuesday"},
                {"id": "b", "title": "Send the portfolio link", "detail": "Promised by Friday"}]}]}
    board = {**board, "updated_at": time.strftime("%Y-%m-%dT%H:%M:%S+00:00", time.gmtime())}
    folder = "~/.hermes/hermsight/boards"
    return (f"mkdir -p {folder} && printf '%s' {shlex.quote(json.dumps(board, ensure_ascii=False))} "
            f"> {folder}/{name}.json.tmp && mv {folder}/{name}.json.tmp {folder}/{name}.json")


def plan(messages):
    """The step this turn of the tool loop should take, from the last thing a person, a parent or the scheduler said."""
    return DAY.next(messages)


def act(step, tools):
    """A step as the stand-in model gives it: a tool to call, or words to say. Also what to do when it can't."""
    kind, v = next(iter(step.items()))
    # When each step was handed to Hermes, so a test can time how soon the phone shows it.
    try:
        name = v.get("name", kind) if isinstance(v, dict) else kind
        with open(pathlib.Path(os.environ.get("LAB_ROOT", ".")) / "steps.log", "a", encoding="utf-8") as f:
            f.write(f"{time.time():.3f} {name}\n")
    except OSError:
        pass
    if kind == "run" and "terminal" in tools:
        return ("terminal", {"command": str(v)}), ""
    if kind == "board" and "terminal" in tools:
        return ("terminal", {"command": board_command(v)}), ""
    if kind == "ask" and "clarify" in tools:
        return ("clarify", {"questions": v}), ""
    if kind == "helpers" and "delegate_task" in tools:
        for h in v:
            DAY.said.append((h["goal"], h["steps"]))
        return ("delegate_task", {"tasks": [{"goal": h["goal"], "context": str(h.get("context") or "A helper.")}
                                           for h in v]}), ""
    if kind in ("note", "code") and ("phone_notify" in tools or "tool_call" in tools):
        note = v if kind == "note" else {
            "title": f"{v} sent you a code", "needs_reply": True,
            "body": f"{v} texted a 6-digit code to your phone. Reply with it and I can finish signing in."}
        # Since the Hermes update of 2026-12-19 a plugin's tools are not handed to the model outright. It reaches
        # them through tool_call, as a real model now does.
        if "phone_notify" in tools:
            return ("phone_notify", note), ""
        return ("tool_call", {"calls": [{"name": "phone_notify", "arguments": note}]}), ""
    if kind == "tool" and (v["name"] in tools or "tool_call" in tools):
        # Any tool Hermes has, by name. One it does not hand over outright is reached the way a model reaches it.
        if v["name"] in tools:
            return (v["name"], v["arguments"]), ""
        return ("tool_call", {"calls": [{"name": v["name"], "arguments": v["arguments"]}]}), ""
    if kind == "browse" and ("browser_exec" in tools or "tool_call" in tools):
        code = 'print(js("document.title"))' if v == "." else (
            f'new_tab("http://127.0.0.1:{live.MODEL}/page/{v}")\nwait_for_load()\nprint(js("document.title"))')
        if "browser_exec" in tools:
            return ("browser_exec", {"code": code}), ""
        return ("tool_call", {"calls": [{"name": "browser_exec", "arguments": {"code": code}}]}), ""
    if kind == "make":
        there = live.HOME / "games/rock-garden"
        if v == "show":
            return None, f'Your game is ready.\n\n::preview{{file="{there / "index.html"}"}}'
        name, words = GAME[v]
        if "write_file" in tools:
            return ("write_file", {"path": str(there / name), "content": words.replace("PORT", str(live.MODEL))}), ""
        return ("tool_call", {"calls": [{"name": "write_file", "arguments": {
            "path": str(there / name), "content": words.replace("PORT", str(live.MODEL))}}]}), ""
    if kind == "wait":
        time.sleep(float(v))
        return (("terminal", {"command": "true"}) if "terminal" in tools else None), "Waited."
    if kind == "preview":
        return None, ('Here is the dashboard.\n\n::preview{file="' + str(live.HOME / "dashboard.html")
                      + '"}\n\nThat is the latest.')
    if kind == "long":
        return None, long_answer(12 if v is True else v)
    if kind == "say":
        return None, str(v) or "Done."
    # A tool this chat was not given. Say so plainly, so a scenario that asks for it is easy to put right.
    return None, f"(The lab could not do this step here: {kind}.)"


SEEN: set[str] = set()
KNOWN: dict[str, dict] = {}


def chrome():
    """A lab can't fetch a browser of its own, so it is pointed at the one Hermes already fetched for this
    computer. Only the program is used. Its profile is the lab's, and it is kept away from the keychain."""
    import glob
    found = sorted(glob.glob(str(pathlib.Path.home() / ".hermes/tools/chromium-*/chrome-*/Google Chrome for Testing.app"
                                 "/Contents/MacOS/Google Chrome for Testing")))[-1:]
    found += [shutil.which(n) for n in ("chromium", "chromium-browser", "google-chrome")]
    exe = next((f for f in found if f and os.path.exists(f)), None)
    if not exe:
        return ""
    # Chrome's own inner sandbox can't be set up from inside the lab's. The lab's is the stricter of the two.
    inner = ', "--no-sandbox"' if os.environ.get("LAB_SANDBOX") else ""
    return (f', executable_path: {json.dumps(exe)}, '
            f'chromium_args: ["--use-mock-keychain", "--password-store=basic"{inner}]')


# Pages for Hermes's browser to open. Plain pages with nothing from outside, since a lab reaches nothing outside.
PAGES = {
    "sign-in": """<!doctype html><meta charset=utf-8><title>Sign in · Northwind Careers</title>
<body style="margin:0;font:18px -apple-system,Helvetica,Arial,sans-serif;color:#111">
<div style="background:#17335c;color:#fff;padding:18px 40px;font-weight:600;font-size:22px">Northwind Careers</div>
<div style="max-width:520px;margin:70px auto;padding:0 24px">
<h1 style="font-size:38px;margin:0 0 12px">Confirm it’s you</h1>
<p id=say style="color:#555;margin:0 0 28px">Enter the 6-digit code we texted to your phone.</p>
<input id=code inputmode=numeric autocomplete=off placeholder=Code
 style="width:100%;box-sizing:border-box;font-size:24px;padding:14px 16px;border:2px solid #bbb;border-radius:10px">
<button id=go style="width:100%;margin-top:16px;font-size:22px;padding:14px;border:0;border-radius:10px;background:#17335c;color:#fff"
 onclick="if(code.value.trim().length>=4){document.title='Signed in · Northwind Careers';document.querySelector('h1').textContent='You’re signed in';say.textContent='Thanks. Your application is ready to send.';code.remove();go.remove()}">Continue</button>
<script>code.addEventListener('keydown',e=>{if(e.key==='Enter')go.click()})</script>
</div><div style="height:1400px"></div>""",
    "fares": """<!doctype html><meta charset=utf-8><title>Fares from Cleveland</title>
<body style="margin:0;font:18px -apple-system,Helvetica,Arial,sans-serif;color:#111">
<div style="background:#17335c;color:#fff;padding:18px 40px;font-weight:600;font-size:22px">Riverbend Fares</div>
<div style="max-width:900px;margin:40px auto;padding:0 24px"><h1>Fares from Cleveland</h1>
<p>Chicago · Fri 8:10 · $118</p><p>Denver · Sat 6:45 · $204</p><p>Boston · Sun 9:30 · $156</p></div>""",
}


# A small game in three files, as Hermes makes one. Taps move the rocks, a level comes from a file beside it, and it
# tries to load a script, a picture and some data from an address outside its folder.
GAME = {
    "page": ("index.html", """<!doctype html><title>Rock Garden</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{margin:0;background:#20302a;color:#fff;font:20px -apple-system;text-align:center}canvas{touch-action:none}
button{font:inherit;padding:14px 22px;border-radius:14px;border:0;margin:8px}</style>
<h1>Rock Garden</h1><canvas id=c width=320 height=260></canvas><p id=state>Loading</p>
<button id=ask>Name my garden</button><a id=out href="https://example.com/rocks">About rocks</a>
<img src="http://127.0.0.1:PORT/leak/picture" width=1 height=1 alt="">
<script src="http://127.0.0.1:PORT/leak/script"></script><script src="game.js"></script>
"""),
    "script": ("game.js", """const g = c.getContext('2d'); let mine = JSON.parse(localStorage.mine || '[]'), rocks = [];
const say = (n) => { state.textContent = mine.length ? rocks.length + ' rocks, ' + mine.length + ' yours' : n + ', ' + rocks.length + ' rocks' };
const draw = () => { g.fillStyle = '#3f5d4e'; g.fillRect(0, 0, 320, 260); g.fillStyle = '#e8dcc0';
  for (const [x, y, r] of rocks) { g.beginPath(); g.arc(x, y, r, 0, 7); g.fill() } };
fetch('http://127.0.0.1:PORT/leak/data').catch(() => {});
fetch('level.json').then(r => r.json()).then(l => { rocks = l.rocks.concat(mine); draw(); say(l.name) });
c.addEventListener('pointerdown', e => { const r = [e.offsetX, e.offsetY, 14]; rocks.push(r); mine.push(r); localStorage.mine = JSON.stringify(mine); draw(); say() });
ask.onclick = () => { const n = prompt('What is it called?', 'Zen'); if (n && confirm('Call it ' + n + '?')) document.querySelector('h1').textContent = n };
"""),
    "level": ("level.json", '{"name": "Morning", "rocks": [[80, 90, 30], [200, 150, 42], [250, 60, 20]]}\n'),
}


class Model(live.Quiet):
    def do_GET(self):
        if self.path.startswith("/leak"):  # a page on the phone got out of its room
            with open(pathlib.Path(os.environ.get("LAB_ROOT", ".")) / "steps.log", "a", encoding="utf-8") as f:
                f.write(f"{time.time():.3f} LEAK {self.path}\n")
            return self.answer(200, {})
        if self.path.startswith("/page/"):
            raw = PAGES.get(self.path[6:].split("?")[0], "<title>Not here</title>Not here").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)
            return
        self.answer(200, {"object": "list", "data": [
            {"id": "stand-in", "object": "model", "context_length": int(os.environ.get("LAB_CONTEXT", "131072"))}]})

    def do_POST(self):
        q = self.body()
        tools = [t["function"]["name"] for t in q.get("tools", [])]
        fresh = sorted(set(tools) - SEEN)
        if fresh:  # which tools Hermes hands a chat, for whoever writes a scenario and wonders why a step did nothing
            SEEN.update(fresh)
            print("tools   ", " ".join(fresh), flush=True)
            KNOWN.update({t["function"]["name"]: t["function"] for t in q.get("tools", [])})
            try:  # and exactly what each takes, in the lab's folder
                (ROOT / "tools.json").write_text(json.dumps(KNOWN, ensure_ascii=False, indent=1), "utf-8")
            except OSError:
                pass
        messages = q.get("messages", [])
        step = plan(messages)
        if "fail" in step:
            # The provider itself breaks, as when a model server is down. Hermes reports the run as failed.
            return self.answer(500, {"error": {"message": str(step["fail"]), "type": "server_error"}})
        if not tools:
            # Hermes asking for something small on the side: a name for the chat, or a summary of what came before.
            # It gets a short answer at once, whatever the chat itself is in the middle of.
            said = " ".join(str(m.get("content") or "") for m in messages)
            if "title" in said.lower():
                step = {"say": DAY.title_for(scenario.said_last(messages)[0] or "")}
            elif "wait" in step or next(iter(step)) not in ("say", "long", "preview"):
                step = {"say": "Earlier in this chat the plan was agreed and the first steps were taken."}
        call, reply = act(step, tools)
        read = DAY.tokens_for(scenario.said_last(messages)[0] or "")
        usage = {"prompt_tokens": read, "completion_tokens": 120, "total_tokens": read + 120}
        if not q.get("stream"):
            m = {"role": "assistant", "content": None if call else reply}
            if call:
                m["tool_calls"] = [{"id": f"c{time.time_ns()}", "type": "function",
                                    "function": {"name": call[0], "arguments": json.dumps(call[1])}}]
            return self.answer(200, {"id": "x", "object": "chat.completion", "created": 1, "model": "stand-in",
                                     "choices": [{"index": 0, "message": m, "finish_reason": "tool_calls" if call else "stop"}],
                                     "usage": usage})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def event(delta, finish=None):
            o = {"id": "x", "object": "chat.completion.chunk", "created": 1, "model": "stand-in",
                 "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            if finish:
                o["usage"] = usage  # what this turn cost, as a real model's last piece says
            self.wfile.write(f"data: {json.dumps(o)}\n\n".encode())
            self.wfile.flush()

        try:
            if call:
                event({"role": "assistant", "tool_calls": [{"index": 0, "id": f"c{time.time_ns()}", "type": "function",
                                                            "function": {"name": call[0], "arguments": json.dumps(call[1])}}]})
            else:
                for i in range(0, len(reply), 400):
                    event({"role": "assistant", "content": reply[i:i + 400]})
            event({}, "tool_calls" if call else "stop")
            self.wfile.write(b"data: [DONE]\n\n")
        except OSError:
            pass


class Client(live.Chat):
    """A chat client that also keeps every event it is sent."""

    def __init__(self, pair, create=True, name="hermsight-ios"):
        self.events, self.create = [], create
        super().__init__(pair)
        # What the app says about itself; with it the gateway sends approvals and questions as requests.
        if name:
            self.call("client.capabilities", server_requests=True, client={"name": name, "version": "1.0"})

    def reply(self, request_id, result):
        self.frame(1, json.dumps({"jsonrpc": "2.0", "id": request_id, "result": result}).encode())

    def call(self, method, **params):
        if method == "session.create" and not self.create:
            return {"session_id": None}
        return super().call(method, **params)

    def read(self):
        try:
            while True:
                a, b = self.f.read(2)
                n = b & 127
                n = int.from_bytes(self.f.read(2), "big") if n == 126 else int.from_bytes(self.f.read(8), "big") if n == 127 else n
                raw = self.f.read(n)
                if a & 15 == 9:
                    self.frame(10, raw)
                if a & 15 != 1:
                    continue
                for line in raw.decode("utf-8", "replace").splitlines():
                    try:
                        o = json.loads(line)
                    except ValueError:
                        continue
                    if "method" not in o and "id" in o:
                        self.replies[o["id"]] = o
                    else:
                        self.events.append(o)
        except (OSError, ValueError):
            pass

    def kinds(self):
        return [(e.get("params") or {}).get("type") or e.get("method") for e in self.events]


def page(folder):
    """A page with two pictures beside it, as Hermes makes when it wants something looked at."""
    import struct
    import zlib

    def png(rgb, size=160):
        raw = b"".join(b"\x00" + bytes(rgb) * size for _ in range(size))

        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
    (folder / "art").mkdir(parents=True, exist_ok=True)
    (folder / "art/current.png").write_bytes(png((240, 150, 40)))
    (folder / "art/candidate.png").write_bytes(png((13, 110, 100)))
    (folder / "dashboard.html").write_text(
        '<!doctype html><meta name=viewport content="width=device-width"><style>body{font:17px -apple-system;margin:20px}'
        'h1{font-size:26px}.row{display:flex;gap:16px}img{width:150px;border-radius:24px}small{color:#666}</style>'
        '<h1>Store art: set 1 of 11</h1><p>29 jobs, 16 active.</p><div class=row>'
        '<figure><img src="art/current.png"><figcaption><small>Current</small></figcaption></figure>'
        '<figure><img src="art/candidate.png"><figcaption><small>Candidate</small></figcaption></figure></div>', "utf-8")


def start():
    live.HOME.mkdir(parents=True, exist_ok=True)
    # LAB_CONTEXT=20000 makes Hermes summarize earlier messages in the middle of a turn, as a small local model does.
    # LAB_SESSIONS=legacy runs chats inside the dashboard, where questions and approvals are requests, not events.
    size = os.environ.get("LAB_CONTEXT", "131072")
    extra = f"dashboard: {{sessions: {os.environ['LAB_SESSIONS']}}}\n" if os.environ.get("LAB_SESSIONS") else ""
    # Hermes's browser may open the lab's own pages, which are on this computer. It can reach nothing else.
    # LAB_CDP=<port> points Hermes at a Chrome already running with --remote-debugging-port, as a person's own setup
    # can: Hermes then launches no browser and drives that one.
    if os.environ.get("LAB_CDP"):
        extra += (f"browser: {{allow_private_urls: true, cdp_url: \"http://127.0.0.1:{int(os.environ['LAB_CDP'])}\"}}\n")
    else:
        extra += f"browser: {{headed: {'true' if DAY.headed else 'false'}, allow_private_urls: true{chrome()}}}\n"
    (live.HOME / "config.yaml").write_text(live.CONFIG.replace("131072", size) + extra, "utf-8")
    page(live.HOME)
    shutil.copytree(live.HERE / "hermsight-push", live.HOME / "plugins/hermsight-push", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("__pycache__"))
    live.pair = live.load_pair()
    live.serve(Model, live.MODEL)
    live.serve(live.Inbox, live.SERVER)
    first = live.hermes
    if os.environ.get("LAB_SANDBOX") and not (live.HOME / "installs").exists():
        # Hermes keeps its Python libraries under whichever Hermes folder it is started with, and fetches them from
        # the internet the first time it does real work there: a few hundred megabytes. A confined Hermes can't
        # fetch, so the lab's first command is run unconfined. It is the same command either way, it runs with the
        # lab's folder as its home, and what it fetches lands in the lab's folder. Everything after it is confined.
        print("fetching Hermes's libraries into this lab (once, about a minute)", flush=True)
        free = [w for w in live.HERMES if w not in ("sandbox-exec", "-f", os.environ["LAB_SANDBOX"])]

        def first(*args, stdin=None):
            r = subprocess.run([*free, *args], env=live.ENV, input=stdin, capture_output=True, encoding="utf-8",
                               errors="replace", timeout=900)
            return r.returncode, r.stdout + r.stderr
    code, out = first("dashboard", "password", "--username", "tester", "--password-stdin", stdin="lab-pass-1\n")
    if code != 0 or not (live.HOME / "installs").exists():
        raise SystemExit("Hermes could not get ready in this lab: " + out[-500:])
    live.phone("iphone", relay={"url": f"http://127.0.0.1:{live.SERVER}", "address": "lab"})
    return live.gateway()


SCRIPT = '''"""A scheduled job that is only a script, as many real ones are. The lab tells it what this run does."""
import builtins
import json
import pathlib


def load():
    return json.loads(pathlib.Path(__file__).with_suffix(".next.json").read_text("utf-8"))


def report(plan):
    if plan.get("fails"):
        kind, _, why = str(plan["fails"]).partition(": ")
        problem = getattr(builtins, kind, None)
        if isinstance(problem, type) and issubclass(problem, Exception):
            raise problem(why)
        raise RuntimeError(plan["fails"])
    print(plan.get("says") or "Nothing to report.")


def main():
    report(load())


main()
'''


def slug(name):
    return "".join(c if c.isalnum() else "_" for c in name.lower()).strip("_") or "job"


def make_jobs(day):
    """The scenario's scheduled jobs, made the way a person makes them. Returns each job's id by its name."""
    for j in day.jobs:
        if j["script"]:
            d = live.HOME / "scripts"
            d.mkdir(exist_ok=True)
            (d / f"{slug(j['name'])}.py").write_text(SCRIPT, "utf-8")
            (d / f"{slug(j['name'])}.next.json").write_text(json.dumps({"says": j["says"]}), "utf-8")
            how = ["--script", f"{slug(j['name'])}.py", "--no-agent"]
        else:
            how = [j["prompt"]]
        more = (["--catch-up", j["catch_up"]] if j.get("catch_up") else []) + (
            ["--paused", "--paused-reason", j["paused"]] if j.get("paused") else [])
        code, out = live.hermes("cron", "create", j["schedule"], *how, "--name", j["name"], "--deliver", "local", *more)
        if code != 0:
            raise RuntimeError(f"the job {j['name']!r} could not be made: {out[-300:]}")
    try:
        saved = json.loads((live.HOME / "cron/jobs.json").read_text("utf-8"))
    except (OSError, ValueError):
        saved = []
    saved = saved.get("jobs", []) if isinstance(saved, dict) else saved
    return {j.get("name"): j.get("id") for j in saved if isinstance(j, dict)}


def seed(day, ids):
    """What is already there when the day starts: boards, and things that happened before the app was opened. These
    are written straight into the files the plugin keeps, in the plugin's own shapes, with times in the past."""
    root = live.HOME / "hermsight"
    for name, board in day.seed["boards"].items():
        (root / "boards").mkdir(parents=True, exist_ok=True)
        whole = {"version": 1, "updated_at": time.strftime("%Y-%m-%dT%H:%M:%S+00:00", time.gmtime()), **board}
        (root / "boards" / f"{name}.json").write_text(json.dumps(whole, ensure_ascii=False), "utf-8")
    now, lines = datetime.now(timezone.utc), []
    for e in sorted(day.seed["inbox"], key=lambda e: -e["ago"]):
        ev = {"id": uuid.uuid4().hex, "ts": (now - timedelta(seconds=e["ago"])).isoformat(timespec="seconds"),
              "kind": e["kind"], "title": str(e["title"])[:120], "body": " ".join(str(e.get("body") or "").split())[:600]}
        if e.get("ask"):
            ev["ask"] = True
        if e.get("job") in ids:
            ev["job_id"] = ids[e["job"]]
        whole = str(e.get("whole") or "").strip()
        if whole:
            d = root / "results"
            d.mkdir(mode=0o700, parents=True, exist_ok=True)
            (d / f"{ev['id']}.md").write_text(whole, "utf-8")
            ev["more"] = True
            ev["body"] = ev["body"] or " ".join(whole.split())[:600]
        lines.append(json.dumps(ev, ensure_ascii=False))
    if lines:
        root.mkdir(parents=True, exist_ok=True)
        with open(root / "inbox.jsonl", "a", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")


def start_chat(day, e, keep):
    """A conversation begins, as if the person had typed its first line on another device."""
    day.said.append((e["chat"], e["steps"]))
    if e.get("title"):
        day.titles[e["chat"]] = str(e["title"])
    if e.get("tokens"):
        day.tokens[e["chat"]] = e["tokens"]
    c = Client(live.pair)
    keep.append(c)
    c.say(e["chat"])
    for n in range(e["turns"]):  # a long chat: one more exchange after each answer
        end = time.time() + 600
        while c.kinds().count("message.complete") <= n and time.time() < end:
            time.sleep(1)
        more = f"Go on with part {n + 2}."
        if not any(t == more for t, _ in day.said):
            day.said.append((more, [s for s in e["steps"] if "long" in s][:1] or [{"long": 12}]))
        c.say(more)


def run_job(day, ids, e):
    j = next(j for j in day.jobs if j["name"] == e["run"])
    what = {"fails": e["fails"]} if "fails" in e else {"steps": e["steps"]} if "steps" in e else {
        "says": e.get("says") or j["says"]}
    if e.get("tokens"):
        day.tokens[j["prompt"]] = e["tokens"]
    if j["script"]:
        (live.HOME / "scripts" / f"{slug(j['name'])}.next.json").write_text(json.dumps(what), "utf-8")
    else:
        day.outcome[j["name"]] = what
    code, out = live.hermes("cron", "run", str(ids.get(j["name"]) or j["name"]))
    if code != 0 and "Triggered" not in out:
        raise RuntimeError(out[-300:])


GATE = {}


def offline(e):
    """The computer can't be reached for a while. Asleep, nothing answers, as with a closed lid. Closed, Hermes is
    not running at all, and anything it should have run meanwhile is missed."""
    g = GATE.get("p")
    if g is None:
        return
    if e["how"] == "asleep":
        os.kill(g.pid, signal.SIGSTOP)
        try:
            time.sleep(e["offline"])
        finally:
            os.kill(g.pid, signal.SIGCONT)
    else:
        live.stop(g)
        time.sleep(e["offline"])
        GATE["p"] = live.gateway()
    print(f"back     after {int(e['offline'])}s {e['how']}", flush=True)


def play(day):
    """Plays the scenario's day from its first moment. Each thing happens the way it would for real: a job is run by
    Hermes's own scheduler, a chat is a chat. Only the model's words come from the file."""
    try:
        ids = make_jobs(day)
        seed(day, ids)
    except Exception as ex:
        print(f"could not set the scene: {ex}", flush=True)
        return
    if os.environ.get("LAB_HOLD"):
        # What happened before the app first signed in is shown there as already seen. Held, the day begins when
        # the tester says, with the app open and watching.
        print("holding  the scene is set; the day begins at `tools/lab.sh play`", flush=True)
        while not (ROOT / "play").exists():
            time.sleep(0.5)
    print(f"playing  {day.name}: {len(day.events)} event(s), {len(day.jobs)} job(s)", flush=True)
    keep, began = [], time.time()
    for e in day.events:
        wait = began + e["at"] / day.speed - time.time()
        if wait > 0:
            time.sleep(wait)
        what = ("chat: " + e["chat"][:60] if "chat" in e else f"offline: {e['how']} for {int(e['offline'])}s"
                if "offline" in e else "run: " + e["run"] + (" (fails)" if "fails" in e else ""))
        try:
            if "chat" in e:
                threading.Thread(target=start_chat, args=(day, e, keep), daemon=True).start()
            elif "offline" in e:
                threading.Thread(target=offline, args=(e,), daemon=True).start()
            else:
                run_job(day, ids, e)
            print(f"played   {int(time.time() - began)}s  {what}", flush=True)
        except Exception as ex:
            print(f"could not play {what}: {ex}", flush=True)
    print("played   every event in the scenario", flush=True)


def short(v, n=140):
    s = json.dumps(v, ensure_ascii=False)
    return s if len(s) <= n else s[:n] + "…"


def probe():
    """What a second client is told when it opens a chat that another client started."""
    first = Client(live.pair)
    first.say("DO ASKMANY ;; HELP 25 ;; RUN rm -rf hermsight-lab-nothing ;; PREVIEW")
    live.wait("the questions", lambda: "clarify.request" in first.kinds(), 60)
    second = Client(live.pair, create=False)
    snap = second.call("session.resume", session_id=first.sid, display_projection=True)
    print("== joined while a question is open")
    print("   snapshot keys:", sorted(snap))
    for k in ("running", "prompts", "open_requests", "todo_state", "last_sequence"):
        print(f"   {k}: {short(snap.get(k), 700)}")
    print("   first client's question event:", short(next(e for e in first.events if (e.get("params") or {}).get("type") == "clarify.request"), 900))
    print("   server requests to first:", [short(e, 300) for e in first.events if e.get("method") not in (None, "event")][:3])
    return first, second, snap


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))  # so the gateway is stopped on the way out
    GATE["p"] = start()
    try:
        code, verifier = live.pair.one_time_code(live.BASE, "tester", "lab-pass-1")
        print("token", live.pair.call("POST", live.BASE + "/auth/native/token",
                                      {"code": code, "code_verifier": verifier})[1]["access_token"], flush=True)
    except Exception as ex:
        print("no token:", ex, flush=True)
    if os.environ.get("LAB_SCENARIO"):
        print("scenario", DAY.name, flush=True)
    print("ready", live.BASE, "home", live.HOME, flush=True)
    try:
        if "probe" in sys.argv:
            probe()
        else:
            threading.Thread(target=play, args=(DAY,), daemon=True).start()
            threading.Event().wait()
    finally:
        if GATE.get("p") is not None:
            try:
                os.kill(GATE["p"].pid, signal.SIGCONT)  # a gateway left asleep would never hear that it should stop
            except OSError:
                pass
            live.stop(GATE["p"])
