"""Hermes's own browser, seen and driven from the phone: what may be looked at, what may be touched and when, and
that Hermes keeps its hands off while the person has it. The second half drives a real browser."""
import base64
import importlib.util
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest

HERE = pathlib.Path(__file__).resolve().parent
P = HERE.parent / "hermsight-push"
pkg = types.ModuleType("hermsight_browser_test")
pkg.__path__ = [str(P)]
sys.modules["hermsight_browser_test"] = pkg
import hermsight_browser_test.browser as B  # noqa: E402

spec = importlib.util.spec_from_file_location("tab_sweep_for_browser", HERE.parent / "extras" / "tab_sweep.py")
T = importlib.util.module_from_spec(spec)
spec.loader.exec_module(T)

NOW = 1_800_000_000.0


class WhoHasIt(unittest.TestCase):
    def setUp(self):
        B.reset()

    def test_hermes_has_it_until_it_is_taken_and_gets_it_back_when_the_phone_goes_quiet(self):
        self.assertEqual(B.who(NOW), "hermes")
        got = B.take({}, now=NOW)
        self.assertEqual(B.who(NOW + 1), "you")
        self.assertEqual(got["seconds"], B.LEASE)
        self.assertGreaterEqual(len(got["token"]), 24, "a key nobody could guess")
        self.assertEqual(B.who(NOW + B.LEASE + 1), "hermes", "the app went away, so it goes back by itself")
        # Each thing the person does keeps it theirs a little longer.
        B.take({}, now=NOW)
        B.renew(B.take({}, now=NOW)["token"], now=NOW + B.LEASE - 5)
        self.assertEqual(B.who(NOW + B.LEASE + 5), "you")

    def test_only_the_one_who_took_it_can_act_or_hand_it_back(self):
        token = B.take({}, now=NOW)["token"]
        for bad in ("", None, "guess", token[:-1]):
            with self.assertRaises(B.Wrong):
                B.renew(bad, now=NOW + 1)
        with self.assertRaises(B.Wrong):
            B.give({"token": "guess"}, now=NOW + 1)
        self.assertEqual(B.who(NOW + 2), "you")
        self.assertEqual(B.give({"token": token}, now=NOW + 3)["control"], "hermes")
        with self.assertRaises(B.Wrong) as ex:
            B.renew(token, now=NOW + 4)
        self.assertIn("Take control", str(ex.exception), "says what to do, not just no")

    def test_looking_without_touching_only_keeps_it_so_long(self):
        token = B.take({}, now=NOW)["token"]
        at = NOW
        while at < NOW + B.IDLE - 20:  # the view is open and asking, and nobody touches the page
            at += 10
            B.renew(token, now=at)
        self.assertEqual(B.who(at), "you")
        self.assertEqual(B.who(NOW + B.IDLE + 1), "hermes", "a phone left open on the table gives it back")
        with self.assertRaises(B.Wrong) as ex:
            B.renew(token, now=NOW + B.IDLE + 1)
        self.assertIn("without a touch", str(ex.exception))
        # A touch starts the count again.
        token = B.take({}, now=NOW)["token"]
        B.renew(token, now=NOW + 40)
        B.renew(token, now=NOW + 80)
        B.renew(token, now=NOW + 100, touch=True)
        for at in range(110, int(100 + B.IDLE) - 10, 30):
            B.renew(token, now=NOW + at)
        self.assertEqual(B.who(NOW + 100 + B.IDLE - 20), "you")

    def test_it_says_when_hermes_was_turned_away_and_handing_back_twice_is_fine(self):
        token = B.take({}, now=NOW)["token"]
        self.assertIsNone(B.status({}, home=pathlib.Path(tempfile.mkdtemp()), now=NOW + 1)["waiting"])
        B.hold("browser_exec", args={"code": "page.fill('#card', '4111')"}, session_id="s7", now=NOW + 2)
        B.hold("browser_exec", session_id="s7", now=NOW + 3)
        waiting = B.status({}, home=pathlib.Path(tempfile.mkdtemp()), now=NOW + 4)["waiting"]
        self.assertEqual(waiting, {"session": "s7", "count": 2})
        self.assertNotIn("4111", json.dumps(waiting), "which chat and how often, never what it was trying to do")
        self.assertEqual(B.give({"token": token}, now=NOW + 5)["waiting"], {"session": "s7", "count": 2})
        again = B.give({"token": token}, now=NOW + 6)
        self.assertEqual(again["control"], "hermes", "already back: nothing to refuse")
        self.assertEqual(B.give({}, now=NOW + 60)["waiting"]["session"], "s7",
                         "still waiting to hear, however the browser came back")
        self.assertIsNone(B.hold("browser_exec", session_id="s7", now=NOW + 70))
        self.assertIsNone(B.status({}, home=pathlib.Path(tempfile.mkdtemp()), now=NOW + 71)["waiting"],
                          "Hermes is back in the browser, so nobody is waiting")
        B.take({}, now=NOW + 100)
        B.hold("browser_exec", session_id="s7", now=NOW + 101)
        self.assertIsNone(B.waiting(now=NOW + 101 + 3600), "and an hour later it is old news")

    def test_hermes_is_kept_from_closing_the_browser_while_the_person_is_in_it(self):
        # Stand-ins for the two parts of Hermes that decide when an idle browser is closed.
        seen = []
        theirs = types.ModuleType("browser.session")
        theirs._cleanup_lock = __import__("threading").Lock()
        theirs._session_last_activity = {"chat-1": 0.0, "chat-2": 0.0}
        life = types.ModuleType("browser.session_lifecycle")
        life.update_session_activity = seen.append
        top = types.ModuleType("browser")
        top.session, top.session_lifecycle = theirs, life
        was = {k: sys.modules.get(k) for k in ("browser", "browser.session", "browser.session_lifecycle")}
        sys.modules.update({"browser": top, "browser.session": theirs, "browser.session_lifecycle": life})
        try:
            self.assertIsNone(B.hold("browser_exec", now=NOW))
            self.assertEqual(seen, [], "nobody has taken it: Hermes's own clock is left alone")
            token = B.take({}, now=NOW)["token"]
            self.assertEqual(sorted(seen), ["chat-1", "chat-2"], "taken: every browser Hermes has open stays open")
            del seen[:]
            for at in range(1, 9):  # the view asks several times a second; Hermes is told now and then
                B.renew(token, now=NOW + at)
            self.assertEqual(seen, [])
            B.renew(token, now=NOW + 12)
            self.assertEqual(len(seen), 2)
            del seen[:]
            B.give({"token": token}, now=NOW + 13)
            self.assertEqual(len(seen), 2, "handed back: Hermes has its usual while to carry on")
            del seen[:]
            B.give({}, now=NOW + 14)
            self.assertEqual(seen, [], "nothing was held, so nothing is kept open")
        finally:
            for k, v in was.items():
                if v is None:
                    sys.modules.pop(k, None)
                else:
                    sys.modules[k] = v
        # A Hermes that keeps this elsewhere: the view still works.
        self.assertEqual(B.take({}, now=NOW + 50)["control"], "you")

    def test_taking_it_again_makes_the_old_key_useless(self):
        first = B.take({}, now=NOW)["token"]
        second = B.take({}, now=NOW + 1)["token"]
        self.assertNotEqual(first, second)
        with self.assertRaises(B.Wrong):
            B.renew(first, now=NOW + 2)
        B.renew(second, now=NOW + 2)

    def test_hermes_keeps_its_hands_off_while_the_person_has_it(self):
        self.assertIsNone(B.hold("browser_exec", now=NOW), "nobody has taken it: Hermes carries on")
        B.take({}, now=NOW)
        for tool in ("browser_exec", "browser_cdp", "browser_dialog", "browser_vault"):
            told = B.hold(tool, now=NOW + 1)
            self.assertEqual(told["action"], "block")
            self.assertIn("the person is using the browser themselves", told["message"])
            self.assertIn("nothing was done to the page", told["message"], "said as fact, so it holds whatever the model does")
        for tool in ("terminal", "read_file", "phone_notify", "web_search"):
            self.assertIsNone(B.hold(tool, now=NOW + 1), "only the browser waits")
        self.assertIsNone(B.hold("browser_exec", now=NOW + B.LEASE + 1), "and only while it is held")

    def test_what_hermes_last_did_there_is_remembered_in_plain_words(self):
        B.hold("browser_exec", args={"code": "page.goto('https://jobs.example.com/apply?name=Sam')"}, session_id="s1",
               now=NOW)
        seen = B.doing(now=NOW + 5)
        self.assertEqual(seen["session"], "s1")
        self.assertEqual(seen["seconds_ago"], 5)
        self.assertNotIn("Sam", json.dumps(seen), "what it typed or opened is not passed on, only that it was working")
        self.assertIsNone(B.doing(now=NOW + 3600), "an hour on, that is old news")

    def test_the_browsers_hermes_drives_and_nothing_else(self):
        home = pathlib.Path(tempfile.mkdtemp())
        (home / "config.yaml").write_text("browser:\n  use_real_profile: false\n", "utf-8")
        self.assertEqual(B.doors(home), [], "nothing running")
        # Set to use the person's own browser, Hermes runs a copy of their profile in its own folder.
        copy = home / "browser-profile" / "chrome"
        copy.mkdir(parents=True)
        (copy / "DevToolsActivePort").write_text("51234\n/devtools/browser/copy\n", "utf-8")
        self.assertEqual(B.doors(home), [(51234, "/devtools/browser/copy")])
        # Pointed at a Chrome on this computer, that one comes first, by the door it names itself.
        (home / "config.yaml").write_text("browser:\n  cdp_url: http://127.0.0.1:9222\n", "utf-8")
        real_ask = B._ask
        B._ask = lambda port, what, timeout=4.0: (
            {"webSocketDebuggerUrl": "ws://127.0.0.1:9222/devtools/browser/real"} if port == 9222 else {})
        try:
            self.assertEqual(B.doors(home)[0], (9222, "/devtools/browser/real"))
            (home / "config.yaml").write_text("browser:\n  cdp_url: http://203.0.113.9:9222\n", "utf-8")
            self.assertNotIn(9222, [p for p, _ in B.doors(home)], "a browser elsewhere is never reached")
        finally:
            B._ask = real_ask
        shutil.rmtree(home, ignore_errors=True)

    def test_it_looks_where_hermes_keeps_its_browsers_and_nowhere_else(self):
        home = pathlib.Path(tempfile.mkdtemp())

        def note(place, port, age):
            place.mkdir(parents=True)
            (place / "DevToolsActivePort").write_text(f"{port}\n/devtools/browser/{port}\n", "utf-8")
            os.utime(place / "DevToolsActivePort", (NOW - age, NOW - age))
        # With nothing named, Hermes starts a fresh browser per chat in a throwaway profile under its own cache.
        note(home / "cache" / "browser" / "chromium" / "0123456789abcdef-101-5", 41001, age=300)
        note(home / "cache" / "browser" / "chromium" / "fedcba9876543210-101-5", 41002, age=20)
        (home / "cache" / "browser" / "chromium" / "empty-one").mkdir()
        note(home / "somewhere-else" / "profile", 41009, age=1)
        self.assertEqual([p for p, _ in B.doors(home)], [41002, 41001], "the newest first, and only Hermes's own")
        # A profile named in the config is shared by every chat. A relative name is inside Hermes's own folder.
        (home / "config.yaml").write_text("browser:\n  headed: true\n  user_data_dir: pin\n", "utf-8")
        note(home / "pin", 41003, age=5)
        self.assertEqual(B.profile(home), home / "pin")
        self.assertIn(41003, [p for p, _ in B.doors(home)])
        self.assertEqual(B.status({}, home=home)["tabs"], [], "notes left by browsers that are gone show nothing")
        shutil.rmtree(home, ignore_errors=True)

    def test_the_mark_hermes_puts_on_its_tab_is_not_part_of_the_title(self):
        self.assertEqual(B._title({"title": "\U0001F434 Sign in"}), "Sign in")
        self.assertEqual(B._title({"title": "Horses \U0001F434"}), "Horses \U0001F434")
        self.assertEqual(B._title({}), "")
        self.assertEqual(len(B._title({"title": "x" * 500})), 120)

    def test_a_proxy_set_for_the_system_is_never_asked(self):
        was = {k: os.environ.get(k) for k in ("http_proxy", "HTTP_PROXY")}
        os.environ["http_proxy"] = os.environ["HTTP_PROXY"] = "http://proxy.invalid:9"
        try:
            import urllib.request
            self.assertTrue(urllib.request.getproxies().get("http"), "the system has a proxy set")
            carried = [h for h in B._direct.handlers if getattr(h, "proxies", None)]
            self.assertEqual(carried, [], "the browser's door is on this computer and is reached directly")
        finally:
            for k, v in was.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v

    def test_a_page_is_named_by_its_site_and_nothing_else(self):
        self.assertEqual(B.site("https://jobs.example.com/apply?name=Sam&ssn=123"), "jobs.example.com")
        self.assertEqual(B.site("https://sam:secret@jobs.example.com/x"), "jobs.example.com")
        self.assertEqual(B.site("about:blank"), "")
        self.assertEqual(B.site("data:text/html,private"), "")


def chrome():
    import glob
    found = sorted(glob.glob(os.path.expanduser(
        "~/.hermes/tools/chromium-*/chrome-*/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")))[-1:]
    found += [shutil.which(n) for n in ("chromium", "chromium-browser", "google-chrome")]
    if os.environ.get("CI"):
        found.append("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    return next((f for f in found if f and os.path.exists(f)), None)


# Laid out in shares of the window, so a tap at a share of the picture lands on it whatever size the window is.
PAGE = ("data:text/html,<title>Form</title><body style='margin:0'>"
        "<button id=b style='position:absolute;left:0;top:0;width:50vw;height:30vh' "
        "onclick=\"document.title='Pressed'\">Press</button>"
        "<input id=i style='position:absolute;left:0;top:40vh;width:50vw;height:30vh'>"
        "<div style='height:4000px'></div>")


@unittest.skipUnless(chrome(), "no Chrome to start")
class AgainstARealBrowser(unittest.TestCase):
    def setUp(self):
        B.reset()
        self.root = pathlib.Path(tempfile.mkdtemp(prefix="hermsight-view-")).resolve()
        self.home = self.root / "hermes"
        # Where Hermes puts a chat's browser when its config names no profile, which is how it comes.
        self.profile = self.home / "cache" / "browser" / "chromium" / "0123456789abcdef-1-1"
        self.profile.mkdir(parents=True)
        (self.home / "config.yaml").write_text("browser:\n  headed: true\n", "utf-8")
        loose = ["--no-sandbox"] if os.environ.get("CI") and sys.platform.startswith("linux") else []
        self.browser = subprocess.Popen(
            [chrome(), "--headless=new", "--remote-debugging-port=0", f"--user-data-dir={self.profile}", "--no-first-run",
             "--no-default-browser-check", "--disable-gpu", "--window-size=800,600", *loose, "about:blank"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        end = time.time() + 60
        while T.endpoint(self.profile) is None and time.time() < end and self.browser.poll() is None:
            time.sleep(0.2)
        if T.endpoint(self.profile) is None:
            self.browser.terminate()
            shutil.rmtree(self.root, ignore_errors=True)
            self.skipTest("the test's browser didn't start on this machine")
        self.mine = None
        for _ in range(6):
            try:
                self.mine = T.Browser(*T.endpoint(self.profile))
                break
            except OSError:
                time.sleep(1)
        if self.mine is None:
            self.browser.terminate()
            self.skipTest("the test's browser didn't answer on this machine")
        self.target = self.mine.call("Target.createTarget", url=PAGE)["targetId"]
        self.tab = f"{T.endpoint(self.profile)[0]}:{self.target}"
        # Until the page is there, not for a guessed while: a busy machine takes longer to load it.
        end = time.time() + 30
        while time.time() < end and "Form" not in self.titles():
            time.sleep(0.2)

    def titles(self):
        try:
            return [p.get("title") for p in self.mine.pages()]
        except OSError:
            return []

    def tearDown(self):
        B.reset()
        if self.mine:
            self.mine.close()
        if self.browser.poll() is None:
            self.browser.terminate()
        shutil.rmtree(self.root, ignore_errors=True)

    def title(self):
        return next(p["title"] for p in self.mine.pages() if p["id"] == self.target)

    def wait(self, what, ok, seconds=10):
        end = time.time() + seconds
        while not ok() and time.time() < end:
            time.sleep(0.2)
        self.assertTrue(ok(), what)

    def test_looking_taking_typing_and_handing_back(self):
        # Looking is always allowed, and says who has it.
        s = B.status({}, home=self.home)
        self.assertTrue(s["open"])
        self.assertEqual(s["control"], "hermes")
        mine = next(t for t in s["tabs"] if t["id"] == self.tab)
        self.assertEqual(mine["title"], "Form")
        self.assertNotIn("url", mine, "a tab is listed by its title and site, never its whole address")
        f = B.frame({"tab": self.tab, "width": 400}, home=self.home)
        jpeg = base64.b64decode(f["jpeg"])
        self.assertEqual(jpeg[:2], b"\xff\xd8", "a picture of the page")
        self.assertGreater(len(jpeg), 500)
        self.assertLessEqual(f["width"], 400)
        self.assertGreaterEqual(f["view_width"], f["width"], "the page's own size, so a swipe can be turned into a scroll")
        self.assertIsNone(f["idle_left"], "nobody has taken it")
        self.assertEqual(f["tab"], self.tab)

        # Touching is not, until it has been taken.
        with self.assertRaises(B.Wrong):
            B.act({"do": "tap", "x": 0.25, "y": 0.1, "tab": self.tab}, home=self.home)
        self.assertEqual(self.title(), "Form")
        token = B.take({}, home=self.home)["token"]
        self.assertEqual(B.status({}, home=self.home)["control"], "you")
        self.assertEqual(B.hold("browser_exec")["action"], "block", "Hermes waits from this moment")

        # A tap lands where the finger was, as a share of the picture.
        B.act({"token": token, "do": "tap", "x": 0.25, "y": 0.15, "tab": self.tab}, home=self.home)
        self.wait("the button under the tap was pressed", lambda: self.title() == "Pressed")

        # Typing goes into whatever was tapped.
        B.act({"token": token, "do": "tap", "x": 0.25, "y": 0.55, "tab": self.tab}, home=self.home)
        B.act({"token": token, "do": "text", "text": "482913", "tab": self.tab}, home=self.home)
        sid = self.mine.call("Target.attachToTarget", targetId=self.target, flatten=True)["sessionId"]

        def typed():
            self.mine.n += 1
            self.mine._send(1, json.dumps({"id": self.mine.n, "sessionId": sid, "method": "Runtime.evaluate",
                                           "params": {"expression": "document.getElementById('i').value"}}).encode())
            while True:
                m = json.loads(self.mine._read())
                if m.get("id") == self.mine.n:
                    return (m.get("result") or {}).get("result", {}).get("value")
        self.wait("what was typed is in the field", lambda: typed() == "482913")
        B.act({"token": token, "do": "key", "key": "Backspace", "tab": self.tab}, home=self.home)
        self.wait("a key press works too", lambda: typed() == "48291")
        B.act({"token": token, "do": "scroll", "x": 0.5, "y": 0.5, "dy": 600, "tab": self.tab}, home=self.home)

        # Handing it back, Hermes may go on, and the old key opens nothing.
        self.assertEqual(B.give({"token": token}, home=self.home)["control"], "hermes")
        self.assertIsNone(B.hold("browser_exec"))
        with self.assertRaises(B.Wrong):
            B.act({"token": token, "do": "tap", "x": 0.25, "y": 0.15, "tab": self.tab}, home=self.home)

    def test_a_tap_says_whether_it_landed_in_a_field_and_which_kind(self):
        """Every press used to raise the code keypad on the phone, because nothing said what had been pressed."""
        page = ("data:text/html,<title>Fields</title><style>*{position:absolute;margin:0;height:9vh;width:40vw;left:0}"
                "body{height:100vh;width:100vw}</style><body>"
                "<button style='top:0' onmousedown='event.preventDefault()'>Verification code menu</button>"
                "<input style='top:10vh' autocomplete='one-time-code' maxlength=6 value='private'>"
                "<input style='top:20vh' type=password><input style='top:30vh' type=checkbox>"
                "<button style='top:40vh' onclick='setTimeout(()=>s.focus(),60)'>Search</button>"
                "<input id=s style='top:50vh' type=search placeholder='Search'>"
                "<div style='top:60vh' id=h></div><a style='top:70vh' href='about:blank'>Leave</a>"
                "<script>h.attachShadow({mode:'open'}).innerHTML="
                "'<input name=inner style=\"width:40vw;height:9vh;margin:0;border:0;padding:0\">'</script>")
        target = self.mine.call("Target.createTarget", url=page)["targetId"]
        tab = f"{T.endpoint(self.profile)[0]}:{target}"
        self.wait("the page has loaded", lambda: "Fields" in self.titles(), seconds=30)
        token = B.take({}, home=self.home)["token"]

        def tap(row):
            return B.act({"token": token, "do": "tap", "x": 0.2, "y": row / 10 + 0.045, "tab": tab}, home=self.home)["focus"]
        self.assertIsNone(tap(0), "a button")
        code = tap(1)
        self.assertEqual((code["autocomplete"], code["maxlength"]), ("one-time-code", 6))
        self.assertNotIn("private", json.dumps(code), "never what is written in the field")
        self.assertIsNone(tap(0), "a button that leaves the focus where it was is still a button")
        self.assertEqual(tap(2)["type"], "password")
        self.assertIsNone(tap(3), "a checkbox")
        self.assertEqual(tap(4)["type"], "search", "a button that opens a field")
        self.assertEqual(tap(6)["name"], "inner", "a field inside a component")
        self.assertIsNone(tap(9), "the empty page")
        self.assertIsNone(tap(7), "a link that leaves the page")

    @staticmethod
    def box_is_drawn(port):
        for t in B._ask(port, "list") or []:
            if t.get("type") == "iframe" and str(t.get("url", "")).endswith("/box"):
                box = B.Page(port, str(t["id"]), timeout=2.0)
                try:
                    got = box.call("Runtime.evaluate", returnByValue=True, awaitPromise=True, expression=(
                        "document.readyState === 'complete' && !!document.querySelector('input') && new Promise(r => "
                        "requestAnimationFrame(() => requestAnimationFrame(() => r(true))))"))
                    return (got.get("result") or {}).get("value") is True
                finally:
                    box.close()
        return False

    def test_a_field_in_another_sites_box_is_found(self):
        import http.server
        import threading

        class Site(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                port = self.server.server_address[1]
                body = ("<style>*{position:absolute;margin:0;left:0;width:200px;height:50px}</style><button style='top:0'>"
                        "Go</button><input style='top:60px' name=account>" if self.path == "/box" else
                        "<title>Outer</title><body style='margin:0'><iframe style='position:absolute;border:0;left:40px;"
                        f"top:100px;width:300px;height:200px' src='http://localhost:{port}/box'></iframe>").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass
        site = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
        threading.Thread(target=site.serve_forever, daemon=True).start()
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)
        target = self.mine.call("Target.createTarget", url=f"http://127.0.0.1:{site.server_address[1]}/")["targetId"]
        tab = f"{T.endpoint(self.profile)[0]}:{target}"
        self.wait("the page has loaded", lambda: "Outer" in self.titles(), seconds=30)
        self.wait("the box inside it has loaded", lambda: self.box_is_drawn(T.endpoint(self.profile)[0]), seconds=30)
        time.sleep(1)
        token = B.take({}, home=self.home)["token"]
        f = B.frame({"tab": tab, "width": 400}, home=self.home)

        def tap(y):
            return B.act({"token": token, "do": "tap", "x": 100 / f["view_width"], "y": y / f["view_height"], "tab": tab},
                         home=self.home)["focus"]
        self.assertEqual((tap(185) or {}).get("name"), "account")
        self.assertIsNone(tap(120), "a button in the same box")

    def test_tabs_can_be_switched_and_closed_and_a_bad_request_is_refused(self):
        target = self.mine.call("Target.createTarget", url="data:text/html,<title>Second</title>two")["targetId"]
        other = f"{T.endpoint(self.profile)[0]}:{target}"
        self.wait("the second page has loaded", lambda: "Second" in self.titles(), seconds=30)
        token = B.take({}, home=self.home)["token"]
        self.assertIn("Second", [t["title"] for t in B.status({}, home=self.home)["tabs"]])
        self.assertEqual(B.frame({"tab": other}, home=self.home)["title"], "Second")
        B.act({"token": token, "do": "close", "tab": other}, home=self.home)
        self.wait("the closed tab is gone", lambda: target not in [p["id"] for p in self.mine.pages()])
        # A tab is only ever one the plugin itself listed. A made-up door is not knocked on.
        with self.assertRaises(B.Wrong):
            B.frame({"tab": f"9:{self.target}"}, home=self.home)
        for bad in ({"do": "tap", "x": 2, "y": 0.5}, {"do": "dance"}, {"do": "text", "text": "x" * 5000},
                    {"do": "key", "key": "F13"}, {"do": "tap", "x": 0.5, "y": 0.5, "tab": "no-such-tab"}):
            with self.assertRaises(B.Wrong, msg=str(bad)):
                B.act({"token": token, "tab": self.tab, **bad}, home=self.home)

    def test_a_note_left_by_a_browser_that_is_gone_opens_nothing(self):
        port = T.endpoint(self.profile)[0]
        stale = self.home / "cache" / "browser" / "chromium" / "aaaaaaaaaaaaaaaa-2-2"
        stale.mkdir()
        # Its port has since been handed to something else: here, the test's own browser.
        (stale / "DevToolsActivePort").write_text(f"{port}\n/devtools/browser/not-this-one\n", "utf-8")
        ids = [t["id"] for t in B.status({}, home=self.home)["tabs"]]
        self.assertEqual(len(ids), len(set(ids)), "what answers there is not the browser that wrote the note")
        self.assertIn(self.tab, ids)

    def test_with_no_browser_it_says_so(self):
        self.browser.terminate()
        self.browser.wait(20)
        (self.profile / "DevToolsActivePort").unlink(missing_ok=True)
        s = B.status({}, home=self.home)
        self.assertFalse(s["open"])
        self.assertEqual(s["tabs"], [])
        with self.assertRaises(B.Wrong) as ex:
            B.frame({}, home=self.home)
        self.assertIn("isn’t open", str(ex.exception))


unittest.main()
