"""The lab's two promises that don't need a Hermes to check: it never starts where a real Hermes lives, and a
scenario file means what docs/LAB.md says it means."""
import json
import pathlib
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import labctl as L  # noqa: E402
import scenario as S  # noqa: E402


class WhereALabMayLive(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp(prefix="hermsight-labtest-")).resolve()
        self.home = self.tmp / "home"
        (self.home / ".hermes" / "sessions").mkdir(parents=True)
        (self.home / "Documents").mkdir()
        self.elsewhere = self.tmp / "elsewhere"
        self.elsewhere.mkdir()

    def tearDown(self):
        import shutil
        shutil.rmtree(self.tmp, ignore_errors=True)

    def refused(self, folder, **kw):
        with self.assertRaises(L.Refused) as ex:
            L.guard(folder, home=self.home, env={}, **kw)
        return str(ex.exception)

    def test_never_in_or_around_a_real_hermes_folder(self):
        self.assertIn("inside a real Hermes folder", self.refused(self.home / ".hermes"))
        self.assertIn("inside a real Hermes folder", self.refused(self.home / ".hermes" / "labs" / "one"))
        self.assertIn("holds a real Hermes folder", self.refused(self.home))
        self.assertIn("holds a real Hermes folder", self.refused(self.tmp))
        # The top of the disk the home folder is on. On Windows that is a drive, not "/".
        self.assertIn("holds a real Hermes folder", self.refused(self.home.anchor))
        self.assertIn("--home", self.refused(""))

    def test_never_where_the_environment_says_hermes_lives(self):
        other = self.elsewhere / "work-hermes"
        other.mkdir()
        env = {"HERMES_HOME": str(other)}
        for folder in (other, other / "x", self.elsewhere):
            with self.assertRaises(L.Refused):
                L.guard(folder, home=self.home, env=env)
        self.assertEqual(L.guard(self.elsewhere / "lab", home=self.home, env=env), self.elsewhere / "lab")

    def test_a_link_to_a_real_hermes_folder_is_seen_through(self):
        link = self.elsewhere / "looks-harmless"
        try:
            link.symlink_to(self.home / ".hermes")
        except (OSError, NotImplementedError):
            self.skipTest("this computer can't make a link")
        self.assertIn("inside a real Hermes folder", self.refused(link))
        self.assertIn("inside a real Hermes folder", self.refused(link / "sub"))

    def test_only_an_empty_folder_or_one_a_lab_made(self):
        self.assertEqual(L.guard(self.elsewhere / "new", home=self.home, env={}), self.elsewhere / "new")
        self.assertEqual(L.guard(self.elsewhere, home=self.home, env={}), self.elsewhere, "empty is fine")
        self.assertEqual(L.guard(self.home / "Documents" / "lab", home=self.home, env={}),
                         self.home / "Documents" / "lab", "a new folder under the home folder is fine")
        (self.elsewhere / "thesis.txt").write_text("mine", "utf-8")
        self.assertIn("not empty", self.refused(self.elsewhere))
        self.assertIn("was not made by a lab", self.refused(self.elsewhere, fresh=False), "and never deleted")
        (self.elsewhere / L.MARK).write_text("{}", "utf-8")
        self.assertEqual(L.guard(self.elsewhere, home=self.home, env={}), self.elsewhere, "a lab's own folder can be reused")
        self.assertEqual(L.guard(self.elsewhere, home=self.home, env={}, fresh=False), self.elsewhere)

    @unittest.skipIf(sys.platform == "win32", "the confinement is a Mac's")
    def test_the_rules_keep_a_lab_in_its_folder(self):
        lab = self.elsewhere / "lab"
        program = self.home / ".hermes" / "hermes-agent"
        program.mkdir()
        rules = L.profile(lab, home=self.home, reads=[program]).splitlines()
        at = {line: i for i, line in enumerate(rules)}
        self.assertLess(at["(deny file-write*)"], at[f'(allow file-write* (subpath "{lab}"))'])
        self.assertLess(at[f'(deny file-read* (subpath "{self.home}"))'], at[f'(allow file-read* (subpath "{program}"))'])
        self.assertLess(at["(deny network*)"], at['(allow network-outbound (remote ip "localhost:*"))'])
        self.assertNotIn(f'(allow file-read* (subpath "{self.home}"))', rules)
        self.assertFalse([r for r in rules if r.startswith("(allow file-read* (subpath") and r.split('"')[1] in ("/", str(self.tmp))],
                         "nothing as wide as the folder the home folder sits in")
        self.assertFalse([r for r in rules if r.startswith("(allow network") and "localhost" not in r and "unix-socket" not in r])
        loose = [r for r in rules if "unix-socket" in r and str(lab) not in r and "/var/run" not in r]
        self.assertFalse(loose, "a socket file is reachable only inside the lab's folder, or the system's own")

    @unittest.skipIf(sys.platform == "win32", "the confinement is a Mac's")
    def test_a_browser_gets_its_own_lock_folder_and_nothing_beside_it(self):
        import re
        lab = self.elsewhere / "lab"
        plain = L.profile(lab, home=self.home).splitlines()
        with_browser = L.profile(lab, home=self.home, browser=True).splitlines()
        extra = [r for r in with_browser if r not in plain and not r.startswith(";")]
        self.assertEqual(len(extra), 4)
        self.assertTrue(all("chrome" in r for r in extra), "only when a day uses the browser, and only Chrome's own")
        allowed = re.compile(extra[0].split('#"', 1)[1].rsplit('"', 1)[0])
        temp = "/var/folders/ab/cdef0123/T/"
        self.assertTrue(allowed.search(temp + "com.google.chrome.for.testing.Ab12Cd/SingletonSocket"))
        for other in (temp + "notes.txt", temp + "com.apple.something/x", temp + "com.google.chrome.for.testing/x",
                      str(self.home / "Documents"), "/var/folders/ab/cdef0123/C/com.google.chrome.for.testing.Ab12Cd/x"):
            self.assertIsNone(allowed.search(other), other)

    @unittest.skipIf(sys.platform == "win32", "the confinement is a Mac's")
    def test_only_the_program_is_readable_never_a_folder_around_the_home_folder(self):
        bin_ = self.home / ".local" / "bin"
        bin_.mkdir(parents=True)
        program = self.home / ".hermes" / "hermes-agent" / "bin"
        program.mkdir(parents=True)
        (self.home / ".hermes" / "tools").mkdir()
        real = program / "hermes"
        real.write_text("#!/bin/sh\necho hi\n", "utf-8")
        launcher = bin_ / "hermes"
        # A launcher that names the real program, and has a bare "/" in it, as a real one did.
        launcher.write_text(f"#!/bin/sh\ncd / && exec {real} \"$@\"\n", "utf-8")
        found = L.install(launcher, home=self.home)
        self.assertIn(self.home / ".hermes" / "hermes-agent", found)
        self.assertIn(self.home / ".hermes" / "tools", found)
        for p in found:
            self.assertNotIn(p, (pathlib.Path("/"), self.home, *self.home.parents), f"{p} is too wide")


class WhatAScenarioMeans(unittest.TestCase):
    def test_the_example_day_loads(self):
        day = S.load(HERE / "scenarios" / "weekday.json")
        self.assertEqual([j["name"] for j in day.jobs], ["proactive-brief", "manager-status-relay", "manager-job-report"])
        self.assertEqual([e["at"] for e in day.events], sorted(e["at"] for e in day.events))
        self.assertTrue(any(e.get("ask") for e in day.seed["inbox"]), "a code was asked for in the night")
        self.assertIsNone(day.context, "left alone: Hermes refuses a small one")

    def test_the_rough_day_loads(self):
        day = S.load(HERE / "scenarios" / "rough-day.json")
        self.assertEqual([next(k for k in ("run", "offline", "chat") if k in e) for e in day.events],
                         ["run", "offline", "chat", "offline"])
        self.assertEqual([e["how"] for e in day.events if "offline" in e], ["asleep", "closed"])
        self.assertEqual(day.jobs[0]["catch_up"], "off")
        self.assertEqual(day.jobs[2]["paused"], "Paused until the shop's site is back")

    def test_the_browser_day_loads(self):
        day = S.load(HERE / "scenarios" / "browser.json")
        self.assertTrue(day.headed and day.browses)
        work = day.events[0]["steps"]
        self.assertEqual(work[0], {"browse": "sign-in"}, "Hermes's own browser opens a page the lab serves")
        self.assertEqual(sum(1 for s in work if s == {"browse": "."}), 20, "then keeps looking at it, as a run would")
        self.assertFalse(S.Scenario({"events": []}).browses, "a day without the browser opens no door for it")
        self.assertTrue(S.Scenario({"otherwise": ["BROWSE sign-in"]}).browses)
        for bad in ({"browser": {"headed": "yes"}}, {"browser": {"window": True}}, {"otherwise": [{"browse": "google"}]}):
            with self.assertRaises(S.Wrong, msg=str(bad)):
                S.Scenario(bad)

    def test_a_run_that_says_done_after_a_step_failed(self):
        day = S.Scenario({"jobs": [{"name": "backup", "prompt": "Check the backup and file the report"}],
                          "events": [{"at": 5, "run": "backup", "tokens": 52000,
                                      "steps": [{"run": "cp ~/missing.pdf ~/Documents/"}, {"say": "Done."}]}]})
        e = day.events[0]
        day.outcome["backup"] = {"steps": e["steps"]}
        day.tokens["Check the backup and file the report"] = e["tokens"]
        asked = [{"role": "user", "content": "[scheduled] Check the backup and file the report"}]
        self.assertEqual(day.next(asked), {"run": "cp ~/missing.pdf ~/Documents/"})
        self.assertEqual(day.next(asked + [{"role": "tool", "content": "No such file"}]), {"say": "Done."})
        self.assertEqual(day.tokens_for(asked[0]["content"]), 52000, "and each turn reports what it read")
        self.assertEqual(day.tokens_for("something else"), 900)

    def test_a_run_that_goes_round_in_circles(self):
        got = S.steps([{"loop": {"run": "curl -s https://fares.example.com", "times": 4, "every": 3}}, {"say": "Still looking."}])
        self.assertEqual([next(iter(s)) for s in got], ["wait", "run"] * 4 + ["say"])
        self.assertEqual({s["run"] for s in got if "run" in s}, {"curl -s https://fares.example.com"})

    def test_times_are_seconds_or_words(self):
        self.assertEqual([S.seconds(v) for v in (30, "30", "45s", "2m", "1m30s", "1h")], [30, 30, 45, 120, 90, 3600])
        for bad in ("soon", "", True, "2 minutes"):
            with self.assertRaises(S.Wrong):
                S.seconds(bad)

    def test_steps_in_either_spelling_and_long_waits_cut_short(self):
        got = S.steps(["ASKMANY", {"wait": 45}, "RUN ls", {"say": "ok"}])
        self.assertEqual([next(iter(s)) for s in got], ["ask", "wait", "wait", "wait", "run", "say"])
        self.assertEqual([s["wait"] for s in got if "wait" in s], [20, 20, 5])
        self.assertEqual(len(got[0]["ask"]), 5, "five questions at once")
        self.assertEqual(S.steps("DO WAIT 5 ;; SAY hello there"), [{"wait": 5.0}, {"say": "hello there"}])
        self.assertEqual(S.steps([{"long": True}, {"long": 60}, "LONG"]), [{"long": 12}, {"long": 60}, {"long": 12}])
        helper = S.steps([{"helpers": [{"goal": "Find leads", "seconds": 30, "says": "Three."}]}])[0]["helpers"][0]
        self.assertEqual([next(iter(s)) for s in helper["steps"]], ["wait", "wait", "say"])

    def test_one_step_for_each_turn_of_the_tool_loop(self):
        day = S.Scenario({"otherwise": [{"run": "ls"}, {"say": "Done."}]})
        asked = [{"role": "system", "content": "…"}, {"role": "user", "content": "anything"}]
        self.assertEqual(day.next(asked), {"run": "ls"})
        self.assertEqual(day.next(asked + [{"role": "assistant"}, {"role": "tool", "content": "x"}]), {"say": "Done."})
        self.assertEqual(day.next(asked + [{"role": "tool"}, {"role": "tool"}]), {"say": "All steps done."})
        self.assertEqual(S.Scenario().next(asked), {"say": "You said: anything"})

    def test_what_is_said_decides_what_is_done(self):
        day = S.Scenario({
            "jobs": [{"name": "brief", "prompt": "Write my morning brief", "says": "All quiet."}],
            "replies": [{"match": r"^\s*\d{6}\s*$", "steps": [{"say": "The code worked."}]}],
            "otherwise": [{"say": "Anything else?"}]})
        day.said.append(("Plan my week", [{"ask": S.MANY}]))
        day.said.append(("Plan my week in detail", [{"say": "The longer match wins."}]))
        say = lambda text: day.next([{"role": "user", "content": text}])  # noqa: E731
        self.assertEqual(say("[scheduled] Write my morning brief now"), {"say": "All quiet."})
        day.outcome["brief"] = {"fails": "the model server is down"}
        self.assertEqual(say("Write my morning brief"), {"fail": "the model server is down"})
        self.assertEqual(say("Plan my week in detail, please"), {"say": "The longer match wins."})
        self.assertEqual(say(" 482913 "), {"say": "The code worked."})
        self.assertEqual(say("hello"), {"say": "Anything else?"})
        self.assertEqual(say("DO SAY by hand"), {"say": "by hand"}, "a message typed in the lab's own words still works")

    def test_a_board_takes_a_while_and_some_fail(self):
        day = S.Scenario({"boards": {"seconds": 30, "each": [
            {"match": "price", "outcome": "fail", "says": "The shop wanted a sign-in."}, {"match": "habit", "outcome": "stall"}]}})
        ask = "Create a dashboard called “{}” for my phone. … save the dashboard to ~/.hermes/hermsight/boards/{}.json."
        ok = day.board_plan(ask.format("Job search", "job-search"))
        self.assertEqual([next(iter(s)) for s in ok], ["wait", "wait", "board", "say"])
        self.assertEqual(ok[2]["board"]["id"], "job-search")
        self.assertEqual(ok[2]["board"]["title"], "Job search")
        bad = day.board_plan(ask.format("Price watch", "price-watch"))
        self.assertEqual(bad[-1], {"say": "The shop wanted a sign-in."})
        self.assertNotIn("board", [next(iter(s)) for s in bad], "a failed build saves nothing")
        self.assertGreater(len(day.board_plan(ask.format("Habits", "habits"))), 100, "a stalled one goes on for an hour")
        self.assertIsNone(day.board_plan("What is the weather?"))

    def test_a_mistake_in_the_file_is_named(self):
        for d, word in (
            ({"events": [{"at": 5, "run": "nope"}]}, "no job named"),
            ({"events": [{"chat": "hi"}]}, "needs \"at\""),
            ({"events": [{"at": 5}]}, "needs \"chat\""),
            ({"jobs": [{"name": "a"}]}, "needs a \"prompt\""),
            ({"jobs": [{"name": "a", "script": True}, {"name": "a", "script": True}]}, "share a name"),
            ({"otherwise": [{"say": "x", "run": "y"}]}, "exactly one of"),
            ({"otherwise": [{"dance": 1}]}, "exactly one of"),
            ({"boards": {"each": [{"match": "x", "outcome": "explode"}]}}, "outcome is"),
            ({"seed": {"inbox": [{"kind": "rumour", "title": "x"}]}}, "kind is"),
            ({"seed": {"boards": {"Bad Id": {"widgets": []}}}}, "board id"),
            ({"speed": 0}, "speed"), ({"nmae": "typo"}, "unknown key"),
            ({"context": 24000}, "will not run a model with fewer than 64000"),
            ({"events": [{"at": 5, "offline": 30, "how": "on fire"}]}, "how is"),
            ({"jobs": [{"name": "a", "script": True}], "events": [{"at": 5, "run": "a", "steps": ["SAY x"]}]}, "only a script"),
            ({"jobs": [{"name": "a", "prompt": "p"}], "events": [{"at": 5, "run": "a", "says": "x", "steps": ["SAY x"]}]}, "one of"),
            ({"jobs": [{"name": "a", "prompt": "p", "catch_up": "maybe"}]}, "catch_up is"),
            ({"otherwise": [{"loop": {"run": "ls", "times": 1}}]}, "loop is"),
            ({"events": [{"at": 5, "chat": "hi", "tokens": 0}]}, "tokens is"),
            ({"otherwise": [{"long": 0}]}, "long is true, or a number"),
        ):
            with self.assertRaises(S.Wrong, msg=str(d)) as ex:
                S.Scenario(d)
            self.assertIn(word, str(ex.exception))
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            f.write("{not json")
        with self.assertRaises(S.Wrong) as ex:
            S.load(f.name)
        self.assertIn("not valid JSON", str(ex.exception))
        pathlib.Path(f.name).unlink()

    def test_a_chat_gets_its_name(self):
        day = S.Scenario()
        day.titles["Apply to the three roles"] = "Apply to three roles"
        self.assertEqual(day.title_for("Name this chat: Apply to the three roles you prepared"), "Apply to three roles")
        self.assertEqual(day.title_for("clean up my downloads folder and free some space please"), "Clean up my downloads folder and")


unittest.main()
