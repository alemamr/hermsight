import json
import os
import pathlib
import sys
import tempfile
import types
import unittest
from unittest import mock

P = pathlib.Path(__file__).parents[1] / "hermsight-push"
pkg = types.ModuleType("hermsight_phone_test")
pkg.__path__ = [str(P)]
sys.modules["hermsight_phone_test"] = pkg
import hermsight_phone_test.delivery as D  # noqa: E402
import hermsight_phone_test.phone as F  # noqa: E402

BOARD = {"title": "Jobs", "summary": "ok", "widgets": [
    {"id": "t", "type": "table", "columns": [{"key": "c"}, {"key": "s", "kind": "status"}],
     "rows": [{"id": "a", "c": "A", "s": "Applied"}, {"id": "b", "c": "B", "s": "Offer"}]},
    {"id": "k", "type": "stats", "items": [{"label": "Price", "value": "$1,149"}]},
    {"id": "l", "type": "checklist", "items": [{"title": "x", "done": True}, "y"]}]}


class Phone(unittest.TestCase):
    def setUp(self):
        self.home = pathlib.Path(tempfile.mkdtemp())
        self.old = os.environ.get("HERMES_HOME")
        os.environ["HERMES_HOME"] = str(self.home)
        self.root = D.root()
        (self.root / "boards").mkdir()
        (self.root / "boards" / "jobs.json").write_text(json.dumps(BOARD), "utf-8")
        F._notes.clear()

    def tearDown(self):
        os.environ.pop("HERMES_HOME")
        if self.old:
            os.environ["HERMES_HOME"] = self.old

    def call(self, name, **a):
        work = next(w for n, w, _ in F.TOOLS if n == name)
        return json.loads(F._tool(work)(a, session_id="s1"))

    def test_says_which_scheduled_jobs_have_no_board(self):
        self.assertEqual(self.call("phone_overview")["scheduled_jobs_without_a_board"], [], "no jobs file yet")
        (self.home / "cron").mkdir()
        made = "Update ~/.hermes/hermsight/boards/orders.json from ~/.hermes/cron/output/abc/"
        (self.home / "cron" / "jobs.json").write_text(json.dumps({"jobs": [
            {"id": "abc", "name": "Orders", "schedule_display": "every 30m", "prompt": ""},
            {"id": "def", "name": "Brief", "schedule": {"kind": "cron", "display": "0 8 * * *"}, "prompt": "Sum up"},
            {"id": "off", "name": "Off", "enabled": False}, {"id": "p", "name": "Paused", "state": "paused"},
            {"id": "b", "name": "Board: Prices", "prompt": "…/boards/prices.json"}, "junk", {"name": "no id"}]}))
        got = self.call("phone_overview")["scheduled_jobs_without_a_board"]
        self.assertEqual(got, [
            {"id": "abc", "name": "Orders", "schedule": "every 30m", "results_folder": "~/.hermes/cron/output/abc/"},
            {"id": "def", "name": "Brief", "schedule": "0 8 * * *", "results_folder": "~/.hermes/cron/output/def/"}])
        # A job with a board made from it is no longer offered.
        jobs = json.loads((self.home / "cron" / "jobs.json").read_text())
        jobs["jobs"].append({"id": "b2", "name": "Board: Orders", "prompt": made})
        (self.home / "cron" / "jobs.json").write_text(json.dumps(jobs))
        self.assertEqual([j["id"] for j in self.call("phone_overview")["scheduled_jobs_without_a_board"]], ["def"])
        (self.home / "cron" / "jobs.json").write_text("{")
        self.assertEqual(self.call("phone_overview")["scheduled_jobs_without_a_board"], [])

    def test_goal(self):
        r = self.call("phone_save", kind="goal", title="Apply", board="jobs", metric="rows/t", target=50, period="week")
        self.assertEqual(r["saved"], "goal")
        o = self.call("phone_overview")
        self.assertEqual(o["goals"][0]["target"], 50)
        self.assertEqual(o["boards"][0]["can_be_counted"], {
            "rows/t": 2, "status/t/s/Applied": 1, "status/t/s/Offer": 1, "stat/Price": 1149, "done/l": 1})
        self.call("phone_save", kind="goal", id=r["id"], target=60)
        g = self.call("phone_overview")["goals"]
        self.assertEqual((len(g), g[0]["target"], g[0]["title"]), (1, 60, "Apply"))
        self.assertIn("error", self.call("phone_save", kind="goal", title="x", board="jobs", metric="nope", target=1))
        self.assertIn("error", self.call("phone_save", kind="goal", title="x", board="jobs", metric="rows/t", target="many"))
        self.assertIn("error", self.call("phone_save", kind="goal", title="x", board="../../etc", metric="rows/t", target=1))
        self.call("phone_remove", kind="goal", id=r["id"])
        self.assertEqual(self.call("phone_overview")["goals"], [])

    def test_newer_side_wins(self):
        r = self.call("phone_save", kind="playbook", title="Brief", steps=["Say hi to {{name}}"])
        mine = F.merged()["playbooks"][0]
        (self.root / "app.json").write_text(json.dumps({"playbooks": [
            {**mine, "title": "Renamed on the phone", "updatedAt": "2099-01-01T00:00:00Z"}]}), "utf-8")
        self.assertEqual(self.call("phone_overview")["playbooks"][0]["title"], "Renamed on the phone")
        (self.root / "app.json").write_text(json.dumps({"playbooks": [
            {**mine, "deleted": True, "updatedAt": "2099-01-01T00:00:00Z"}]}), "utf-8")
        self.assertEqual(self.call("phone_overview")["playbooks"], [])
        self.assertIn("error", self.call("phone_remove", kind="playbook", id=r["id"]))

    def test_alert(self):
        r = self.call("phone_save", kind="alert", board="jobs", when="equals", widget="t", field="s", value="Offer")
        self.assertEqual(r["saved"], "alert")
        a = F.merged()["rules"][0]
        self.assertEqual((a["kind"], a["boardTitle"], a["enabled"]), ("equals", "Jobs", True))
        self.call("phone_save", kind="alert", id=r["id"], enabled=False)
        self.assertFalse(F.merged()["rules"][0]["enabled"])
        self.assertIn("error", self.call("phone_save", kind="alert", board="jobs", when="below"))
        self.assertIn("error", self.call("phone_save", kind="alert", board="jobs", when="sometimes"))

    def test_notes(self):
        self.assertIn("error", self.call("phone_notify", title="Hi"))  # no phone yet
        (self.root / "devices" / "d.json").write_text(json.dumps({"id": "d", "ntfy": {"topic": "abcdefgh123"}}), "utf-8")
        if not D.devices():
            self.skipTest("device format")
        for _ in range(12):
            self.assertEqual(self.call("phone_notify", title="Hi", body="There"), {"sent": True})
        self.assertIn("error", self.call("phone_notify", title="Hi"))
        e = json.loads((self.root / "inbox.jsonl").read_text("utf-8").splitlines()[0])
        self.assertEqual((e["kind"], e["title"], e["session_id"]), ("note", "Hi", "s1"))
        self.assertNotIn("ask", e)

    def test_a_note_that_asks_is_sent_as_a_question(self):
        """A helper waited four times in one night for a code it had asked for with a plain note."""
        (self.root / "devices" / "d.json").write_text(json.dumps({"id": "d", "ntfy": {"topic": "abcdefgh123"}}), "utf-8")
        if not D.devices():
            self.skipTest("device format")
        self.call("phone_notify", title="Backup finished", body="Three files changed since yesterday.")
        self.call("phone_notify", title="Need your 6-digit code", body="A code was texted to you. Reply with it.")
        self.call("phone_notify", title="Heads up", body="Pick a seat when you can.", needs_reply=True)
        news, by_words, by_flag = [json.loads(l) for l in (self.root / "inbox.jsonl").read_text("utf-8").splitlines()]
        self.assertNotIn("ask", news)
        self.assertTrue(by_words["ask"] and by_flag["ask"])
        # It gets through the hours the person asked to be left alone, as an approval would, and is marked urgent.
        quiet = {"id": "d", "quiet": {"from": "00:00", "to": "23:59"}, "kinds": {"note": False}}
        self.assertFalse(D.wants(quiet, news))
        self.assertTrue(D.wants(quiet, by_words))
        self.assertFalse(D.wants({**quiet, "kinds": {"approval": False}}, by_words))
        self.assertEqual(D.apns_payload({"preview": True}, by_words)["aps"]["interruption-level"], "time-sensitive")
        self.assertEqual(D.apns_payload({"preview": True}, news)["aps"]["interruption-level"], "active")

    def test_names_an_automation_for_the_phone(self):
        """A job called "cc-jobwatch" says nothing to its owner. Hermes can say what the phone should call it."""
        cron = D.home() / "cron"
        cron.mkdir(parents=True, exist_ok=True)
        (cron / "jobs.json").write_text(json.dumps({"jobs": [{"id": "a1", "name": "cc-jobwatch"}]}), "utf-8")
        self.assertEqual(self.call("phone_save", kind="name", job="CC-Jobwatch", title="Clinic job watch"),
                         {"saved": "name", "id": "cc-jobwatch"})
        self.assertEqual(self.call("phone_overview")["automation_names"], {"cc-jobwatch": "Clinic job watch"})
        self.assertEqual(F.merged()["names"][0]["title"], "Clinic job watch")
        # A name that is still a program's name is turned back, and so is a job that isn't there.
        self.assertIn("error", self.call("phone_save", kind="name", job="cc-jobwatch", title="cc_job_watch"))
        self.assertIn("error", self.call("phone_save", kind="name", job="cc-jobwatch", title="clinic-job-watch"))
        self.assertIn("error", self.call("phone_save", kind="name", job="nothing-here", title="Something"))
        self.call("phone_remove", kind="name", id="cc-jobwatch")
        self.assertEqual(F.merged()["names"], [])

    def test_nonsense(self):
        for a in ({}, {"kind": 5}, {"kind": "goal"}, {"kind": "playbook", "title": "x", "steps": [1]},
                  {"kind": "playbook", "title": "x", "steps": []}, {"kind": "goal", "id": ["a"]},
                  {"kind": "alert", "board": {"a": 1}}, {"kind": "goal", "target": float("nan"), "board": "jobs",
                                                         "title": "x", "metric": "rows/t"}):
            with self.subTest(a):
                self.assertIn("error", self.call("phone_save", **a))
        self.assertIn("error", json.loads(F._tool(F.save)(None)))
        (self.root / "from-hermes.json").write_text("broken", "utf-8")
        self.assertEqual(self.call("phone_save", kind="playbook", title="x", steps="One")["saved"], "playbook")
        self.assertEqual(len(list(self.root.glob("from-hermes-unreadable-*"))), 1)
        (self.root / "app.json").write_text(json.dumps({"goals": [1, None, {"id": 4}], "rules": "x"}), "utf-8")
        self.assertNotIn("error", self.call("phone_overview"))
        self.call("phone_save", kind="playbook", title="y", icon="<script>", steps="One")
        self.assertTrue(all(p["icon"] == "bolt.fill" for p in F.merged()["playbooks"]))

    def test_earlier_folder_moves_over(self):
        for name in D.EARLIER:
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                self._earlier(self.home / name)

    def _earlier(self, old):
        (old / "boards").mkdir(parents=True)
        (old / "boards" / "old.json").write_text(json.dumps(BOARD), "utf-8")
        (old / "boards" / "jobs.json").write_text("older", "utf-8")
        (old / "app.json").write_text(json.dumps({"goals": [{"id": "g", "title": "Kept"}]}), "utf-8")
        D.root()
        self.assertEqual(F.merged()["goals"][0]["title"], "Kept")
        self.assertIn("old", F._boards())
        self.assertEqual(json.loads((self.root / "boards" / "jobs.json").read_text("utf-8"))["title"], "Jobs")
        if old.is_symlink():  # a job that still writes to the old place reaches the new one
            (old / "boards" / "late.json").write_text(json.dumps(BOARD), "utf-8")
            self.assertIn("late", F._boards())
        D.root()  # and again changes nothing
        self.assertIn("old", F._boards())

    def test_many_at_once(self):
        import threading
        over, seen = threading.Event(), []

        def look():  # as the phone does, while Hermes is writing
            while not over.is_set():
                seen.append(len(F.merged()["playbooks"]))
        readers = [threading.Thread(target=look) for _ in range(3)]
        [t.start() for t in readers]
        ts = [threading.Thread(target=lambda n=n: self.call("phone_save", kind="playbook", title=f"p{n}", steps="x"))
              for n in range(24)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        over.set()
        [t.join() for t in readers]
        self.assertEqual(len(F.merged()["playbooks"]), 24)
        self.assertEqual(list(self.root.glob("from-hermes-unreadable-*")), [])

    def test_a_file_in_use_is_waited_for(self):
        busy = [PermissionError(), PermissionError()]

        def use():
            if busy:
                raise busy.pop()
            return "done"
        with mock.patch.object(D.os, "name", "nt"), mock.patch.object(D.time, "sleep"):
            self.assertEqual(D._patient(use), "done")
        busy[:] = [PermissionError()]
        with mock.patch.object(D.os, "name", "posix"):
            self.assertRaises(PermissionError, D._patient, use)

    def test_a_damaged_file_is_kept_aside(self):
        (self.root / "from-hermes.json").write_text("{half", "utf-8")
        self.call("phone_save", kind="playbook", title="new", steps="x")
        self.assertEqual(len(F.merged()["playbooks"]), 1)
        self.assertEqual(next(self.root.glob("from-hermes-unreadable-*")).read_text("utf-8"), "{half")


if __name__ == "__main__":
    unittest.main()
