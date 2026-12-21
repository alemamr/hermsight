"""An approval that runs out while the phone is locked must not stay there offering Allow. Its alert is replaced."""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import types
import unittest
from unittest import mock

os.environ["HERMES_HOME"] = tempfile.mkdtemp()
P = pathlib.Path(__file__).parents[1] / "hermsight-push"


class Ctx:
    def __init__(self):
        self.hooks = {}

    def register_hook(self, n, f):
        self.hooks[n] = f

    def register_cli_command(self, *a):
        pass

    def register_skill(self, *a):
        pass

    def on_unload(self, f):
        pass


def load():
    for n in [x for x in sys.modules if x == "te" or x.startswith("te.")]:
        del sys.modules[n]
    s = importlib.util.spec_from_file_location("te", P / "__init__.py", submodule_search_locations=[str(P)])
    m = importlib.util.module_from_spec(s)
    sys.modules["te"] = m
    s.loader.exec_module(m)
    c = Ctx()
    m.register(c)
    return m, c


class T(unittest.TestCase):
    def setUp(self):
        sys.argv = ["hermes", "chat"]
        self.m, self.c = load()
        for p in self.m.delivery.root().rglob("*.json"):
            p.unlink()

    def spooled(self):
        return [json.loads(p.read_text())["event"] for p in (self.m.delivery.root() / "spool").glob("*.json")]

    def ask(self, at):
        with mock.patch("time.time", return_value=at):
            self.c.hooks["on_session_prompt"](
                session_id="s1", kind="approval", prompt_id="p1", execution_generation=2,
                params={"command": "rm -rf ~/Downloads/old"})
        return next(e for e in self.spooled() if e["kind"] == "approval")

    def settle(self, at):
        with mock.patch("time.time", return_value=at):
            self.c.hooks["on_session_prompt_settled"](
                session_id="s1", kind="approval", prompt_id="p1", execution_generation=2, reason="settled")

    def test_one_that_ran_out_replaces_its_alert_and_says_so(self):
        first = self.ask(1000)
        self.settle(1000 + 300)
        out = [e for e in self.spooled() if e["kind"] == "expired"]
        self.assertEqual(len(out), 1)
        e = out[0]
        self.assertEqual(e["replaces"], first["id"], "sent under the same id, so it takes the old alert's place")
        self.assertEqual(e["title"], "Approval ran out")
        self.assertIn("stopped waiting after 5 min", e["body"])
        self.assertIn("rm -rf ~/Downloads/old", e["body"])
        self.assertEqual(e["session_id"], "s1")
        d = {"kinds": {}, "quiet": {"on": True, "from": 0, "to": 24}, "timezone": "UTC"}
        self.assertEqual(self.m.delivery.decide(d, e), "send", "quiet hours keep the old alert up, so not this")
        self.assertEqual(self.m.delivery.decide({"kinds": {"approval": False}}, e), "off")

    def test_one_that_was_answered_sends_nothing_more(self):
        self.ask(1000)
        self.settle(1000 + 20)
        self.assertEqual([e for e in self.spooled() if e["kind"] == "expired"], [])

    def test_the_wait_is_read_from_the_config(self):
        (self.m.delivery.home() / "config.yaml").write_text("model: x\napprovals:\n  mode: ask\n  timeout: 120\n")
        self.ask(1000)
        self.settle(1000 + 121)
        self.assertEqual(len([e for e in self.spooled() if e["kind"] == "expired"]), 1)
        self.assertIn("after 2 min", [e for e in self.spooled() if e["kind"] == "expired"][0]["body"])
        (self.m.delivery.home() / "config.yaml").unlink()

    def test_a_timeout_is_said_the_moment_the_wait_ends_not_at_the_end_of_the_turn(self):
        """2026-12-21: Hermes stopped waiting at 03:01:56, and the settled hook came with the turn's end at 03:16:21.
        For 14 minutes the phone offered Allow for a request nobody was waiting on."""
        gate = types.ModuleType("approval.gate")
        gate._gateway_queues, gate.observers = {"agent:main:local:dm:s1": ["p1"]}, []
        gate.list_gateway_approvals = lambda key: [{"request_id": r} for r in gate._gateway_queues.get(key, [])]
        gate.observe_gateway_settle = lambda key, rid, f: gate.observers.append((key, rid, f)) or True
        package = types.ModuleType("approval")
        package.gate = gate
        live, root, sent = self.m.live, self.m.delivery.root(), []
        with mock.patch.dict(sys.modules, {"approval": package, "approval.gate": gate}):
            with mock.patch("time.time", return_value=1000):
                self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
            first = self.ask(1000)
            (root / "live").mkdir(exist_ok=True)
            (root / "live" / "a1.json").write_text(json.dumps({"session": "s1"}))

            def tick(at):
                live.tick(root, lambda d, event, state, now, stale, dismiss: sent.append((state, stale)), now=at)
            tick(1001)
            self.assertEqual((sent[-1][0]["prompt"], sent[-1][0]["until"], sent[-1][1]), ("p1", 1300, 1300),
                             "the card knows when the wait ends, and is redrawn then even with no signal")
            self.assertEqual([x[:2] for x in gate.observers], [("agent:main:local:dm:s1", "p1")])
            gate._gateway_queues.clear()
            with mock.patch("time.time", return_value=1300):
                gate.observers[0][2]("timeout")  # Hermes's own wait ended; no settled hook has come
            out = [e for e in self.spooled() if e["kind"] == "expired"]
            self.assertEqual([e["replaces"] for e in out], [first["id"]])
            tick(1302)
            self.assertEqual(sent[-1][0]["answered"], "expired")
            self.assertNotIn("prompt", sent[-1][0], "no buttons")
            # A tap that was already on its way: the phone said "Allowed", so it is told again that it ran out.
            n = len(sent)
            (root / "answers").mkdir(exist_ok=True)
            (root / "answers" / "p1-once.json").write_text(json.dumps(
                {"prompt": "p1", "choice": "once", "session": "s1"}))
            sys.modules["te.answers"].apply(root, lambda f: None, gate=gate, late=live.late)
            tick(1303)
            self.assertEqual((len(sent), sent[-1][0]["answered"]), (n + 1, "expired"))
            self.settle(1300 + 865)  # the end of the turn
            self.assertEqual(len([e for e in self.spooled() if e["kind"] == "expired"]), 1, "said once")

    def test_both_ways_out_to_the_phone_use_the_old_alerts_id(self):
        D = self.m.delivery
        e = {"id": "b" * 32, "kind": "expired", "replaces": "a" * 32, "title": "Approval ran out", "body": "x",
             "session_id": "s1"}
        self.assertEqual(D.apns_payload({"preview": True}, e)["aps"]["category"], "expired")
        sent = {}
        with mock.patch.object(D, "_post", lambda url, body, headers: sent.update(json.loads(body))):
            D.send_relay({"relay": {"url": "https://relay.example", "address": "addr"}}, e)
        self.assertEqual(sent["id"], "a" * 32)


if __name__ == "__main__":
    unittest.main()
