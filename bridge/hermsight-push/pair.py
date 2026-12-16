"""`hermes hermsight`: gets this computer ready and shows a code for the iPhone app to scan.

Every step checks first and changes only what is missing. The code holds a one-time sign-in that Hermes itself issues,
tied to a secret inside the code, and stops working after two minutes or one use. The password is never in it.
"""
from __future__ import annotations

import base64
import getpass
import hashlib
import http.server
import json
import os
import platform
import re
import secrets
import shutil
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path

from . import delivery, qr

CODE_LIFE = 100  # Hermes allows 120 seconds; the code on screen is replaced before that
PATIENCE = 900   # how long to wait for a person to do something in another window
REDIRECT = "http://127.0.0.1:53682/callback"
MAC = platform.system() == "Darwin"
WSL = "microsoft" in platform.release().lower()
CONTAINER = Path("/.dockerenv").exists() or Path("/run/.containerenv").exists()


def screen():
    """Whether a browser on this computer can show a page to the person."""
    if os.environ.get("SSH_CONNECTION") or CONTAINER or WSL:
        return False
    return platform.system() != "Linux" or bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))


def browse(url):
    """Opens the page here, or says where it is. A server may only have a text browser, which would take over."""
    if not screen() or not webbrowser.open(url):
        say(f"    Open this on your phone or any computer: {url}")


class Stop(Exception):
    """Something only the person can fix; the message says what."""


def arguments(p):
    p.add_argument("action", nargs="?", default="setup", choices=["setup", "check"], help="setup (default) or check")
    p.add_argument("--address", help="use this https:// address instead of Tailscale")
    p.add_argument("--username", help="Hermes sign-in name")
    p.add_argument("--terminal", action="store_true", help="show the code here instead of in the browser")


def say(text=""):
    print(text, flush=True)


def done(text):
    say(f"  \033[32m✓\033[0m {text}")


def note(text):
    say(f"  \033[33m•\033[0m {text}")


def run(cmd, timeout=60, stdin=None, quiet=False):
    """(exit code, what it said). Quiet leaves out warnings, for when the answer itself matters."""
    try:
        r = subprocess.run(cmd, capture_output=True, encoding="utf-8", errors="replace", timeout=timeout, input=stdin)
        return r.returncode, (r.stdout or "") + ("" if quiet else r.stderr or "")
    except subprocess.TimeoutExpired as e:
        text = lambda x: x.decode("utf-8", "replace") if isinstance(x, bytes) else x or ""
        return 124, text(e.stdout) + text(e.stderr)
    except OSError as e:
        return 127, str(e)


def hermes(*args, timeout=180, stdin=None, quiet=False):
    exe = os.environ.get("HERMSIGHT_HERMES") or shutil.which("hermes") or sys.argv[0]
    return run([exe, *args], timeout, stdin, quiet)


def background(*args):
    """For a command that may go on running: without a service, restarting Hermes becomes Hermes."""
    exe = os.environ.get("HERMSIGHT_HERMES") or shutil.which("hermes") or sys.argv[0]
    own = {"creationflags": 0x08000200} if os.name == "nt" else {"start_new_session": True}  # no window, own group
    try:
        return subprocess.Popen([exe, *args], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, **own)
    except OSError:
        return None


def setting(key):
    code, out = hermes("config", "get", key, quiet=True)
    line = next((x.strip() for x in reversed(out.splitlines()) if x.strip()), "")
    return "" if code or line.lower() in ("none", "null", "(not set)", "not set") else line.strip("'\"")


def web_port():
    try:
        return int(setting("webapp.port"))
    except ValueError:
        return 9120


def new_password():
    alphabet = "abcdefghjkmnpqrstuvwxyz23456789"
    return "-".join("".join(secrets.choice(alphabet) for _ in range(4)) for _ in range(4))


def set_password(username, password):
    return hermes("dashboard", "password", "--username", username, "--password-stdin", stdin=password + "\n")


def pause(text):
    if not sys.stdin or not sys.stdin.isatty():
        return
    try:
        input(f"  {text} ")
    except EOFError:
        pass


def wait_for(what, ok, every=2.0, seconds=PATIENCE):
    """Keeps checking by itself, so the person never has to come back and say they did it."""
    end = time.time() + seconds
    shown = False
    while True:
        v = ok()
        if v:
            return v
        if not shown:
            note(what)
            shown = True
        if time.time() >= end:
            raise Stop(f"Still waiting: {what} Run `hermes hermsight` again when it's done; it carries on from here.")
        time.sleep(every)


# talking to Hermes

class _Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a):
        return None


_open = urllib.request.build_opener(
    _Stay, urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=delivery.trust())).open


def call(method, url, body=None, cookie=None, timeout=12):
    """(status, json or None, headers). Never follows redirects. Status 0 when nothing answered."""
    h = {"Accept": "application/json"}
    if cookie:
        h["Cookie"] = cookie
    data = None
    if body is not None:
        data, h["Content-Type"] = json.dumps(body).encode(), "application/json"
    try:
        r = _open(urllib.request.Request(url, data=data, headers=h, method=method), timeout=timeout)
    except urllib.error.HTTPError as e:
        r = e
    except (urllib.error.URLError, OSError, ssl.SSLError, ValueError) as e:
        return 0, {"error": str(getattr(e, "reason", e))}, {}
    raw = r.read(2_000_000)
    try:
        v = json.loads(raw)
    except ValueError:
        v = None
    return r.status if hasattr(r, "status") else r.code, v, r.headers


def alive(base):
    code, v, _ = call("GET", base + "/api/status", timeout=8)
    return v if code == 200 and isinstance(v, dict) and ("version" in v or "auth_required" in v) else None


class BadPassword(Exception):
    pass


def one_time_code(base, username, password):
    """Hermes's own sign-in for native apps (RFC 8252), up to the code. Returns (code, the secret that unlocks it)."""
    verifier, state = secrets.token_urlsafe(48), secrets.token_urlsafe(24)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    q = urllib.parse.urlencode({
        "provider": "basic", "code_challenge": challenge, "code_challenge_method": "S256",
        "redirect_uri": REDIRECT, "state": state,
    })
    code, _, h = call("GET", f"{base}/auth/native/authorize?{q}")
    if code in (429, 503):
        raise Stop("Hermes has had too many sign-in attempts. Wait ten minutes, then run `hermes hermsight` again.")
    if code != 302:
        raise Stop(f"This Hermes didn't offer app sign-in (it answered {code}). "
                   "Update Hermes with `hermes update`, then try again.")
    cookie = "; ".join(c.split(";")[0] for c in h.get_all("Set-Cookie") or [])
    login = {"provider": "basic", "username": username, "password": password}
    code, v, _ = call("POST", base + "/auth/password-login", login, cookie)
    if code == 401:
        raise BadPassword()
    if code == 429:
        raise Stop("Too many password attempts. Wait a minute, then run `hermes hermsight` again.")
    nxt = urllib.parse.parse_qs(urllib.parse.urlsplit((v or {}).get("next") or "").query)
    if code != 200 or nxt.get("state") != [state] or not nxt.get("code"):
        raise Stop(f"Hermes didn't complete the sign-in (it answered {code}).")
    return nxt["code"][0], verifier


# steps

class Setup:
    def __init__(self, args):
        self.args = args
        self.restart = False
        self.password = None
        self.username = args.username or ""
        self.port = 9120
        self.address = ""

    @property
    def local(self):
        return f"http://127.0.0.1:{self.port}"

    def hermes_ready(self):
        self.port = web_port()
        if setting("webapp.enabled").lower() != "true":
            note("Turning on Hermes's connection for phones and browsers. This can take a minute.")
            hermes("webapp", "--build-only", timeout=900)
            code, out = hermes("config", "set", "webapp.enabled", "true")
            if code:
                raise Stop("Hermes's settings couldn't be changed: " + out.strip()[-200:])
            self.restart = True
        self.username = self.username or setting("dashboard.basic_auth.username")
        if not self.username:
            self.password = new_password()
            self.username = "hermes"
            code, out = set_password(self.username, self.password)
            if code:
                raise Stop("A sign-in couldn't be created: " + out.strip()[-200:])
            self.restart = True
            done("Created a sign-in for you. The phone won't ask for it. Keep it for signing in from a browser:")
            say(f"      name      {self.username}\n      password  {self.password}")
        done("Hermes is set up")

    def reachable(self):
        if self.args.address:
            a = self.args.address.rstrip("/")
            u = urllib.parse.urlsplit(a)
            h = u.hostname or ""
            if u.scheme != "https" and not (u.scheme == "http" and (h == "localhost" or h.endswith(".localhost"))):
                raise Stop("The address has to start with https:// so nobody can read what's sent.")
            self.address = a
        else:
            self.address = self.tailscale()
        if (setting("webapp.public_url") or "").rstrip("/") != self.address:
            code, out = hermes("config", "set", "webapp.public_url", self.address)
            if code:
                raise Stop("Hermes's settings couldn't be changed: " + out.strip()[-200:])
            self.restart = True
        done(f"Private address: {self.address}")

    def tailscale(self):
        ts = wait_for_tailscale()
        st = tailscale_status(ts)
        if st.get("BackendState") == "Stopped":
            run([ts, "up", "--timeout=15s"], 20)
        if tailscale_status(ts).get("BackendState") != "Running":
            if MAC:
                run(["open", "-a", "Tailscale"], 10)
            else:
                _, out = run([ts, "up", "--timeout=5s"], 12)
                open_link(out)
            wait_for("Sign in to Tailscale in the window that opened. Use any account you like, and remember which one.",
                     lambda: tailscale_status(ts).get("BackendState") == "Running")
        done("Tailscale is on")
        name = lambda: ((tailscale_status(ts).get("Self") or {}).get("DNSName") or "").rstrip(".")
        host = wait_for("Waiting for Tailscale to name this computer.", name)
        found = served(ts, host, self.port)
        if found:
            return found
        if not tailscale_status(ts).get("CertDomains"):
            browse("https://login.tailscale.com/admin/dns")
            wait_for("Tailscale needs secure addresses turned on, once. "
                     "In the page that opened, scroll down and press “Enable HTTPS”.",
                     lambda: tailscale_status(ts).get("CertDomains"), every=4)
        port = free_port(ts)
        asked = False

        def serve():
            nonlocal asked
            code, out = run([ts, "serve", "--bg", f"--https={port}", f"http://127.0.0.1:{self.port}"], 25)
            if code == 0:
                return served(ts, host, self.port)
            if not asked:
                asked = open_link(out)
                if not asked and "access denied" in out.lower():
                    raise Stop("Tailscale wants an administrator's OK. As an administrator of this computer, "
                               "run this once, then `hermes hermsight` again:\n"
                               f"  tailscale set --operator={getpass.getuser()}")
            return None

        return wait_for("Tailscale wants your OK to share Hermes privately between your own devices. "
                        "Press Enable in the page that opened.", serve, every=4)

    def apply(self):
        """The only step that can interrupt a task, so it is the only one that asks."""
        if not self.restart:
            return
        state = delivery._read(delivery.home() / "gateway_state.json") or {}
        if state.get("gateway_state") == "running" and int(state.get("active_agents") or 0) > 0:
            say()
            note("Hermes has a chat open. If it's in the middle of a task, let it finish first.")
            pause("Press Return to restart Hermes now.")
        else:
            note("Restarting Hermes so the changes take effect.")
        self.come_back("restart")
        self.restart = False
        done("Hermes restarted")

    def come_back(self, *steps):
        for step in (*steps, "start"):
            if self.answers(background("gateway", step)):
                return
        wait_for("Start Hermes again the way you usually do, for example with `hermes gateway run` in another window"
                 + (", or restart its container" if CONTAINER else "") + ". This carries on by itself. "
                 "(`hermes gateway install` makes Hermes start by itself from then on.)", lambda: alive(self.local))

    def answers(self, command, seconds=180):
        """Whether Hermes is there again: the command has ended, or Hermes was gone and is back."""
        end, gone, ended = time.time() + seconds, False, None
        while time.time() < end:
            up, code = alive(self.local), command.poll() if command else 1
            gone = gone or not up
            if up and (gone or code is not None):
                return True
            if code:
                ended = ended or time.time()
                if time.time() - ended > 15:
                    return False
            time.sleep(1)
        return False

    def verify(self):
        if not alive(self.local):
            note("Hermes isn't answering. Starting it.")
            self.come_back("start")
        if not alive(self.address):
            wait_for("Getting the secure address ready. The first time can take a minute.",
                     lambda: alive(self.address), every=4, seconds=240)
        providers = (alive(self.address) or {}).get("auth_providers") or []
        if "basic" not in providers:
            raise Stop("Hermes isn't asking for a name and password, so a phone can't sign in safely.\n"
                       "Run `hermes dashboard password`, restart Hermes, then run `hermes hermsight` again.")
        done("Hermes answers at that address")

    def sign_in(self):
        if self.password:
            return one_time_code(self.address, self.username, self.password)
        for left in (2, 1, 0):
            if not sys.stdin or not sys.stdin.isatty():
                raise Stop("Run `hermes hermsight` in a Terminal window so it can ask for your Hermes password.")
            say()
            pw = getpass.getpass(
                f"  Your Hermes password for “{self.username}” (the one for the web app). Nothing shows as you type.\n"
                "  Forgot it? Just press Return to make a new one.\n  Password: ")
            if not pw:
                self.new_password()
                return one_time_code(self.address, self.username, self.password)
            try:
                got = one_time_code(self.address, self.username, pw)
                self.password = pw
                return got
            except BadPassword:
                note("That's not it. " + ("Try again." if left else ""))
        raise Stop("The password didn't match. Run `hermes hermsight` again, "
                   "and press Return at the password to make a new one.")

    def new_password(self):
        pause("This signs out every browser and phone using the old one. Press Return to go on, or Control-C to stop.")
        self.password = new_password()
        code, out = set_password(self.username, self.password)
        if code:
            raise Stop("The password couldn't be changed: " + out.strip()[-200:])
        done("New sign-in. Keep it for signing in from a browser:")
        say(f"      name      {self.username}\n      password  {self.password}")
        self.restart = True
        self.apply()

    def link(self, code, verifier):
        fields = {"u": self.address, "c": code, "k": verifier, "n": self.username}
        return "hermsight://pair?" + urllib.parse.urlencode(fields)


# Tailscale

def find_tailscale():
    for p in (os.environ.get("HERMSIGHT_TAILSCALE"), shutil.which("tailscale"),
              "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
              r"C:\Program Files\Tailscale\tailscale.exe", "/mnt/c/Program Files/Tailscale/tailscale.exe",
              "/usr/local/bin/tailscale", "/var/packages/Tailscale/target/bin/tailscale"):
        if p and Path(p).exists():
            return p
    return None


def wait_for_tailscale():
    ts = find_tailscale()
    if ts:
        return ts
    if CONTAINER:
        raise Stop("Hermes is in a container, and Tailscale belongs on the computer around it.\n"
                   "There, share Hermes with your own devices:\n"
                   f"  tailscale serve --bg {web_port()}\n"
                   "Then run this in the container, with the https address it prints:\n"
                   "  hermes hermsight --address https://…")
    say()
    note("Tailscale connects your phone to this computer privately, from anywhere. It's free for personal use.")
    browse("https://tailscale.com/download")
    return wait_for("Install Tailscale from the page that opened. This carries on by itself.", find_tailscale)


def tailscale_status(ts):
    _, out = run([ts, "status", "--json"], 15)
    try:
        v = json.loads(out[out.index("{"):])
        return v if isinstance(v, dict) else {}
    except ValueError:
        return {}


def _serve_config(ts):
    _, out = run([ts, "serve", "status", "--json"], 15)
    try:
        v = json.loads(out[out.index("{"):])
        return v if isinstance(v, dict) else {}
    except ValueError:
        return {}


def served(ts, host, port):
    """The address an existing Tailscale share already gives Hermes, if there is one."""
    cfg = _serve_config(ts)
    for where, web in (cfg.get("Web") or {}).items():
        h, _, p = where.rpartition(":")
        target = (((web or {}).get("Handlers") or {}).get("/") or {}).get("Proxy") or ""
        if h == host and re.fullmatch(rf"(https?://)?(127\.0\.0\.1|localhost|\[::1\]):{port}/?", target):
            if (cfg.get("AllowFunnel") or {}).get(where):
                raise Stop("Tailscale is sharing Hermes with the whole internet (Funnel). Turn that off first:\n"
                           f"  tailscale funnel --https={p} off\nThen run `hermes hermsight` again.")
            return f"https://{host}" + ("" if p == "443" else f":{p}")
    return None


def free_port(ts):
    cfg = _serve_config(ts)
    used = {w.rpartition(":")[2] for w in cfg.get("Web") or {}} | set((cfg.get("TCP") or {}).keys())
    for p in ("443", "8443", "10443", "44300", "44443"):
        if p not in used:
            return p
    raise Stop("Every usual Tailscale port on this computer is taken. Free one, or use --address.")


def open_link(text):
    m = re.search(r"https://login\.tailscale\.com/\S+", text)
    if m:
        browse(m.group(0))
    return bool(m)


# the page with the code

PAGE = Path(__file__).with_name("page.html").read_text("utf-8")


HEADERS = {
    "Cache-Control": "no-store",
    "Referrer-Policy": "no-referrer",
    "X-Frame-Options": "DENY",
    "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; "
                               "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'",
}


class Page:
    """On this computer only, behind an address nobody can guess, gone when setup ends."""

    def __init__(self):
        self.state = {"link": "", "svg": "", "left": 0, "done": False, "over": False}
        self.until = 0.0
        key = "/" + secrets.token_urlsafe(24)
        page = self

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                host = (self.headers.get("Host") or "").rsplit(":", 1)[0]
                if host not in ("127.0.0.1", "localhost") or self.path not in (key, key + "/state"):
                    self.send_error(404)
                    return
                if self.path == key:
                    body, kind = PAGE.encode(), "text/html; charset=utf-8"
                else:
                    left = max(0, round(page.until - time.time()))
                    body, kind = json.dumps({**page.state, "left": left}).encode(), "application/json"
                self.send_response(200)
                for k, v in HEADERS.items():
                    self.send_header(k, v)
                self.send_header("Content-Type", kind)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.server.daemon_threads = True
        self.url = f"http://127.0.0.1:{self.server.server_port}{key}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def show(self, link):
        self.state = {**self.state, "link": link, "svg": qr.svg(qr.encode(link))}
        self.until = time.time() + CODE_LIFE

    def close(self):
        self.server.shutdown()


def phones():
    return {p.name: p.stat().st_mtime for p in (delivery.root() / "devices").glob("*.json")}


def pair(s, first, minutes=15):
    remote = s.args.terminal or not screen()
    before, page, code = phones(), None, first
    end = time.time() + minutes * 60
    try:
        if not remote:
            page = Page()
        while time.time() < end:
            link = s.link(*code)
            if page:
                page.show(link)
                if code is first:
                    if webbrowser.open(page.url):
                        say()
                        done("A page with a code is open in your browser. Scan it with Hermsight.")
                    else:
                        page.close()
                        page = None
            if not page:
                say("\n" + qr.terminal(qr.encode(link)))
                say("\n  Scan this with Hermsight. It changes every couple of minutes.\n")
            t = time.time() + CODE_LIFE
            while time.time() < t:
                now = phones()
                if any(before.get(k) != v for k, v in now.items()):
                    if page:
                        page.state["done"] = True
                        time.sleep(4)
                    done("Your iPhone is connected. You can close this window.")
                    return 0
                time.sleep(1)
            code = one_time_code(s.address, s.username, s.password)
        if page:
            page.state["over"] = True
            time.sleep(3)
        note("Stopped waiting. Run `hermes hermsight` again when you have the phone ready.")
        return 1
    finally:
        if page:
            page.close()


def check():
    """What works and what doesn't, without changing anything."""
    s = Setup(type("A", (), {"username": None, "address": None})())
    s.port = web_port()
    ok = True

    def line(good, text, fix=""):
        nonlocal ok
        ok &= bool(good)
        (done if good else note)(text if good else f"{text} {fix}".strip())

    line(setting("webapp.enabled").lower() == "true", "Phone connection is on", "It's off. Run `hermes hermsight`.")
    line(alive(s.local), "Hermes is running", "It isn't answering. Run `hermes gateway start`.")
    a = setting("webapp.public_url").rstrip("/")
    line(a, f"Address: {a}" if a else "No address yet.", "Run `hermes hermsight`.")
    if a:
        line(alive(a), "The address works", "It doesn't answer. Check that Tailscale is on.")
    b = delivery._read(delivery.root() / "bridge.json") or {}
    line(b.get("version") == delivery.VERSION, "Instant alerts are running", "They start when Hermes next restarts.")
    n = len(phones())
    line(n, f"{n} iPhone{'' if n == 1 else 's'} connected" if n else "No iPhone connected yet.", "Run `hermes hermsight`.")
    # Said, never counted as broken: alerts may be off on the phone by choice, and one missed alert is in the past.
    if n and all(delivery.channels(d) for d in delivery.devices().values()):
        done(f"Alerts can reach {'it' if n == 1 else 'them'}")
    elif n:
        note("An iPhone hasn't said how to reach it with alerts. Open the app on it.")
    x = delivery.last()
    if x:
        (done if x["result"] in ("sent", "off") else note)(f"Last alert: {delivery.OUTCOMES[x['result']]}.")
    return 0 if ok else 1


def main(args):
    for stream in (sys.stdout, sys.stderr):  # a Windows console may not know ✓ or the code's blocks
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")
    try:
        if args.action == "check":
            return check()
        say("\n\033[1mConnect Hermsight to this computer\033[0m")
        s = Setup(args)
        s.hermes_ready()
        s.reachable()
        s.apply()
        s.verify()
        return pair(s, s.sign_in())
    except Stop as e:
        say()
        note(str(e))
        return 1
    except BadPassword:
        note("Hermes didn't accept the sign-in it was just given. "
             "Restart Hermes (`hermes gateway restart`) and run `hermes hermsight` again.")
        return 1
    except KeyboardInterrupt:
        say("\n  Stopped. Nothing is broken; run `hermes hermsight` any time.")
        return 130
