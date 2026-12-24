"""The Lock Screen card kept true from the computer, and the notes on what happened to each approval."""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import time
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

    def test_the_plan_rides_along_and_a_rewrite_keeps_checked_steps(self):
        (self.root / "live" / "card.json").write_text(json.dumps(
            {"session": "s1", "previews": True, "relay": {"url": "https://relay.example", "address": "x"}}))
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        todo = lambda *xs: {"todos": [{"id": str(i), "content": c, "status": s} for i, (c, s) in enumerate(xs)]}
        self.c.hooks["on_tool_start"](tool_name="todo_list", args=todo(("Open the dashboard", "completed"),
                                                                 ("Find Monetization", "in_progress")), session_id="s1")
        self.c.hooks["on_tool_start"](tool_name="todo_list", args=todo(("Find Monetization", "in_progress"),
                                                                 ("Open the dashboard", "pending"),
                                                                 ("Add a pass", "pending")), session_id="s1")
        self.live.tick(self.root, self.deliver, now=1000)
        s = self.sent[-1][1]
        self.assertEqual((s["planDone"], s["planTotal"], s["planNow"]), (1, 3, "Find Monetization"))

    def test_the_plan_step_is_not_named_when_previews_are_off(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.c.hooks["on_tool_start"](tool_name="todo_list", args={"todos": [{"content": "Pay the rent", "status": "in_progress"}]},
                                      session_id="s1")
        self.live.tick(self.root, self.deliver, now=1000)
        self.assertNotIn("planNow", self.sent[-1][1])
        self.assertEqual(self.sent[-1][1]["planTotal"], 1)

    def test_a_failed_model_call_says_so_with_the_try_it_is_on(self):
        self.route()
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.c.hooks["pre_api_request"](session_id="s1")
        self.c.hooks["api_request_error"](session_id="s1", retry_count=0, max_retries=3, retryable=True,
                                          error={"type": "BadRequestError", "message": "oMLX prefill memory guard: "
                                                 "Prefill would require ~36.38 GB (limit 35.40 GB). Close other apps"})
        self.live.tick(self.root, self.deliver, now=1000)
        s = self.sent[-1][1]
        self.assertEqual(s["status"], "Waiting for the model: out of memory on your computer, retrying (try 1 of 3)")
        self.assertNotIn("36.38", json.dumps(s))
        self.c.hooks["pre_api_request"](session_id="s1")
        self.live.tick(self.root, self.deliver, now=1030)
        self.assertEqual(self.sent[-1][1]["status"], "Thinking", "asking again, it is thinking again")

    def test_the_app_can_ask_whether_hermes_is_at_work(self):
        self.c.hooks["pre_llm_call"](session_id="s1", turn_id="t1", user_message="go")
        self.c.hooks["pre_api_request"](session_id="s1")
        a = self.live.activity({"session_id": "s1"}, now=self.live._CARDS["s1"]["since"] + 240)
        self.assertTrue(a["sessions"]["s1"]["busy"], "four minutes into one long think is still at work")
        self.assertTrue(a["sessions"]["s1"]["model"])
        self.c.hooks["post_api_request"](session_id="s1")
        self.assertFalse(self.live.activity({"session_id": "s1"})["sessions"]["s1"]["busy"])
        self.c.hooks["on_session_end"](session_id="s1", turn_id="t1", completed=True)
        self.assertEqual(self.live.activity({})["sessions"], {})

    def test_an_approval_alert_carries_its_buttons_and_ids_in_clear(self):
        e = {"id": "a1", "kind": "approval", "title": "Approval needed", "body": "rm -rf ~/secret",
             "session_id": "s1", "prompt_id": "p9", "generation": 2}
        ids = self.d.clear_ids(e)
        self.assertEqual(ids, {"category": "approval", "prompt": "p9", "generation": 2, "session": "s1"})
        self.assertEqual(self.d.clear_ids({"id": "x", "kind": "done", "session_id": "s1"}), {})
        sent = {}
        self.d._post = lambda url, data, headers: sent.update(json.loads(data))
        self.d.send_relay({"relay": {"url": "https://relay.example", "address": "x"}}, e)
        self.assertEqual((sent["category"], sent["prompt"], sent["generation"], sent["session"]),
                         ("approval", "p9", 2, "s1"))
        self.assertNotIn("secret", json.dumps({k: v for k, v in sent.items() if k != "data"}))

    def test_an_approval_with_no_card_up_starts_one_on_the_lock_screen(self):
        self.c.hooks["pre_llm_call"](session_id="s9", turn_id="t9", user_message="go")
        self.c.hooks["on_session_prompt"](session_id="s9", kind="approval", prompt_id="p9", execution_generation=2,
                                          params={"command": "rm -rf ~/secret"})
        started = []
        devs = {"phone": {"live_start": {"relay": {"url": "https://relay.example", "address": "start-addr"}}},
                "old": {"relay": {"url": "https://relay.example", "address": "x"}}}
        self.live.tick(self.root, self.deliver, now=1000, devices=lambda: devs,
                       start=lambda route, p, now: started.append((route["relay"]["address"], p)))
        self.assertEqual(len(started), 1, "only the phone that can be started")
        addr, p = started[0]
        self.assertEqual(addr, "start-addr")
        self.assertEqual((p["state"]["prompt"], p["state"]["generation"], p["state"]["waiting"]), ("p9", 2, True))
        self.assertEqual(p["attributes"]["sessionID"], "s9")
        self.assertNotIn("secret", json.dumps(p))
        self.live.tick(self.root, self.deliver, now=1001, devices=lambda: devs,
                       start=lambda route, p, now: started.append(p))
        self.assertEqual(len(started), 1, "once per approval")

    def test_the_card_names_the_request_sealed_for_each_phone(self):
        import base64, os
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        self.c.hooks["pre_llm_call"](session_id="s8", turn_id="t8", user_message="go")
        self.c.hooks["on_session_prompt"](session_id="s8", kind="approval", prompt_id="p8", execution_generation=1,
                                          params={"command": "rm -rf ~/Downloads/hermsight-test"})
        key = os.urandom(32)
        started = []
        devs = {"phone": {"alert_key": base64.b64encode(key).decode(),
                          "live_start": {"relay": {"url": "https://relay.example", "address": "a"}}}}
        self.live.tick(self.root, self.deliver, now=2000, devices=lambda: devs,
                       start=lambda route, p, now: started.append(p))
        s = started[0]["state"]
        self.assertNotIn("_words", s)
        self.assertNotIn("hermsight-test", json.dumps(started[0]), "never in clear")
        raw = base64.urlsafe_b64decode(s["askLocked"] + "=" * (-len(s["askLocked"]) % 4))
        opened = json.loads(AESGCM(key).decrypt(raw[:12], raw[12:], b"card-words-1"))
        self.assertEqual(opened["w"], "rm -rf ~/Downloads/hermsight-test")
        self.assertEqual(len(raw), 12 + 400 + 16, "padded: the length says nothing")

    def test_a_started_card_says_allowed_then_leaves_once_the_step_ran(self):
        self.c.hooks["pre_llm_call"](session_id="s7", turn_id="t7", user_message="go")
        self.c.hooks["on_session_prompt"](session_id="s7", kind="approval", prompt_id="p7", execution_generation=1,
                                          params={"command": "rm -rf ~/Downloads/hermsight-test"})
        devs = {"phone": {"live_start": {"relay": {"url": "https://relay.example", "address": "a"}}}}
        self.live.tick(self.root, self.deliver, now=3000, devices=lambda: devs, start=lambda *a: None)
        self.route("s7")  # the phone adopted the card the computer started
        self.live.decided("s7", "p7", "once", now=3001)
        self.c.hooks["on_session_prompt_settled"](session_id="s7", kind="approval", prompt_id="p7")
        self.sent.clear()
        self.live.tick(self.root, self.deliver, now=3002)
        event, s = self.sent[-1][:2]
        self.assertEqual((event, s["answered"], s["status"]), ("update", "allowed", "Allowed"))
        self.assertNotIn("prompt", s, "no buttons once answered")
        self.c.hooks["on_tool_start"](tool_name="terminal", args={}, session_id="s7")
        self.c.hooks["post_tool_call"](tool_name="terminal", session_id="s7")
        self.live.tick(self.root, self.deliver, now=3007)
        event, s, dismiss = self.sent[-1][0], self.sent[-1][1], self.sent[-1][3]
        self.assertEqual((event, s["finished"], s["answered"]), ("end", True, "allowed"))
        self.assertLessEqual(dismiss - 3007, 5, "gone within seconds")

    def test_a_started_card_leaves_when_the_answer_was_given_somewhere_else(self):
        """Allowed in the app on another device: the phone's card must not go on asking."""
        self.c.hooks["pre_llm_call"](session_id="s9", turn_id="t9", user_message="go")
        self.c.hooks["on_session_prompt"](session_id="s9", kind="approval", prompt_id="p9", execution_generation=1,
                                          params={"command": "rm -rf ~/Downloads/hermsight-test"})
        devs = {"phone": {"live_start": {"relay": {"url": "https://relay.example", "address": "a"}}}}
        t = time.time()
        self.live.tick(self.root, self.deliver, now=t, devices=lambda: devs, start=lambda *a: None)
        self.c.hooks["on_session_prompt_settled"](session_id="s9", kind="approval", prompt_id="p9", reason="settled")
        self.live.tick(self.root, self.deliver, now=t + 10, devices=lambda: devs)
        self.route("s9")  # the phone's address for the card arrives only now
        self.sent.clear()
        self.live.tick(self.root, self.deliver, now=t + 12, devices=lambda: devs)
        event, state = self.sent[-1][0], self.sent[-1][1]
        self.assertEqual((event, state["status"], state["finished"], state["waiting"]), ("end", "Answered", True, False))

    def test_a_phone_that_hides_details_gets_a_card_without_the_words(self):
        import base64
        self.c.hooks["pre_llm_call"](session_id="s10", turn_id="t10", user_message="go")
        self.c.hooks["on_session_prompt"](session_id="s10", kind="approval", prompt_id="p10", execution_generation=1,
                                          params={"command": "rm -rf ~/Downloads/hermsight-test"})
        started = []
        devs = {"phone": {"alert_key": base64.b64encode(b"k" * 32).decode(), "preview": False,
                          "live_start": {"relay": {"url": "https://relay.example", "address": "a"}}}}
        self.live.tick(self.root, self.deliver, now=2000, devices=lambda: devs,
                       start=lambda route, p, now: started.append(p))
        self.assertNotIn("askLocked", started[0]["state"])

    def test_no_needs_your_answer_once_the_answer_is_here(self):
        self.route("s6")
        self.c.hooks["pre_llm_call"](session_id="s6", turn_id="t6", user_message="go")
        self.c.hooks["on_session_prompt"](session_id="s6", kind="approval", prompt_id="p6", execution_generation=1,
                                          params={"command": "ls"})
        self.live.tick(self.root, self.deliver, now=4000)
        self.assertTrue(self.sent[-1][1]["waiting"])
        first = self.sent[-1][1]["rev"]
        (self.root / "answers").mkdir(exist_ok=True)
        (self.root / "answers" / "p6-once.json").write_text("{}")
        try:
            n = len(self.sent)
            self.live.tick(self.root, self.deliver, now=4100)  # well past KEEP: it would have said it again
            self.assertEqual(len(self.sent), n, "a stale ask could undo the tap on the card")
        finally:
            (self.root / "answers" / "p6-once.json").unlink()
        self.live.decided("s6", "p6", "once", now=4101)
        self.c.hooks["on_session_prompt_settled"](session_id="s6", kind="approval", prompt_id="p6")
        self.live.tick(self.root, self.deliver, now=4102)
        s = self.sent[-1][1]
        self.assertEqual(s["answered"], "allowed")
        self.assertGreater(s["rev"], first, "each update newer than the last")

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
