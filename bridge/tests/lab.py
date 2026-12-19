"""Keeps a throwaway Hermes running with a scripted stand-in model, for the app and for probing the gateway.

    python bridge/tests/lab.py            runs until stopped; sign in at http://lab.localhost:9240 as tester / lab-pass-1
    python bridge/tests/lab.py probe      also prints what a second client sees when it joins a chat mid-run

The model does what the last message tells it, one step per turn of the tool loop:

    DO ASKMANY ;; RUN rm -rf nothing ;; HELP 20 ;; WAIT 5 ;; PREVIEW ;; LONG ;; SAY finished

    RUN <command>   asks to run it (a risky one waits for approval)
    ASK             one question          ASKMANY     five questions at once (the most Hermes allows)
    HELP <seconds>  two helpers that each work for that long
    WAIT <seconds>  thinks for that long  SAY <text>  says it
    PREVIEW         an answer with a preview line        LONG   a long answer

Everything lives in a throwaway HERMES_HOME. Never point it at a Hermes you use.
"""
import json
import os
import pathlib
import shutil
import sys
import tempfile
import threading
import time

# The app reads and writes "~/.hermes/hermsight/…" on the computer it is connected to. So the lab's Hermes gets a home
# folder of its own, with its Hermes folder at ~/.hermes inside it. Without this, an app signed in to the lab would
# reach the real ~/.hermes of whoever runs the lab: their alerts, their devices, their settings.
ROOT = pathlib.Path(os.environ.get("LAB_ROOT") or tempfile.mkdtemp(prefix="hermsight-lab-")).resolve()
os.environ["LIVE_HOME"] = str(ROOT / ".hermes")
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import live  # noqa: E402

live.ENV["HOME"] = str(ROOT)
assert live.HOME == ROOT / ".hermes" and pathlib.Path.home() != ROOT, "the lab must not share a home folder with its user"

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
LONG = "\n\n".join(f"## Part {n}\n\n" + " ".join(f"Sentence {i} of part {n} says a little more about the plan." for i in range(1, 9))
                   for n in range(1, 13))


def plan(messages):
    """The step this turn of the tool loop should take, from the last thing the person (or a parent) said."""
    said = [i for i, m in enumerate(messages) if m.get("role") == "user"]
    if not said:
        return None
    text = messages[said[-1]].get("content") or ""
    text = text if isinstance(text, str) else " ".join(p.get("text", "") for p in text if isinstance(p, dict))
    if "DO " not in text:
        return ("SAY", "You said: " + text[-200:])
    steps = [s.strip() for s in text.split("DO ", 1)[1].split(";;")]
    done = sum(1 for m in messages[said[-1]:] if m.get("role") == "tool")
    if done >= len(steps):
        return ("SAY", "All steps done.")
    word, _, rest = steps[done].partition(" ")
    return (word, rest.strip())


class Model(live.Quiet):
    def do_GET(self):
        self.answer(200, {"object": "list", "data": [
            {"id": "stand-in", "object": "model", "context_length": int(os.environ.get("LAB_CONTEXT", "131072"))}]})

    def do_POST(self):
        q = self.body()
        tools = [t["function"]["name"] for t in q.get("tools", [])]
        word, rest = plan(q.get("messages", [])) or ("SAY", "Hello.")
        call, reply = None, ""
        if word == "RUN" and "terminal" in tools:
            call = ("terminal", {"command": rest})
        elif word == "ASK" and "clarify" in tools:
            call = ("clarify", {"questions": [{"question": "Which city?", "choices": ["Austin", "Denver"]}]})
        elif word == "ASKMANY" and "clarify" in tools:
            call = ("clarify", {"questions": MANY})
        elif word == "HELP" and "delegate_task" in tools:
            call = ("delegate_task", {"tasks": [
                {"goal": f"Review the store-art sets. DO WAIT {rest or 10} ;; SAY The art review is finished.",
                 "context": "A stand-in helper."},
                {"goal": f"Hunt fresh job leads. DO WAIT {rest or 10} ;; SAY Found three leads.", "context": "A stand-in helper."}]})
        elif word == "WAIT":
            time.sleep(float(rest or 1))
            call = ("terminal", {"command": "true"}) if "terminal" in tools else None
            reply = "Waited."
        elif word == "PREVIEW":
            reply = 'Here is the dashboard.\n\n::preview{file="' + str(live.HOME / "dashboard.html") + '"}\n\nThat is the latest.'
        elif word == "LONG":
            reply = LONG
        else:
            reply = rest or "Done."
        if not q.get("stream"):
            m = {"role": "assistant", "content": None if call else reply}
            if call:
                m["tool_calls"] = [{"id": f"c{time.time_ns()}", "type": "function",
                                    "function": {"name": call[0], "arguments": json.dumps(call[1])}}]
            return self.answer(200, {"id": "x", "object": "chat.completion", "created": 1, "model": "stand-in",
                                     "choices": [{"index": 0, "message": m, "finish_reason": "tool_calls" if call else "stop"}],
                                     "usage": {"prompt_tokens": 9, "completion_tokens": 9, "total_tokens": 18}})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def event(delta, finish=None):
            o = {"id": "x", "object": "chat.completion.chunk", "created": 1, "model": "stand-in",
                 "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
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
    (live.HOME / "config.yaml").write_text(live.CONFIG.replace("131072", size) + extra, "utf-8")
    page(live.HOME)
    shutil.copytree(live.HERE / "hermsight-push", live.HOME / "plugins/hermsight-push", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("__pycache__"))
    live.pair = live.load_pair()
    live.serve(Model, live.MODEL)
    live.serve(live.Inbox, live.SERVER)
    live.hermes("dashboard", "password", "--username", "tester", "--password-stdin", stdin="lab-pass-1\n")
    live.phone("iphone", relay={"url": f"http://127.0.0.1:{live.SERVER}", "address": "lab"})
    return live.gateway()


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
    g = start()
    print("ready", live.BASE, "home", live.HOME, flush=True)
    try:
        if "probe" in sys.argv:
            probe()
        else:
            threading.Event().wait()
    finally:
        live.stop(g)
