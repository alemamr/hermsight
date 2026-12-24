"""Runs a real Hermes with this plugin and a stand-in model, and checks that every kind of alert arrives.

    python bridge/tests/live.py                 needs `hermes` on the PATH and `pip install cryptography`
    HERMES="docker run ..." LIVE_STOP="docker kill ..."    another way to run and stop Hermes

Everything lives in a throwaway HERMES_HOME. Never point it at a Hermes you use.
"""
import base64
import json
import os
import pathlib
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import types
import urllib.request
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = pathlib.Path(__file__).resolve().parents[1]
HERMES = shlex.split(os.environ["HERMES"]) if os.environ.get("HERMES") else [shutil.which("hermes") or "hermes"]
HOME = pathlib.Path(os.environ.get("LIVE_HOME") or tempfile.mkdtemp(prefix="hermsight-live-"))
ENV = {**os.environ, "HERMES_HOME": str(HOME), "PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8"}
# Where the app signs in, where the stand-in model listens, and where alerts are sent. A lab on a port of its own
# (LAB_PORT) uses the two after it, so several can run side by side.
PORT = int(os.environ.get("LAB_PORT") or 9240)
MODEL, SERVER = (9981, 9982) if PORT == 9240 else (PORT + 1, PORT + 2)
BASE = f"http://lab.localhost:{PORT}"
KEY = os.urandom(32)
TIMEOUT = 20  # seconds Hermes waits for an approval here
got, refuse, fails = [], [0], []

_find = socket.getaddrinfo
socket.getaddrinfo = lambda host, *a, **k: _find("127.0.0.1" if host == "lab.localhost" else host, *a, **k)


class Quiet(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def body(self):
        return json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")

    def answer(self, status, value):
        raw = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)


class Model(Quiet):
    """Repeats what it was told. RUN asks to run a command, ASK asks a question."""

    def do_GET(self):
        self.answer(200, {"object": "list", "data": [{"id": "stand-in", "object": "model", "context_length": 131072}]})

    def do_POST(self):
        q = self.body()
        said = [m for m in q.get("messages", []) if m.get("role") == "user"]
        text = said[-1]["content"] if said else ""
        text = text if isinstance(text, str) else " ".join(p.get("text", "") for p in text if isinstance(p, dict))
        last, tools = q.get("messages", [{}])[-1], [t["function"]["name"] for t in q.get("tools", [])]
        call = None
        if last.get("role") != "tool":
            # Hermes's notes around a scheduled prompt say "RUN TIME", which is not a command.
            run = re.search(r"RUN (?!TIME\b)(.+)", text)
            if run and "terminal" in tools:
                call = ("terminal", {"command": run.group(1)})
            elif "ASK" in text and "clarify" in tools:
                call = ("clarify", {"questions": [{"question": "Which city?", "choices": ["Austin", "Denver"]}]})
        reply = "You said: " + text[-200:]
        if not q.get("stream"):
            m = {"role": "assistant", "content": None if call else reply}
            if call:
                m["tool_calls"] = [{"id": "c1", "type": "function",
                                    "function": {"name": call[0], "arguments": json.dumps(call[1])}}]
            return self.answer(200, {"id": "x", "object": "chat.completion", "created": 1, "model": "stand-in",
                                     "choices": [{"index": 0, "message": m,
                                                  "finish_reason": "tool_calls" if call else "stop"}],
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
                event({"role": "assistant", "tool_calls": [
                    {"index": 0, "id": f"c{time.time_ns()}", "type": "function",
                     "function": {"name": call[0], "arguments": json.dumps(call[1])}}]})
            else:
                event({"role": "assistant", "content": reply})
            event({}, "tool_calls" if call else "stop")
            self.wfile.write(b"data: [DONE]\n\n")
        except OSError:
            pass


class Inbox(Quiet):
    """Stands in for the relay (/v1/push) and for ntfy (/)."""

    def do_POST(self):
        b = self.body()
        if refuse[0]:
            refuse[0] -= 1
            return self.answer(503, {})
        if self.path == "/v1/push":
            from cryptography.hazmat.primitives.ciphers.aead import AESGCM
            raw = base64.urlsafe_b64decode(b["data"] + "=" * (-len(b["data"]) % 4))
            alert = json.loads(AESGCM(KEY).decrypt(raw[:12], raw[12:], b"locked-alert-1"))
            got.append(("relay", alert))
            to_simulator(b, alert)
        else:
            got.append(("ntfy", {"title": b["title"], "body": b["message"]}))
        self.answer(200, {})


def to_simulator(b: dict, alert: dict) -> None:
    """With LAB_SIM naming a simulator, what the relay would send Apple goes to that simulator, as a real phone gets
    it, so an alert reaches the app even when the app isn't running. <lab>/push-mode says how: "unlocked" (the
    default) seals it with the app's own key from its device record; "unreadable" leaves it sealed with a key the
    app doesn't have; "old" also drops the buttons and ids sent in clear, as the relay did before 2026-12-21."""
    sim = os.environ.get("LAB_SIM")
    if not sim:
        return
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    mode = (pathlib.Path(os.environ.get("LAB_ROOT", ".")) / "push-mode")
    mode = mode.read_text().strip() if mode.exists() else "unlocked"
    sealed = b.get("data", "")
    if mode == "unlocked":
        for f in (HOME / "hermsight" / "devices").glob("*.json"):
            d = json.loads(f.read_text())
            if d.get("alert_key") and f.stem != "iphone":
                key = base64.b64decode(d["alert_key"])
                body = json.dumps(alert, ensure_ascii=False).encode()
                body += b" " * (-len(body) % 512)
                nonce = os.urandom(12)
                sealed = base64.urlsafe_b64encode(nonce + AESGCM(key).encrypt(nonce, body, b"locked-alert-1")) \
                    .rstrip(b"=").decode()
                break
    aps = {"alert": {"title": "Hermes", "body": "Open Hermsight to see what’s new."}, "sound": "default",
           "mutable-content": 1, "interruption-level": "time-sensitive" if b.get("urgent") else "active"}
    payload = {"aps": aps, "event": b.get("id", "")}
    if mode != "old":  # the same fields relay/core.mjs puts in the clear
        if b.get("category"):
            aps["category"] = b["category"]
        if b.get("prompt"):
            payload["prompt"], payload["generation"] = b["prompt"], b.get("generation", 0)
        if b.get("session"):
            payload["session"] = b["session"]
    payload["e"] = sealed
    f = pathlib.Path(os.environ.get("LAB_ROOT", ".")) / "tmp" / f"push-{b.get('id', 'x')}.json"
    f.write_text(json.dumps(payload))
    subprocess.run(["xcrun", "simctl", "push", sim, "app.hermsight.ios", str(f)], capture_output=True, timeout=30)


def serve(handler, port, host="127.0.0.1"):
    s = ThreadingHTTPServer((host, port), handler)
    s.handle_error = lambda *a: None  # Hermes hung up
    s.daemon_threads = True
    threading.Thread(target=s.serve_forever, daemon=True).start()


def hermes(*args, stdin=None, timeout=600):
    r = subprocess.run([*HERMES, *args], env=ENV, input=stdin, capture_output=True, encoding="utf-8",
                       errors="replace", timeout=timeout)
    return r.returncode, r.stdout + r.stderr


def wait(what, ok, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        v = ok()
        if v:
            return v
        time.sleep(0.2)
    raise AssertionError(f"waited {seconds} s for {what}")


def alert(kind, channel="relay", seconds=60, text=""):
    def find():
        for c, e in list(got):
            if c == channel and (channel == "ntfy" or e.get("kind") == kind) and text in json.dumps(e, ensure_ascii=False):
                got.remove((c, e))
                return e
    return wait(f"a {kind} alert", find, seconds)


def check(name, fn):
    t = time.time()
    try:
        fn()
        print(f"ok    {name} ({time.time() - t:.1f} s)", flush=True)
    except Exception as ex:
        fails.append(name)
        print(f"FAIL  {name}: {type(ex).__name__}: {ex}", flush=True)


class Chat:
    """The same calls the app makes."""

    def __init__(self, pair):
        code, verifier = pair.one_time_code(BASE, "tester", "lab-pass-1")
        token = pair.call("POST", BASE + "/auth/native/token", {"code": code, "code_verifier": verifier})[1]["access_token"]
        r = urllib.request.Request(BASE + "/api/auth/ws-ticket", data=b"{}", headers={
            "Authorization": "Bearer " + token, "Content-Type": "application/json"})
        ticket = json.load(urllib.request.urlopen(r, timeout=20))["ticket"]
        self.s = socket.create_connection(("127.0.0.1", PORT))
        self.s.sendall((f"GET /api/ws?ticket={ticket} HTTP/1.1\r\nHost: lab.localhost:{PORT}\r\nUpgrade: websocket\r\n"
                        f"Connection: Upgrade\r\nSec-WebSocket-Key: {base64.b64encode(os.urandom(16)).decode()}\r\n"
                        "Sec-WebSocket-Version: 13\r\n\r\n").encode())
        self.f = self.s.makefile("rb")
        assert b"101" in self.f.readline()
        while self.f.readline().strip():
            pass
        self.n, self.replies = 0, {}
        threading.Thread(target=self.read, daemon=True).start()
        self.sid = self.call("session.create", source="gui", request_id=str(uuid.uuid4()))["session_id"]

    def frame(self, op, b):
        mask, n = os.urandom(4), len(b)
        size = bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + n.to_bytes(2, "big")
        self.s.sendall(bytes([0x80 | op]) + size + mask + bytes(x ^ mask[i % 4] for i, x in enumerate(b)))

    def read(self):
        try:
            while True:
                a, b = self.f.read(2)
                n = b & 127
                n = int.from_bytes(self.f.read(2), "big") if n == 126 else int.from_bytes(self.f.read(8), "big") if n == 127 else n
                raw = self.f.read(n)
                if a & 15 == 9:
                    self.frame(10, raw)
                for line in raw.decode("utf-8", "replace").splitlines() if a & 15 == 1 else []:
                    try:
                        o = json.loads(line)
                    except ValueError:
                        continue
                    if "method" not in o and "id" in o:
                        self.replies[o["id"]] = o
        except (OSError, ValueError):
            pass

    def call(self, method, **params):
        self.n += 1
        i = str(self.n)
        self.frame(1, json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}).encode())
        o = wait(f"an answer to {method}", lambda: self.replies.pop(i, None), 30)
        if "error" in o:
            raise AssertionError(f"{method}: {o['error']}")
        return o.get("result") or {}

    def say(self, text):
        self.call("prompt.submit", session_id=self.sid, text=text, input_id=str(uuid.uuid4()))


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".new")
    tmp.write_text(json.dumps(value, ensure_ascii=False), "utf-8")
    os.replace(tmp, path)


def phone(name, **channel):
    """A phone's own record. Quiet hours are off unless a check asks for them: left out, the plugin's own 10 PM to
    7 AM applies, and what finishes is held for the morning, so these checks would pass by day and fail by night."""
    write(HOME / "hermsight/devices" / f"{name}.json", {
        "name": name, "timezone": "America/New_York", "utc_offset": -300, "preview": True, "min_seconds": 0,
        "quiet": {"on": False}, "alert_key": base64.b64encode(KEY).decode(), **channel})


def ask_for_test(device):
    i = str(uuid.uuid4())
    write(HOME / "hermsight/requests" / f"{i}.json", {"type": "test", "device": device})
    p = HOME / "hermsight/requests" / f"{i}.result"
    wait("the test's result", p.exists, 40)
    time.sleep(0.3)
    return json.loads(p.read_text("utf-8"))


def settled(quiet=8, most=90):
    """While it starts, Hermes loads every plugin again as its own installs land, and for that moment nothing a
    plugin listens for reaches it. An alert lost there is lost inside Hermes, so the first turn waits until Hermes
    has left the plugin alone for a while. Returns how often it was loaded."""
    log, seen, calm, end = HOME / "logs/gateway.log", -1, time.time(), time.time() + most
    while time.time() < end and time.time() - calm < quiet:
        try:
            n = len(re.findall(r"hermsight-push \S+ loaded", log.read_text("utf-8", "replace")))
        except OSError:
            n = 0
        if n != seen:
            seen, calm = n, time.time()
        time.sleep(0.5)
    return seen


def gateway():
    out = open(HOME / "gateway.out", "ab")
    p = subprocess.Popen([*(shlex.split(os.environ["LIVE_GATEWAY"]) if os.environ.get("LIVE_GATEWAY") else HERMES), "gateway", "run"], env=ENV, stdin=subprocess.DEVNULL, stdout=out, stderr=out)

    def up():
        if p.poll() is not None:
            raise AssertionError(f"the gateway ended with {p.returncode}")
        return pair.alive(f"http://127.0.0.1:{PORT}")
    wait("the gateway", up, int(os.environ.get("LAB_PATIENCE", "180")))
    print(f"      Hermes has loaded the plugin {settled()} time(s)", flush=True)
    return p


def stop(p):
    if p.poll() is not None:
        return
    if os.environ.get("LIVE_STOP"):
        subprocess.run(shlex.split(os.environ["LIVE_STOP"]), capture_output=True)
    elif os.name == "nt":
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(p.pid)], capture_output=True)
    else:
        p.kill()
    p.wait(60)
    wait("the gateway to end", lambda: not sys.modules["hermsight_live.pair"].alive(f"http://127.0.0.1:{PORT}"), 30)


def load_pair():
    pkg = types.ModuleType("hermsight_live")
    pkg.__path__ = [str(HERE / "hermsight-push")]
    sys.modules["hermsight_live"] = pkg
    import importlib
    os.environ["HERMES_HOME"] = str(HOME)
    return importlib.import_module("hermsight_live.pair")


CONFIG = f"""\
model: {{default: stand-in, provider: lab, base_url: "http://127.0.0.1:{MODEL}/v1", api_mode: chat_completions}}
providers:
  lab:
    name: Lab
    base_url: http://127.0.0.1:{MODEL}/v1
    api_mode: chat_completions
    default_model: stand-in
    api_key: none
    models: {{stand-in: {{context_length: 131072}}}}
webapp: {{enabled: true, port: {PORT}, public_url: "{BASE}"}}
approvals: {{mode: manual}}
memory: {{memory_enabled: false}}
updates: {{check: false}}
plugins: {{enabled: [hermsight-push]}}
"""

if __name__ == "__main__":
    for s in (sys.stdout, sys.stderr):
        s.reconfigure(encoding="utf-8", errors="replace")
    HOME.mkdir(parents=True, exist_ok=True)
    (HOME / "config.yaml").write_text(CONFIG.replace("mode: manual", f"mode: manual, timeout: {TIMEOUT}"), "utf-8")
    shutil.copytree(HERE / "hermsight-push", HOME / "plugins/hermsight-push", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("__pycache__"))
    pair = load_pair()
    serve(Model, MODEL)
    serve(Inbox, SERVER)
    print(hermes("--version")[1].splitlines()[:1], sys.platform, flush=True)
    print(hermes("dashboard", "password", "--username", "tester", "--password-stdin", stdin="lab-pass-1\n")[1].strip()[-200:])
    phone("iphone", relay={"url": f"http://127.0.0.1:{SERVER}", "address": "lab"})
    g = gateway()
    chat = None

    def finished():
        chat.say("grüß 完了 ✓")
        e = alert("done", text="完了")
        assert e["session"], e

    def night():
        """In quiet hours, whatever the time is here: a chat someone is using still says it is done, and so does a
        question. What nobody wrote (Hermes's own nudges start with "[") waits for the morning line."""
        relay = {"url": f"http://127.0.0.1:{SERVER}", "address": "lab"}
        h = datetime.now(timezone.utc).hour
        phone("iphone", relay=relay, timezone="UTC", utc_offset=0, quiet={"from": (h - 1) % 24, "to": (h + 3) % 24})
        try:
            chat.say("said at night")
            alert("done", text="said at night")
            Chat(pair).say("[Heartbeat] nobody wrote this")
            held = HOME / "hermsight/held.json"
            wait("the result to be held", lambda: held.exists() and json.loads(held.read_text()).get("iphone"), 60)
            Chat(pair).say("ASK")
            alert("question", text="city")
            assert not [e for _, e in got if e.get("kind") == "done"], "a result nobody waits for rang at night"
        finally:
            phone("iphone", relay=relay)  # morning, or every check after a failure here fails too
        alert("digest", text="1 result")

    def approval():
        chat.say("RUN rm -rf hermsight-live-nothing")
        e = alert("approval")
        chat.call("approval.respond", session_id=chat.sid, execution_generation=e["generation"],
                  prompt_id=e["prompt"], choice="deny")
        alert("done")

    def ran_out():
        """Said the moment Hermes stops waiting. Its settled hook, which can come much later, must not be what
        says it: that one is noted after."""
        chat.say("RUN rm -rf hermsight-live-nobody-answers")
        e = alert("approval", text="nobody-answers")
        out = alert("expired", seconds=TIMEOUT + 15)
        assert "nobody-answers" in json.dumps(out), out
        alert("done")

        def steps():
            lines = (HOME / "hermsight/actions.jsonl").read_text("utf-8").splitlines()
            return [x["step"] for x in map(json.loads, lines) if x.get("prompt") == e["prompt"]]
        wait("Hermes's own hook", lambda: "settled" in steps(), 30)
        assert steps() == ["asked", "ran out", "settled"], steps()

    def question():
        other = Chat(pair)
        other.say("ASK")
        alert("question", text="city")

    def board():
        b = {"title": "Trip", "updated_at": 1800000000, "widgets": [
            {"id": "k", "type": "stats", "items": [{"label": "Best price", "value": "$1,199"}]}]}
        write(HOME / "hermsight/app.json", {"rules": [
            {"id": "r", "board": "trip", "kind": "below", "widget": "k", "item": "Best price", "field": "value",
             "number": 1150, "enabled": True}]})
        write(HOME / "hermsight/boards/trip.json", b)
        wait("the first look", (HOME / "hermsight/watch/trip.json").exists, 40)
        b["widgets"][0]["items"][0]["value"], b["updated_at"] = "$1,149", 1800000100
        time.sleep(1.1)
        write(HOME / "hermsight/boards/trip.json", b)
        alert("board")

    def scheduled():
        code, out = hermes("cron", "create", "1m", "scheduled hello", "--deliver", "local")
        assert code == 0, out[-300:]
        alert("cron", seconds=240)

    def retried():
        refuse[0] = 2
        chat.say("after trouble")
        alert("done", text="after trouble", seconds=60)

    def survives():
        global g, chat
        refuse[0] = 10 ** 6
        chat.say("kept through a crash")
        try:
            wait("a refused try", lambda: refuse[0] < 10 ** 6, 30)
            stop(g)
        finally:
            refuse[0] = 0  # or every check after this one fails too
        g = gateway()
        alert("done", text="kept through a crash", seconds=90)
        chat = Chat(pair)
        chat.say("and works again")
        alert("done", text="and works again")

    def by_ntfy():
        phone("iphone", ntfy={"enabled": True, "server": f"http://127.0.0.1:{SERVER}", "topic": "lab-topic-1234567890"})
        assert ask_for_test("iphone")["via"] == "ntfy"
        alert("test", "ntfy")

    def secure():
        """Certificates are checked with what this system trusts: an answer, even a refusal, proves the connection."""
        phone("tls", relay={"url": "https://www.apple.com", "address": "lab"})
        r = ask_for_test("tls")
        (HOME / "hermsight/devices/tls.json").unlink()
        assert "HTTP Error 4" in r.get("error", ""), r

    def apple():
        """Apple refuses the made-up key, which proves the HTTP/2 connection to it works from here."""
        from cryptography.hazmat.primitives import serialization as s
        from cryptography.hazmat.primitives.asymmetric import ec
        pem = ec.generate_private_key(ec.SECP256R1()).private_bytes(
            s.Encoding.PEM, s.PrivateFormat.PKCS8, s.NoEncryption())
        (HOME / "hermsight/lab.p8").write_bytes(pem)
        write(HOME / "hermsight/apns.json", {"key_path": os.environ.get("LIVE_INSIDE", str(HOME)) + "/hermsight/lab.p8", "key_id": "A" * 10, "team_id": "B" * 10})
        phone("apple", apns={"token": "ab" * 32, "environment": "sandbox", "topic": "app.hermsight.ios"})
        r = ask_for_test("apple")
        (HOME / "hermsight/apns.json").unlink()
        (HOME / "hermsight/devices/apple.json").unlink()
        assert "answered 403" in r.get("error", ""), r

    def command():
        code, out = hermes("hermsight", "check")
        assert "Hermes is running" in out and "Instant alerts are running" in out, out

    def test_alert():
        assert ask_for_test("iphone").get("via") == "relay"
        alert("test")

    def sign_in():
        global chat
        chat = Chat(pair)

    try:
        for name, fn in (("the phone can sign in", sign_in), ("test alert", test_alert), ("finished", finished),
                         ("quiet hours", night),
                         ("approval, answered", approval),
                         ("approval, nobody answered", ran_out), ("question", question), ("a board changed", board),
                         ("a scheduled task", scheduled), ("the relay was down", retried),
                         ("Hermes crashed before it was sent", survives), ("through ntfy", by_ntfy),
                         ("certificates", secure), ("straight to Apple", apple), ("hermes hermsight check", command)):
            check(name, fn)
    finally:
        stop(g)
        if fails:
            print((HOME / "gateway.out").read_text("utf-8", "replace")[-4000:])
            log = HOME / "logs/gateway.log"
            print(log.read_text("utf-8", "replace")[-4000:] if log.exists() else "")
    print("failed: " + ", ".join(fails) if fails else "all alerts arrived")
    sys.exit(bool(fails))
