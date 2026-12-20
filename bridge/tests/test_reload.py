"""Hermes reloads every plugin when any one changes, possibly mid-task. Nothing may be lost or sent twice."""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

os.environ["HERMES_HOME"] = tempfile.mkdtemp()
P = pathlib.Path(__file__).parents[1] / "hermsight-push"
got, crashed = [], []
threading.excepthook = lambda a: crashed.append(a.exc_value)


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        got.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()


srv = HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()


class Ctx:
    def __init__(self):
        self.hooks, self.bye, self.cli, self.skills = {}, [], {}, {}

    def register_hook(self, n, f):
        self.hooks[n] = f

    def register_cli_command(self, n, h, s, r):
        self.cli[n] = (s, r)

    def register_skill(self, n, p, d):
        self.skills[n] = (p, d)

    def on_unload(self, f):
        self.bye.append(f)

    def unload(self):
        for f in self.bye:
            f()


def load():
    for n in [x for x in sys.modules if x == "tp" or x.startswith("tp.")]:
        del sys.modules[n]
    s = importlib.util.spec_from_file_location("tp", P / "__init__.py", submodule_search_locations=[str(P)])
    m = importlib.util.module_from_spec(s)
    sys.modules["tp"] = m
    s.loader.exec_module(m)
    c = Ctx()
    m.register(c)
    return m, c


def workers():
    return sum(t.name == "hermsight-push" for t in threading.enumerate())


class T(unittest.TestCase):
    def test_reload_in_the_middle_of_a_task(self):
        sys.argv = ["hermes", "gateway", "run", "--external-supervisor"]
        m, c = load()
        (m.delivery.root() / "devices" / "p.json").write_text(json.dumps({"ntfy": {"enabled": True, "server": f"http://127.0.0.1:{srv.server_port}", "topic": "hermsight-abcdefgh1234", "contents": True}, "quiet": {"on": False}}))
        c.hooks["pre_llm_call"](session_id="s", turn_id="t", user_message="Find jobs")
        for _ in range(4):
            c.unload()
            m, c = load()
        c.hooks["post_llm_call"](session_id="s", turn_id="t", assistant_response="Found 3")
        c.hooks["on_session_end"](session_id="s", turn_id="t", completed=True)
        end = time.time() + 12
        while not got and time.time() < end:
            time.sleep(.1)
        self.assertEqual([x["message"] for x in got], ["Found 3"])
        time.sleep(6)
        self.assertEqual(len(got), 1)
        self.assertEqual(workers(), 1, "old workers must leave")
        c.unload()
        end = time.time() + 6
        while workers() and time.time() < end:
            time.sleep(.1)
        self.assertEqual(workers(), 0)
        self.assertEqual(crashed, [])

    def test_short_commands_never_send(self):
        for argv in (["hermes", "hermsight"], ["hermes", "gateway", "status"], ["hermes", "plugins", "list"], ["hermes", "chat"]):
            sys.argv = argv
            n = workers()
            _, c = load()
            self.assertEqual(workers(), n, argv)
            self.assertIn("hermsight", c.cli)

    def test_brings_the_board_skill(self):
        sys.argv = ["hermes", "chat"]
        m, c = load()
        p, d = c.skills["hermsight-boards"]
        self.assertTrue(p.exists())
        self.assertIn("dashboard", d)
        old = m.delivery.home() / "skills/productivity/hermsight-boards"
        old.mkdir(parents=True)
        (old / "SKILL.md").write_text("x")
        self.assertEqual(load()[1].skills, {}, "not listed twice")
        Ctx.register_skill, keep = None, Ctx.register_skill
        (old / "SKILL.md").unlink()
        self.assertIn("hermsight", load()[1].cli, "an older Hermes still works")
        Ctx.register_skill = keep


unittest.main()
