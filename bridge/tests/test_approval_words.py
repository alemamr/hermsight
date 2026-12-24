"""An approval's alert carries enough of a script to say what it does, and what the person had asked for."""
import json
import os
import tempfile
import unittest

os.environ.setdefault("HERMES_HOME", tempfile.mkdtemp())
from test_live import load  # noqa: E402  the same stand-in for Hermes

LONG = "execute_code <<'PY'\n" + "\n".join(f"import module_{i}" for i in range(80)) + """
OUT = "/home/sam/Documents/banks.csv"
r = requests.get("https://www.bluevine.com/fees")
total = 1 + 1
with open(OUT, "w") as f:
    f.write(r.text)
os.remove("/home/sam/old.csv")
PY"""


class T(unittest.TestCase):
    def setUp(self):
        self.m, self.c = load()

    def test_a_long_script_keeps_the_lines_that_touch_something(self):
        g = self.m._gist(LONG, 1200)
        self.assertLessEqual(len(g), 1200)
        self.assertTrue(g.startswith("execute_code <<'PY'\n"))
        for part in ("banks.csv", "bluevine.com", 'open(OUT, "w")', "os.remove"):
            self.assertIn(part, g)
        self.assertNotIn("import module_3", g)

    def test_a_short_command_is_left_alone(self):
        self.assertEqual(self.m._gist("rm -rf ~/x", 200), "rm -rf ~/x")

    def test_it_never_goes_over_the_limit(self):
        for n in (30, 200, 400):
            self.assertLessEqual(len(self.m._gist(LONG, n)), n)
        self.assertLessEqual(len(self.m._gist("x" * 5000, 200)), 200)

    def test_what_was_asked_is_the_first_line_of_that_chat_only(self):
        self.c.hooks["pre_llm_call"](session_id="a", turn_id="1", user_message="\nCompare banks\nwith details")
        self.c.hooks["pre_llm_call"](session_id="b", turn_id="2", user_message="Something else")
        self.assertEqual(self.m._asked_for("a"), "Compare banks")
        self.assertEqual(self.m._asked_for("zz"), "")

    def test_a_sealed_alert_stays_small_enough_for_apple(self):
        import base64
        import sys
        d = sys.modules["tl.delivery"]
        e = {"id": "1", "kind": "approval", "title": "Approval needed", "body": self.m._gist(LONG + "é" * 3000, 1200),
             "about": "Compare banks", "session_id": "a", "prompt_id": "p", "generation": 1}
        s = d.seal({"alert_key": base64.b64encode(b"k" * 32).decode(), "preview": True}, e)
        self.assertLess(len(s), 3500)
        self.assertNotIn("about", json.dumps(d.message({"preview": False}, e)))

    def test_a_task_that_ran_out_of_memory_says_so(self):
        import sys
        d, h = sys.modules["tl.delivery"], self.c.hooks
        seen = []
        d.record, keep = lambda e, log=True: seen.append(e) or e, d.record
        try:
            low = {"message": "oMLX prefill memory guard rejected this prompt"}
            h["pre_llm_call"](session_id="a", turn_id="1", user_message="Compare banks")
            h["api_request_error"](session_id="a", retry_count=2, max_retries=3, error=low)
            h["on_session_end"](session_id="a", turn_id="1", failed=True)
            self.assertIn("ran out of memory", seen[-1]["body"])
            # One that got through afterwards is not blamed for a later failure.
            h["pre_llm_call"](session_id="a", turn_id="2", user_message="Again")
            h["api_request_error"](session_id="a", retry_count=0, max_retries=3, error=low)
            h["post_api_request"](session_id="a")
            h["on_session_end"](session_id="a", turn_id="2", failed=True)
            self.assertNotIn("memory", seen[-1]["body"])
        finally:
            d.record = keep


if __name__ == "__main__":
    unittest.main()
