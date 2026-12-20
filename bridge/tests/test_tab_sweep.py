"""The tab sweep closes what Hermes's browser no longer needs and nothing else. First the decisions, with made-up
tabs; then the whole thing against a real browser started for the test in a throwaway profile, with a stand-in for
the browser helper. Never a browser anyone uses."""
import glob
import json
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timezone

sys.path.insert(0, str(pathlib.Path(__file__).parents[1] / "extras"))
import tab_sweep as T  # noqa: E402

HOUR = 3600
NOW = 1_800_000_000.0


def page(i, url="https://jobs.example.com/apply", attached=False):
    return {"id": i, "url": url, "attached": attached}


def old(*ids, by=2 * HOUR, url="https://jobs.example.com/apply"):
    return {i: {"first": NOW - by, "url": url, "changed": NOW - by} for i in ids}


class Decisions(unittest.TestCase):
    def closed(self, plan):
        return [a["tab"] for a in plan if a["do"] == "close"]

    def test_a_helper_that_went_quiet_loses_its_tab_and_is_stopped(self):
        pages = [page("a"), page("b", attached=True), page("c", attached=True)]
        helpers = [{"pid": 11, "name": "rivian", "tab": "b", "last": NOW - 5 * HOUR},
                   {"pid": 12, "name": "sodexo", "tab": "c", "last": NOW - 60}]
        plan = T.decide(pages, helpers, old("a", by=60), NOW, waiting=False)
        self.assertEqual(self.closed(plan), ["b"])
        self.assertEqual([a["pid"] for a in plan if a["do"] == "stop"], [11])
        self.assertIn("nothing for 5 h", plan[0]["why"])

    def test_a_helper_still_at_work_keeps_its_tab_however_old_the_page(self):
        pages = [page("a"), page("b", attached=True)]
        helpers = [{"pid": 12, "name": "long-form", "tab": "b", "last": NOW - 120}]
        self.assertEqual(T.decide(pages, helpers, old("a", "b", by=9 * HOUR), NOW, waiting=False)[0]["tab"], "a")
        self.assertNotIn("b", self.closed(T.decide(pages, helpers, old("a", "b", by=9 * HOUR), NOW, waiting=False)))

    def test_a_blank_tab_goes_after_ten_minutes_unless_something_holds_it(self):
        pages = [page("a"), page("b", url="about:blank"), page("c", url="about:blank", attached=True),
                 page("d", url="about:blank")]
        seen = {**old("a", by=60), **old("b", "c", by=660, url="about:blank"), **old("d", by=300, url="about:blank")}
        self.assertEqual(self.closed(T.decide(pages, [], seen, NOW, waiting=False)), ["b"])

    def test_what_cannot_be_accounted_for_is_left_alone(self):
        # Attached by something that isn't a known helper, or a helper whose last activity can't be read.
        pages = [page("a"), page("b", attached=True), page("c", attached=True)]
        helpers = [{"pid": 13, "name": "unknown", "tab": "c", "last": None}]
        self.assertEqual(T.decide(pages, helpers, old("a", by=60) | old("b", "c", by=9 * HOUR), NOW, waiting=False), [])

    def test_nothing_idle_is_closed_while_hermes_waits_on_the_person(self):
        pages = [page("a"), page("b"), page("c", attached=True), page("d", url="about:blank")]
        helpers = [{"pid": 11, "name": "sodexo", "tab": "c", "last": NOW - 3 * HOUR}]
        seen = old("a", "b", "c", by=3 * HOUR) | old("d", by=3 * HOUR, url="about:blank")
        plan = T.decide(pages, helpers, seen, NOW, waiting=True)
        self.assertEqual(self.closed(plan), ["d"])  # a blank tab is nobody's answer
        self.assertFalse([a for a in plan if a["do"] == "stop"])

    def test_the_last_tab_always_stays(self):
        pages = [page("a"), page("b"), page("c", url="about:blank")]
        seen = old("a", "b", by=5 * HOUR) | old("c", by=5 * HOUR, url="about:blank")
        plan = T.decide(pages, [], seen, NOW, waiting=False)
        self.assertEqual(len(self.closed(plan)), 2)
        one = [page("a", attached=True)]
        quiet = [{"pid": 11, "name": "only", "tab": "a", "last": NOW - 9 * HOUR}]
        self.assertEqual(T.decide(one, quiet, old("a", by=9 * HOUR), NOW, waiting=False), [])

    def test_a_tab_caught_between_two_pages_is_not_an_old_blank_tab(self):
        # While a page loads, the browser can report the tab as blank for a moment. A tab open for an hour and
        # seen like that has been blank for no time at all. It is counted blank from when it went blank.
        pages = [page("a"), page("b", url="about:blank")]
        seen = T.remember(pages, {**old("a", by=60), **old("b", by=HOUR - 60)}, NOW)
        self.assertEqual(self.closed(T.decide(pages, [], seen, NOW, waiting=False)), [])
        later = NOW + 11 * 60
        seen = T.remember(pages, seen, later)
        plan = T.decide(pages, [], seen, later, waiting=False)
        self.assertEqual(self.closed(plan), ["b"], "still blank eleven minutes on, it goes")
        self.assertIn("blank for 11 min", plan[0]["why"])

    def test_a_tab_that_moved_on_is_not_idle(self):
        seen = old("a", "b", by=5 * HOUR)
        seen = T.remember([page("a"), page("b", url="https://jobs.example.com/step-2")], seen, NOW)
        self.assertEqual(seen["b"]["changed"], NOW)
        self.assertEqual(self.closed(T.decide([page("a"), page("b", url="https://jobs.example.com/step-2")], [], seen,
                                              NOW, waiting=False)), ["a"])
        self.assertNotIn("gone", T.remember([page("a")], {"gone": {}}, NOW))

    def test_waiting_is_read_from_what_hermes_asked(self):
        home = pathlib.Path(tempfile.mkdtemp())
        (home / "hermsight").mkdir()
        log = home / "hermsight" / "inbox.jsonl"

        def at(seconds_ago, **e):
            return json.dumps({"ts": datetime.fromtimestamp(NOW - seconds_ago, timezone.utc).isoformat(), **e})
        log.write_text(at(9000, kind="question") + "\n" + at(300, kind="done") + "\n", "utf-8")
        self.assertFalse(T.waiting_on_the_person(home, NOW))
        log.write_text(at(9000, kind="done") + "\n" + at(1800, kind="note", ask=True) + "\n" + at(60, kind="cron") + "\n", "utf-8")
        self.assertTrue(T.waiting_on_the_person(home, NOW))
        self.assertFalse(T.waiting_on_the_person(pathlib.Path(tempfile.mkdtemp()), NOW))

    def test_the_log_names_the_site_and_nothing_typed_into_it(self):
        self.assertEqual(T.where_it_was("https://jobs.example.com/apply?name=Sam&ssn=123"), "jobs.example.com")
        self.assertEqual(T.where_it_was("https://sam:secret@jobs.example.com/x"), "jobs.example.com")
        self.assertEqual(T.where_it_was("about:blank"), "a blank page")
        self.assertEqual(T.where_it_was("data:text/html,private"), "a page of the browser’s own (data)")

    def test_the_profile_folder_is_the_one_hermes_names(self):
        home = pathlib.Path(tempfile.mkdtemp())
        self.assertEqual(T.profile_folder(home), home / "agent-browser-profile")
        (home / "config.yaml").write_text("model:\n  user_data_dir: /wrong\nbrowser:\n  headed: true\n  user_data_dir: /tmp/own-profile\n", "utf-8")
        self.assertEqual(T.profile_folder(home), pathlib.Path("/tmp/own-profile"))


def chrome():
    named = os.environ.get("CHROME")
    found = [named] if named else []
    found += sorted(glob.glob(os.path.expanduser(
        "~/.hermes/tools/chromium-*/chrome-*/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")))[-1:]
    found += [shutil.which(n) for n in ("chromium", "chromium-browser", "google-chrome")]
    if os.environ.get("CI"):  # a test machine's own Chrome. Never looked for on a person's computer.
        found.append("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    return next((f for f in found if f and os.path.exists(f)), None)


HELPER = r'''
import json, os, socket, sys, time
run, tmp = os.environ["BH_RUNTIME_DIR"], os.environ["BH_TMP_DIR"]
open(os.path.join(tmp, "bu.log"), "w").write("started\n")
os.utime(os.path.join(tmp, "bu.log"), (time.time() - 7200, time.time() - 7200))
s = socket.socket(socket.AF_UNIX); s.bind(os.path.join(run, "bu.sock")); s.listen(4)
while True:
    c, _ = s.accept()
    c.recv(4096)
    c.sendall((json.dumps({"targetId": os.environ["FAKE_TAB"], "url": "", "title": ""}) + "\n").encode())
    c.close()
'''


@unittest.skipUnless(chrome(), "no Chrome to start")
class AgainstARealBrowser(unittest.TestCase):
    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp(prefix="hermsight-tabs-")).resolve()
        self.home = self.root / "hermes"
        self.profile = self.root / "profile"
        (self.home / "hermsight").mkdir(parents=True)
        (self.home / "config.yaml").write_text(f"browser:\n  headed: true\n  user_data_dir: {self.profile}\n", "utf-8")
        # A test machine runs without the rights Chrome's own sandbox needs. The pages here are the test's own.
        loose = ["--no-sandbox"] if os.environ.get("CI") and sys.platform.startswith("linux") else []
        self.browser = subprocess.Popen(
            [chrome(), "--headless=new", "--remote-debugging-port=0", f"--user-data-dir={self.profile}", "--no-first-run",
             "--no-default-browser-check", "--disable-gpu", *loose, "about:blank"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.kids = [self.browser]
        self.b = None
        end = time.time() + 60
        while T.endpoint(self.profile) is None and time.time() < end and self.browser.poll() is None:
            time.sleep(0.2)
        if T.endpoint(self.profile) is None:
            self.browser.terminate()
            shutil.rmtree(self.root, ignore_errors=True)
            # Not the sweep's doing. The rules themselves are tested above without a browser.
            self.skipTest("the test's browser didn't start on this machine")
        self.b = self.connect()
        self.said = []

    def connect(self):
        """A browser on a busy test machine can take longer than the sweep's five seconds to answer. The sweep
        itself gives up and says so; a test that is about what it does next waits a little longer."""
        for _ in range(6):
            try:
                return T.Browser(*T.endpoint(self.profile))
            except OSError:
                time.sleep(1)
        for k in self.kids:
            k.terminate()
        shutil.rmtree(self.root, ignore_errors=True)
        self.skipTest("the test's browser didn't answer on this machine")

    def tearDown(self):
        if self.b:
            self.b.close()
        for k in self.kids:
            if k.poll() is None:
                k.terminate()
        shutil.rmtree(self.root, ignore_errors=True)

    def open(self, url):
        return self.b.call("Target.createTarget", url=url)["targetId"]

    def tabs(self):
        return {p["id"]: p for p in self.b.pages()}

    def left(self, expected, why=""):
        """The browser closes a tab a moment after it is asked to, so the list is given a few seconds to settle."""
        end = time.time() + 5
        while set(self.tabs()) != set(expected) and time.time() < end:
            time.sleep(0.2)
        self.assertEqual(set(self.tabs()), set(expected), why + "\n" + "\n".join(self.said[-6:]))

    def let_go(self, tab):
        """The browser drops a closed connection's hold on a tab a moment after the connection closes. A sweep run
        inside that moment rightly leaves the tab alone, so wait until the hold is gone."""
        end = time.time() + 20
        while self.tabs()[tab]["attached"]:
            self.assertLess(time.time(), end, "the browser never let go of the tab")
            time.sleep(0.2)

    def sweep(self, minutes, **kw):
        return T.sweep(self.home, now=self.t0 + minutes * 60, say=self.said.append, **kw)

    def helper(self, tab):
        """A stand-in for a browser helper: it shows up in the process list attached to this browser, answers
        "which tab are you on?", and last wrote to its log two hours ago."""
        d = self.root / "helper"
        d.mkdir()
        (d / "fake.py").write_text(HELPER, "utf-8")
        port = T.endpoint(self.profile)[0]
        env = {**os.environ, "BU_NAME": "rivian3", "BU_CDP_WS": f"ws://127.0.0.1:{port}/devtools/browser/x",
               "BH_RUNTIME_DIR": str(d), "BH_TMP_DIR": str(d), "FAKE_TAB": tab}
        p = subprocess.Popen([sys.executable, str(d / "fake.py"), T.MARK], env=env)
        self.kids.append(p)
        end = time.time() + 10
        while not (d / "bu.sock").exists() and time.time() < end:
            time.sleep(0.1)
        return p

    def test_the_whole_thing(self):
        self.t0 = time.time()
        first = next(iter(self.tabs()))  # the blank tab the browser opened with
        work = self.open("data:text/html,<title>Application</title>step 1")
        held = self.open("data:text/html,<title>Form</title>half filled")
        owned = self.open("data:text/html,<title>Listing</title>a job")
        spare = self.open("data:text/html,<title>Search</title>results")
        # Something else holds one tab: a second connection attached to it, as Hermes's own supervisor would be.
        other = T.Browser(*T.endpoint(self.profile))
        other.call("Target.attachToTarget", targetId=held, flatten=True)
        helper = self.helper(owned)

        found = T.helpers(T.endpoint(self.profile)[0])
        self.assertEqual([(h["name"], h["tab"]) for h in found], [("rivian3", owned)], "the helper is found and asked")
        self.assertLess(found[0]["last"], time.time() - 7000, "and its last activity is read from its log")

        # First look: nothing has been seen before, so only the helper that went quiet two hours ago is dealt with.
        dry = self.sweep(0, dry=True)
        self.assertEqual([a["do"] for a in dry], ["close", "stop"])
        self.assertIn(owned, self.tabs(), "a dry run closes nothing")
        self.assertIsNone(helper.poll())
        self.sweep(0)
        self.left({first, work, held, spare}, "the quiet helper’s tab is closed")
        helper.wait(timeout=10)
        self.assertEqual(helper.returncode, -signal.SIGTERM, "and the helper is stopped")

        # Eleven minutes on: the blank tab goes. The rest are neither blank nor old enough.
        self.sweep(11)
        self.left({work, held, spare}, "the blank tab is closed")

        # An hour on, with Hermes waiting for an answer: nothing is closed for being idle.
        ask = {"ts": datetime.fromtimestamp(self.t0 + 60 * 60, timezone.utc).isoformat(), "kind": "note", "ask": True}
        (self.home / "hermsight" / "inbox.jsonl").write_text(json.dumps(ask) + "\n", "utf-8")
        self.assertEqual(self.sweep(61), [])
        self.left({work, held, spare})

        # One tab moves on; then the wait is over. The idle ones go, the one that moved and the one that is held stay.
        self.b.call("Target.attachToTarget", targetId=spare, flatten=True)
        sid = self.b.call("Target.attachToTarget", targetId=spare, flatten=True)["sessionId"]
        self.b._send(1, json.dumps({"id": 9001, "sessionId": sid, "method": "Page.navigate",
                                    "params": {"url": "data:text/html,<title>Search</title>page 2"}}).encode())
        end = time.time() + 20
        while "page%202" not in self.tabs()[spare]["url"] and "page 2" not in self.tabs()[spare]["url"]:
            self.assertLess(time.time(), end, "the tab never reached its second page: " + self.tabs()[spare]["url"])
            time.sleep(0.2)
        self.b.close()
        self.b = self.connect()  # a fresh connection, so nothing of ours is attached to it
        self.let_go(spare)
        self.sweep(62)  # notes that the tab changed
        (self.home / "hermsight" / "inbox.jsonl").unlink()
        self.sweep(70)
        self.left({held, spare}, "idle and unheld is closed; held, or changed lately, stays")

        # Much later everything unheld is idle, and one tab still stays: the held one.
        self.sweep(200)
        self.left({held})
        other.close()
        self.b.close()
        self.b = self.connect()
        self.let_go(held)
        self.sweep(400)
        time.sleep(1)
        self.left({held}, "the last tab is never closed")
        self.assertIsNone(self.browser.poll(), "and the browser is still running")

        log = (self.home / "logs" / "tab-sweep.log").read_text("utf-8")
        self.assertIn("closed a tab on a blank page: blank for 11 min with nothing using it", log)
        self.assertNotIn("Listing", log, "the log names the site, never the page’s address in full")
        self.assertIn("stopped the helper “rivian3”: nothing done for 2 h", log)
        self.assertIn("its helper “rivian3” has done nothing for 2 h", log)
        self.assertNotIn("would", log, "a dry run writes nothing")

    def test_a_browser_that_is_not_running_is_left_alone(self):
        gone = pathlib.Path(tempfile.mkdtemp())
        self.assertEqual(T.sweep(gone, say=self.said.append), [])
        self.assertIn("isn't running", self.said[-1])


if __name__ == "__main__":
    unittest.main()
