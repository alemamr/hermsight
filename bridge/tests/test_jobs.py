import importlib.util
import json
import os
import pathlib
import tempfile
import unittest

P = pathlib.Path(__file__).parents[1] / "hermsight-push"
def load(n):
    s = importlib.util.spec_from_file_location(n, P / f"{n}.py")
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m
J, D = load("jobs"), load("delivery")

HEAD = "# Cron Job: Morning brief\n\n**Job ID:** abc\n**Run Time:** 2026-01-01 09:00:00\n"
SCRIPT = HEAD + "**Mode:** no_agent (script)\n"


def agent(prompt, answer, name="Morning brief"):
    return (f"# Cron Job: {name}\n\n**Job ID:** abc\n**Run Time:** 2026-01-01 09:00:00\n**Schedule:** every 1h\n\n"
            f"**Prompt Characters:** {len(prompt)}\n## Prompt\n\n{prompt}\n\n"
            f"**Response Characters:** {len(answer)}\n## Response\n\n{answer}\n")


class T(unittest.TestCase):
    def test_what_a_run_said(self):
        self.assertEqual(J.said(SCRIPT + "\n---\n\nTwo new orders\n"),
                         {"name": "Morning brief", "failed": False, "body": "Two new orders"})
        self.assertIsNone(J.said(SCRIPT + "**Status:** silent (empty output)\n"))
        self.assertIsNone(J.said(SCRIPT + "**Status:** silent (wakeAgent=false)\n"))
        self.assertIsNone(J.said(HEAD + "**Mode:** monitor\n**Status:** no_change (agent run suppressed)\n"))
        self.assertEqual(J.said(SCRIPT + "**Status:** script failed\n\nexit 2\n"),
                         {"name": "Morning brief", "failed": True, "body": "exit 2"})
        self.assertIsNone(J.said("notes about something else"))
        self.assertIsNone(J.said(""))

    def test_what_the_agent_said(self):
        self.assertEqual(J.said(agent("Check my mail", "Nothing urgent.\n\nOne invoice."))["body"],
                         "Nothing urgent.\n\nOne invoice.")
        for quiet in ("[SILENT]", "SILENT", "NO_REPLY", "Looked.\n[SILENT]", "(No response generated)", "  "):
            with self.subTest(quiet):
                self.assertIsNone(J.said(agent("Check my mail", quiet)))
        # A report that quotes the word is still a report, and a prompt that quotes a heading is still a prompt.
        self.assertEqual(J.said(agent("Check", "It answered [SILENT] twice, then spoke."))["body"],
                         "It answered [SILENT] twice, then spoke.")
        self.assertEqual(J.said(agent("Reply under\n## Response\n\nas usual", "Done."))["body"], "Done.")
        broke = ("# Cron Job: Morning brief (FAILED)\n\n**Job ID:** abc\n**Run Time:** x\n**Schedule:** y\n\n"
                 "## Prompt\n\nCheck\n\n## Error\n\n```\nTimeout: model\n```\n")
        self.assertEqual(J.said(broke), {"name": "Morning brief", "failed": True, "body": "Timeout: model"})

    def test_watcher(self):
        home = pathlib.Path(tempfile.mkdtemp())
        root, out, got = home / "hermsight", home / "cron" / "output", []
        root.mkdir()
        (out / "abc").mkdir(parents=True)
        (out / "loc").mkdir()
        (home / "cron" / "jobs.json").write_text(json.dumps({"jobs": [
            {"id": "abc", "name": "Orders", "deliver": "telegram:1"}, {"id": "loc", "name": "Notes", "deliver": "local"},
            "junk"]}))
        clock = [1_800_000_000.0]

        def put(job, name, text, ago=5):
            f = out / job / name
            f.write_text(text)
            os.utime(f, (clock[0] - ago, clock[0] - ago))
            os.utime(out / job, (clock[0], clock[0]))

        def look():
            clock[0] += 30
            return w.check(clock[0])

        put("abc", "old.md", SCRIPT + "\n---\n\nYesterday\n")
        w = J.Watcher(root, got.append, D._write, clean=D.plain)
        self.assertEqual(look(), 0)  # what ran before the watcher existed stays in the past
        self.assertEqual(look(), 0)
        clock[0] += 60
        put("abc", "a.md", SCRIPT + "\n---\n\n**Two** new orders\n")
        put("abc", "b.md", SCRIPT + "**Status:** silent (empty output)\n")
        put("loc", "c.md", SCRIPT + "\n---\n\nSaved\n")
        self.assertEqual(look(), 2)
        self.assertEqual(look(), 0)
        first, second = dict(got[0]), dict(got[1])
        one = first.pop("id")
        self.assertEqual(first, {"kind": "cron", "title": "Orders", "body": "Two new orders", "job_id": "abc",
                                 "more": True})
        # The alert is short and plain. The whole result, as the job wrote it, waits for the app to open it,
        # named after its alert and readable by this user only.
        kept = root / "results" / f"{one}.md"
        self.assertEqual(kept.read_text(), "**Two** new orders")
        if os.name == "posix":  # Windows has no owner-only mode; the profile folder is private there
            self.assertEqual(kept.stat().st_mode & 0o777, 0o600)
            self.assertEqual((root / "results").stat().st_mode & 0o777, 0o700)
        # "local" is where Hermes keeps the result, and how the app makes every automation. It still alerts.
        self.assertNotEqual(second.pop("id"), one)
        self.assertEqual(second, {"kind": "cron", "title": "Notes", "body": "Saved", "job_id": "loc", "more": True})
        self.assertTrue(D.wants({"quiet": {"on": False}}, got[1]))
        # A restart reads its place from disk.
        w = J.Watcher(root, got.append, D._write)
        self.assertEqual(look(), 0)
        # The same failure again and again is said once; a new one, or one after a good run, is said again.
        for n, (text, want) in enumerate([("**Status:** script failed\n\nexit 2\n", 1),
                                           ("**Status:** script failed\n\nexit 2\n", 0),
                                           ("**Status:** script failed\n\nexit 3\n", 1),
                                           ("**Status:** silent (empty output)\n", 0),
                                           ("**Status:** script failed\n\nexit 3\n", 1)]):
            clock[0] += 60
            put("abc", f"f{n}.md", SCRIPT + text)
            self.assertEqual(look(), want, n)
        self.assertEqual(got[-1]["kind"], "failed")
        self.assertEqual(got[-1]["title"], "Orders failed")
        # After a night asleep, what ran hours ago isn't sent as if it had just happened.
        clock[0] += 60
        put("abc", "late.md", SCRIPT + "\n---\n\nLong ago\n", ago=7 * 3600 - 1)
        before = len(got)
        clock[0] += 7 * 3600
        os.utime(out / "abc" / "late.md", (clock[0] - 7 * 3600, clock[0] - 7 * 3600))
        os.utime(out / "abc", (clock[0], clock[0]))
        self.assertEqual(look(), 0)
        self.assertEqual(len(got), before)
        # Half-written, strange or missing things never raise.
        (out / "abc" / "x.md").write_bytes(b"\xff\xfe# Cron Job")
        os.utime(out / "abc", (clock[0] + 1, clock[0] + 1))
        look()
        (home / "cron" / "jobs.json").write_text("{")
        clock[0] += 60
        put("abc", "z.md", SCRIPT + "\n---\n\nStill works\n")
        self.assertEqual(look(), 1)
        self.assertEqual(got[-1]["title"], "Morning brief")
        # A folder that can't be written costs the full text, never the alert.
        import shutil
        shutil.rmtree(root / "results")
        (root / "results").write_text("in the way")
        clock[0] += 60
        put("abc", "y.md", SCRIPT + "\n---\n\nNo room\n")
        self.assertEqual(look(), 1)
        self.assertEqual(got[-1]["body"], "No room")
        self.assertNotIn("more", got[-1])

    def test_what_the_phone_is_told_about_a_job(self):
        home = pathlib.Path(tempfile.mkdtemp())
        root, out, got = home / "hermsight", home / "cron" / "output", []
        root.mkdir()
        for j in ("hourly", "daily", "board", "cronly"):
            (out / j).mkdir(parents=True)
        (home / "cron" / "jobs.json").write_text(json.dumps({"jobs": [
            {"id": "hourly", "name": "Price watch", "schedule": {"kind": "interval", "minutes": 60}},
            {"id": "daily", "name": "Brief", "schedule": {"kind": "cron", "expr": "0 8 * * *"}},
            {"id": "board", "name": "Board: Job search", "schedule": {"kind": "interval", "minutes": 60}},
            {"id": "cronly", "name": "Inbox", "schedule": {"kind": "cron", "expr": "*/15 9-17 * * 1-5"}}]}))
        clock = [1_800_000_000.0]
        w = J.Watcher(root, got.append, D._write, clean=D.plain)
        w.check(clock[0])

        def run(job, text):
            clock[0] += 60
            f = out / job / f"{clock[0]}.md"
            f.write_text(SCRIPT + "\n---\n\n" + text + "\n")
            os.utime(f, (clock[0] - 5, clock[0] - 5))
            os.utime(out / job, (clock[0], clock[0]))
            clock[0] += 30
            w.check(clock[0])
            return got[-1]

        first = run("hourly", "$499")
        self.assertTrue(first["often"])
        self.assertNotIn("same", first)
        self.assertTrue(run("hourly", "$499")["same"])
        self.assertNotIn("same", run("hourly", "$479"), "a new price is news")
        self.assertNotIn("often", run("daily", "Two meetings"))
        self.assertTrue(run("daily", "Two meetings")["same"])
        self.assertTrue(run("cronly", "3 new")["often"])
        b = run("board", "Updated the board.")
        self.assertTrue(b["silent"])
        self.assertTrue(b["often"])

    def test_how_often_a_schedule_runs(self):
        for schedule, often in [({"kind": "interval", "minutes": 60}, True), ({"kind": "interval", "minutes": 360}, False),
                                ({"kind": "interval", "minutes": 300}, True), ({"kind": "cron", "expr": "0 * * * *"}, True),
                                ({"kind": "cron", "expr": "0 8 * * *"}, False), ({"kind": "cron", "expr": "0 8,12,18 * * *"}, False),
                                ({"kind": "cron", "expr": "0 7,9,11,13,15 * * *"}, True), ({"kind": "cron", "expr": "*/30 * * * *"}, True),
                                ({"kind": "cron", "expr": "0 */2 * * *"}, True), ({"kind": "cron", "expr": "0 9-17 * * *"}, True),
                                ({"kind": "once"}, False), ({}, False), ("junk", False), ({"kind": "cron", "expr": "nonsense"}, False)]:
            with self.subTest(schedule):
                self.assertEqual(J.often(schedule), often)

    def test_each_job_has_its_own_switch(self):
        e = {"kind": "cron", "job_id": "abc"}
        awake = {"quiet": {"on": False}}  # the switch is what's tested, not the hour it runs at
        self.assertTrue(D.wants(awake, e))
        self.assertFalse(D.wants({**awake, "jobs": {"abc": False}}, e))
        self.assertTrue(D.wants({**awake, "jobs": {"other": False}}, e))
        self.assertFalse(D.wants({**awake, "kinds": {"cron": False}, "jobs": {"abc": True}}, e))
        self.assertTrue(D.wants({**awake, "jobs": {"abc": True}}, e))
        self.assertFalse(D.wants({**awake, "jobs": {"abc": False}}, {**e, "kind": "failed"}))
        self.assertTrue(D.wants({**awake, "jobs": "junk"}, e))


if __name__ == "__main__":
    unittest.main()
