"""An approval that runs out while the phone is locked must not stay there offering Allow. Its alert is replaced."""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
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
