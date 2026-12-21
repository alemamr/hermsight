"""The Lock Screen card kept true from the computer, and the notes on what happened to each approval."""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import unittest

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
    for n in [x for x in sys.modules if x == "tl" or x.startswith("tl.")]:
        del sys.modules[n]
    sys.__dict__.pop("_hermsight_push_live", None)
    s = importlib.util.spec_from_file_location("tl", P / "__init__.py", submodule_search_locations=[str(P)])
    m = importlib.util.module_from_spec(s)
    sys.modules["tl"] = m
    s.loader.exec_module(m)
    c = Ctx()
    m.register(c)
    return m, c


class T(unittest.TestCase):
    def setUp(self):
        self.m, self.c = load()
        self.live, self.d = sys.modules["tl.live"], sys.modules["tl.delivery"]
        self.root = self.d.root()
        (self.root / "live").mkdir(parents=True, exist_ok=True)
        for p in (self.root / "live").glob("*"):
            p.unlink()
        self.sent = []

    def deliver(self, d, event, s, now, stale, dismiss):
        self.sent.append((event, s, stale, dismiss))

    def route(self, sid="s1"):
        (self.root / "live" / "card.json").write_text(json.dumps(
            {"session": sid, "relay": {"url": "https://relay.example", "address": "x"}}))

    def test_words_never_carry_what_was_run(self):
        g = self.live.glance
        self.assertEqual(g("terminal", {"command": "ln -sfn ~/.hermes/x y"}), "Running a command")
        self.assertEqual(g("computer_use", {"action": "wait"}), "Waiting for the page")
        self.assertEqual(g("computer_use", {"action": "type", "text": "my password"}), "Typing on the screen")
        self.assertEqual(g("browser_exec", {"code": "goto('https://bank.example')"}), "Using the browser")
        self.assertEqual(g("something_new", {}), "Working")

    def test_hooks_are_registered(self):
        for n in ("on_tool_start", "post_tool_call", "pre_api_request", "post_api_request"):
            self.assertIn(n, self.c.hooks)

    def test_each_step_reaches_the_card_but_not_more_than_every_20_seconds(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.c.hooks["on_tool_start"](tool_name="computer_use", args={"action": "wait"}, session_id="s1")
        self.live.tick(self.root, self.deliver, now=1000)
        self.assertEqual(self.sent[-1][1]["status"], "Waiting for the page")
        self.assertEqual(self.sent[-1][1]["step"], 1)
        self.c.hooks["on_tool_start"](tool_name="terminal", args={}, session_id="s1")
        self.live.tick(self.root, self.deliver, now=1005)
        self.assertEqual(len(self.sent), 1, "too soon for another")
        self.live.tick(self.root, self.deliver, now=1021)
        self.assertEqual(self.sent[-1][1]["step"], 2)
        self.assertEqual(self.sent[-1][2], 1021 + self.live.STALE)

    def test_a_long_step_still_says_it_is_going_every_minute(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.live.tick(self.root, self.deliver, now=1000)
        self.live.tick(self.root, self.deliver, now=1030)
        n = len(self.sent)
        self.live.tick(self.root, self.deliver, now=1000 + self.live.KEEP + 1)
        self.assertEqual(len(self.sent), n + 1)

    def test_an_approval_goes_at_once_without_its_words(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.live.tick(self.root, self.deliver, now=1000)
        self.c.hooks["on_session_prompt"](session_id="s1", kind="approval", prompt_id="p1", execution_generation=3,
                                          params={"command": "rm -rf ~/secret-folder"})
        self.live.tick(self.root, self.deliver, now=1001)
        s = self.sent[-1][1]
        self.assertTrue(s["waiting"])
        self.assertEqual((s["prompt"], s["generation"]), ("p1", 3))
        self.assertNotIn("secret", json.dumps(s))

    def test_the_end_ends_the_card_and_its_file(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.c.hooks["on_session_end"](session_id="s1", turn_id="t1", completed=True)
        self.live.tick(self.root, self.deliver, now=1000)
        event, s, _, dismiss = self.sent[-1]
        self.assertEqual((event, s["status"], s["finished"]), ("end", "Done", True))
        self.assertEqual(dismiss, 1000 + self.live.SHOW_AFTER_END)
        self.assertFalse(list((self.root / "live").glob("*.json")))

    def test_quiet_only_when_nothing_runs(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        c = self.live._CARDS["s1"]
        c["since"] = 0
        c["api"] = 1
        self.assertNotIn("quiet", self.live.state(c, 10_000))
        c["api"] = 0
        self.assertTrue(self.live.state(c, 10_000)["quiet"])

    def test_payload_is_what_apple_expects(self):
        p = self.live.payload("update", {"status": "x", "step": 1, "finished": False, "waiting": False}, 100.5, 200)
        self.assertEqual(p["aps"]["event"], "update")
        self.assertEqual(p["aps"]["timestamp"], 100)
        self.assertEqual(p["aps"]["stale-date"], 200)

    def test_phone_notes_are_folded_in_and_hermes_notes_its_own(self):
        a = self.root / "actions"
        a.mkdir(exist_ok=True)
        (a / "phone-1.jsonl").write_text(json.dumps({"from": "alert", "step": "tapped", "prompt": "p9"}) + "\n")
        self.d.collect_actions()
        self.c.hooks["on_session_prompt"](session_id="s2", kind="approval", prompt_id="p9", params={"command": "ls"})
        lines = [json.loads(x) for x in (self.root / "actions.jsonl").read_text().splitlines()]
        self.assertIn(("alert", "tapped", "p9"), [(x["from"], x["step"], x.get("prompt")) for x in lines])
        self.assertEqual((lines[-1]["from"], lines[-1]["step"], lines[-1]["prompt"]), ("hermes", "asked", "p9"))
        self.assertNotIn("ls", [lines[-1].get(k) for k in lines[-1]])
        self.assertFalse(list(a.glob("*.jsonl")))


if __name__ == "__main__":
    unittest.main()
