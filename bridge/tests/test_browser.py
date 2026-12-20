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

    def test_only_hermes_own_browser_never_the_persons(self):
        home = pathlib.Path(tempfile.mkdtemp())
        (home / "config.yaml").write_text("browser:\n  use_real_profile: true\n", "utf-8")
        with self.assertRaises(B.Wrong) as ex:
            B.door(home)
        self.assertIn("your own Chrome", str(ex.exception))
        (home / "config.yaml").write_text("browser:\n  use_real_profile: false\n", "utf-8")
        self.assertIsNone(B.door(home), "its own browser, and it isn't running")
        shutil.rmtree(home, ignore_errors=True)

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
        self.profile = self.root / "profile"
        self.home.mkdir()
        (self.home / "config.yaml").write_text(f"browser:\n  headed: true\n  user_data_dir: {self.profile}\n", "utf-8")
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
        self.tab = self.mine.call("Target.createTarget", url=PAGE)["targetId"]
        time.sleep(0.5)

    def tearDown(self):
        B.reset()
        if self.mine:
            self.mine.close()
        if self.browser.poll() is None:
            self.browser.terminate()
        shutil.rmtree(self.root, ignore_errors=True)

    def title(self):
        return next(p["title"] for p in self.mine.pages() if p["id"] == self.tab)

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
        sid = self.mine.call("Target.attachToTarget", targetId=self.tab, flatten=True)["sessionId"]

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

    def test_tabs_can_be_switched_and_closed_and_a_bad_request_is_refused(self):
        other = self.mine.call("Target.createTarget", url="data:text/html,<title>Second</title>two")["targetId"]
        time.sleep(0.4)
        token = B.take({}, home=self.home)["token"]
        self.assertIn("Second", [t["title"] for t in B.status({}, home=self.home)["tabs"]])
        self.assertEqual(B.frame({"tab": other}, home=self.home)["title"], "Second")
        B.act({"token": token, "do": "close", "tab": other}, home=self.home)
        self.wait("the closed tab is gone", lambda: other not in [p["id"] for p in self.mine.pages()])
        for bad in ({"do": "tap", "x": 2, "y": 0.5}, {"do": "dance"}, {"do": "text", "text": "x" * 5000},
                    {"do": "key", "key": "F13"}, {"do": "tap", "x": 0.5, "y": 0.5, "tab": "no-such-tab"}):
            with self.assertRaises(B.Wrong, msg=str(bad)):
                B.act({"token": token, "tab": self.tab, **bad}, home=self.home)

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
