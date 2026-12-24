"""Nights like 2026-12-23: nine approvals reached the phone without a sound and two ran out, and three long tasks
finished with no alert while the person was using the app. What asks must ring, and a finish must be told to someone
who is still up and waiting for it."""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import threading
import types
import unittest
from datetime import datetime, timezone
from unittest import mock

os.environ["HERMES_HOME"] = tempfile.mkdtemp()
P = pathlib.Path(__file__).parents[1] / "hermsight-push"
NIGHT = {"kinds": {}, "quiet": {"on": True, "from": 22, "to": 7}, "timezone": "UTC", "utc_offset": 0}
AT = datetime(2026, 12, 23, 23, 30, tzinfo=timezone.utc)


class Ctx:
    def __init__(self):
        self.hooks, self.rpc = {}, {}

    def register_hook(self, n, f):
        self.hooks[n] = f

    def register_rpc(self, n, f):
        self.rpc[n] = f

    def register_cli_command(self, *a):
        pass

    def register_skill(self, *a):
        pass

    def on_unload(self, f):
        pass


def load(fresh=True):
    """`fresh=False` is Hermes reloading its plugins: what is kept outside the module stays."""
    if fresh:
        sys.__dict__.pop("_hermsight_push_kept", None)
    for n in [x for x in sys.modules if x == "tn" or x.startswith("tn.")]:
        del sys.modules[n]
    s = importlib.util.spec_from_file_location("tn", P / "__init__.py", submodule_search_locations=[str(P)])
    m = importlib.util.module_from_spec(s)
    sys.modules["tn"] = m
    s.loader.exec_module(m)
    c = Ctx()
    m.register(c)
    return m, c


class Base(unittest.TestCase):
    def setUp(self):
        sys.argv = ["hermes", "chat"]
        self.m, self.c = load()
        self.D = self.m.delivery
        for p in self.D.root().rglob("*.json*"):
            p.unlink()
        gate = types.ModuleType("approval.gate")
        gate.waiting, gate.observers = {}, {}
        gate._gateway_queues = {"key": []}
        gate.list_gateway_approvals = lambda key: [{"request_id": r} for r in gate.waiting]
        gate.observe_gateway_settle = lambda key, rid, f: gate.observers.__setitem__(rid, f) or True
        package = types.ModuleType("approval")
        package.gate = self.gate = gate
        p = mock.patch.dict(sys.modules, {"approval": package, "approval.gate": gate})
        p.start()
        self.addCleanup(p.stop)

    def at(self, t):
        return mock.patch("time.time", return_value=t)

    def spooled(self, kind=None):
        out = [json.loads(p.read_text())["event"] for p in (self.D.root() / "spool").glob("*.json")]
        return [e for e in out if kind in (None, e["kind"])]

    def ask(self, at, prompt="p1", command="rm -rf /tmp/old", session="s1"):
        self.gate.waiting[prompt] = True
        with self.at(at):
            self.c.hooks["on_session_prompt"](session_id=session, kind="approval", prompt_id=prompt,
                                              execution_generation=2, params={"command": command, "timeout_s": 300})

    def answer(self, at, choice, prompt="p1", reason="resolved", settled_first=False, command="rm -rf /tmp/old"):
        """As Hermes does it: the thread that waited hears the end, then the decision, one after the other."""
        def settle():
            self.c.hooks["on_session_prompt_settled"](session_id="s1", kind="approval", prompt_id=prompt,
                                                      execution_generation=2, reason="settled")

        def waited():
            self.gate.waiting.pop(prompt, None)
            self.gate.observers[prompt](reason)
            self.c.hooks["post_approval_response"](command=command, session_key="key", surface="gateway",
                                                   choice=choice, session_id="s1")
        with self.at(at):
            if settled_first:
                settle()
            t = threading.Thread(target=waited)
            t.start()
            t.join()
            if not settled_first:
                settle()


class Rings(Base):
    E = {"id": "e1", "kind": "approval", "title": "Approval needed", "body": "ls", "session_id": "s", "prompt_id": "p",
         "generation": 3}

    def test_an_approval_rings_whether_or_not_a_card_can_show_it(self):
        for d in ({}, {"live_start": {"relay": {}}}):
            with self.subTest(d):
                aps = self.D.apns_payload({"preview": True, **d}, self.E)["aps"]
                self.assertEqual((aps["interruption-level"], aps["sound"], aps["category"]),
                                 ("time-sensitive", "default", "approval"))

    def test_the_relay_is_told_to_ring_too(self):
        sent = {}
        with mock.patch.object(self.D, "_post", lambda url, body, headers: sent.update(json.loads(body))):
            self.D.send_relay({"relay": {"url": "https://relay.example", "address": "a"},
                               "live_start": {"relay": {}}}, self.E)
        self.assertEqual((sent["urgent"], sent.get("quiet"), sent["category"]), (True, None, "approval"))

    def test_a_card_that_could_not_start_does_not_ring_a_second_time(self):
        self.ask(1000)
        n = len(self.spooled())
        p = {"state": {"prompt": "p1", "generation": 2}, "attributes": {"sessionID": "s1"}, "alert": {}}
        with mock.patch.object(self.D, "_post", side_effect=OSError("no")), self.assertRaises(OSError):
            self.D.start_live({"relay": {"url": "https://relay.example", "address": "a"}}, p, 1001)
        self.assertEqual(len(self.spooled()), n)

    def test_one_still_waiting_rings_once_more_before_it_runs_out(self):
        self.ask(1000)
        first = self.spooled("approval")[0]
        self.D.remind(1000 + 179)
        self.assertEqual(len(self.spooled("approval")), 1)
        self.D.remind(1000 + 181)
        self.D.remind(1000 + 200)
        again = [e for e in self.spooled("approval") if e["id"] != first["id"]]
        self.assertEqual(len(again), 1, "once")
        self.assertEqual((again[0]["replaces"], again[0]["prompt_id"], again[0]["body"]),
                         (first["id"], "p1", first["body"]), "in the first one's place, with the same buttons")
        self.assertEqual(len((self.D.root() / "inbox.jsonl").read_text().splitlines()), 1, "one request in Today")

    def test_one_that_was_answered_does_not_ring_again(self):
        self.ask(1000)
        self.answer(1020, "once")
        self.D.remind(1200)
        self.assertEqual(len(self.spooled("approval")), 1)

    def test_a_reminder_still_waiting_to_go_out_is_dropped_once_answered(self):
        (self.D.root() / "devices" / "p.json").write_text(json.dumps({"relay": {"url": "https://r.example", "address": "a"}}))
        self.ask(1000)
        for p in (self.D.root() / "spool").glob("*.json"):
            p.unlink()
        self.D.remind(1181)
        self.answer(1182, "once")
        with mock.patch.object(self.D, "send") as send, self.at(1183):
            self.D.process_spool()
        send.assert_not_called()

    def test_a_short_wait_gets_no_reminder(self):
        with self.at(1000):
            self.c.hooks["on_session_prompt"](session_id="s1", kind="approval", prompt_id="p1", execution_generation=2,
                                              params={"command": "ls", "timeout_s": 60})
        self.D.remind(1059)
        self.assertEqual(len(self.spooled("approval")), 1)


class Finishes(Base):
    def turn(self, start, end, message="Tidy my downloads", session="s1", failed=False):
        with self.at(start):
            self.c.hooks["pre_llm_call"](session_id=session, turn_id="t", user_message=message)
        with self.at(end):
            self.c.hooks["post_llm_call"](session_id=session, turn_id="t", assistant_response="Done.")
            self.c.hooks["on_session_end"](session_id=session, turn_id="t", completed=not failed, failed=failed)
        return next(e for e in self.spooled() if e["kind"] in ("done", "failed"))

    def test_the_three_that_said_nothing_on_december_23(self):
        for seconds in (95, 2865, 249):
            with self.subTest(seconds):
                for p in (self.D.root() / "spool").glob("*.json"):
                    p.unlink()
                self.assertEqual(self.D.decide(NIGHT, self.turn(1000, 1000 + seconds), AT), "send")

    def test_a_failure_is_told_too(self):
        self.assertEqual(self.D.decide(NIGHT, self.turn(1000, 1300, failed=True), AT), "send")

    def test_one_that_ends_hours_after_they_went_to_bed_waits_for_morning(self):
        self.assertEqual(self.D.decide(NIGHT, self.turn(1000, 1000 + 3 * 3600), AT), "held")

    def test_answering_an_approval_counts_as_being_there(self):
        with self.at(1000):
            self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t", user_message="go")
        self.ask(1000 + 2 * 3600)
        self.answer(1000 + 2 * 3600 + 30, "once")
        with self.at(1000 + 3 * 3600):
            self.c.hooks["on_session_end"](session_id="s1", turn_id="t", completed=True)
        self.assertEqual(self.D.decide(NIGHT, self.spooled("done")[0], AT), "send")

    def test_an_approval_nobody_answered_does_not(self):
        with self.at(1000):
            self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t", user_message="go")
        self.ask(1000 + 2 * 3600)
        self.answer(1000 + 2 * 3600 + 300, "timeout", reason="timeout")
        with self.at(1000 + 3 * 3600):
            self.c.hooks["on_session_end"](session_id="s1", turn_id="t", completed=True)
        self.assertEqual(self.D.decide(NIGHT, self.spooled("done")[0], AT), "held")

    def test_a_turn_hermes_started_by_itself_waits_for_morning(self):
        for words in ("[Heartbeat — recurring instruction, fires every 1h]\nlook", "[Continuing toward your standing goal]"):
            with self.subTest(words):
                for p in (self.D.root() / "spool").glob("*.json"):
                    p.unlink()
                self.assertEqual(self.D.decide(NIGHT, self.turn(1000, 1100, message=words), AT), "held")

    def test_automations_still_wait_for_morning(self):
        self.assertEqual(self.D.decide(NIGHT, {"kind": "cron", "job_id": "j", "around_s": 5}, AT), "held")
        self.assertEqual(self.D.decide(NIGHT, {"kind": "failed", "job_id": "j"}, AT), "held")

    def test_finishes_turned_off_stay_off(self):
        d = {**NIGHT, "kinds": {"done": False}}
        self.assertEqual(self.D.decide(d, self.turn(1000, 1100), AT), "off")


class Record(Base):
    def told(self, session="s1"):
        return self.c.rpc["decisions"]({"session_id": session})["decisions"]

    def test_what_was_allowed_and_denied_is_kept_for_the_chat(self):
        self.ask(1000)
        self.answer(1020, "once")
        self.ask(1100, prompt="p2", command="curl https://example.com")
        self.answer(1105, "deny", prompt="p2", command="curl https://example.com")
        self.assertEqual([(x["prompt"], x["choice"], x["command"], x["at"]) for x in self.told()],
                         [("p1", "once", "rm -rf /tmp/old", 1020), ("p2", "deny", "curl https://example.com", 1105)])
        self.assertEqual(self.told("another"), [])

    def test_hermes_closing_the_prompt_first_loses_nothing(self):
        self.ask(1000)
        self.answer(1020, "session", settled_first=True)
        self.assertEqual([x["choice"] for x in self.told()], ["session"])

    def test_one_that_ran_out_is_there_too(self):
        self.ask(1000)
        self.answer(1300, "timeout", reason="timeout")
        self.assertEqual([x["choice"] for x in self.told()], ["timeout"])

    def test_one_decided_without_the_person_is_not(self):
        self.c.hooks["post_approval_response"](command="ls", choice="smart_approve", session_id="s1")
        self.ask(1000)
        self.answer(1100, "cancelled", reason="session_closed")
        self.assertEqual(self.told(), [])

    def test_a_reload_in_the_middle_of_a_wait_loses_nothing(self):
        self.ask(1000)
        self.m, self.c = load(fresh=False)
        self.answer(1020, "once")
        self.assertEqual([x["choice"] for x in self.told()], ["once"])

    def test_it_is_private_bounded_and_goes_with_its_chat(self):
        R = sys.modules["tn.decisions"]
        with mock.patch.object(R, "KEPT", 5):
            for i in range(12):
                R.note(self.D.root(), f"p{i}", "s1" if i % 2 else "s2", "once", "ls", now=1000 + i)
        f = self.D.root() / R.FILE
        self.assertEqual(len(f.read_text().splitlines()), 5)
        if os.name == "posix":
            self.assertEqual(f.stat().st_mode & 0o777, 0o600)
        self.c.hooks["on_session_delete"](session_id="s1")
        self.assertEqual(self.told(), [])
        self.assertTrue(self.told("s2"))


if __name__ == "__main__":
    unittest.main()
