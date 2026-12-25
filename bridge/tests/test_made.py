"""The list of what Hermes made: what gets on it, what doesn't, and what the app is told."""
import json
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import test_noticed  # noqa: E402


class Ctx(test_noticed.Ctx):
    """Hermes calls everyone who asked to hear of a step, not only the last."""

    def register_hook(self, n, f):
        self.all = {**getattr(self, "all", {})}
        self.all.setdefault(n, []).append(f)
        self.hooks[n] = lambda **kw: [g(**kw) for g in self.all[n]]


class Made(unittest.TestCase):
    def setUp(self):
        sys.argv = ["hermes", "chat"]
        with mock.patch.object(test_noticed, "Ctx", Ctx):
            self.m, self.c = test_noticed.load()
        self.home = pathlib.Path(os.environ["HERMES_HOME"])
        self.out = pathlib.Path(os.path.realpath(tempfile.mkdtemp()))
        (self.m.delivery.root() / "made.jsonl").unlink(missing_ok=True)

    def file(self, name, text="x", at=None, folder=None):
        p = (folder or self.out) / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, "utf-8")
        if at:
            os.utime(p, (at, at))
        return str(p)

    def step(self, tool, args, result, session="s1"):
        self.c.hooks["post_tool_call"](tool_name=tool, args=args, result=json.dumps(result), session_id=session)

    def answer(self, text, session="s1"):
        self.c.hooks["post_llm_call"](session_id=session, turn_id="t", assistant_response=text)

    def files(self):
        return self.c.rpc["made"]({})["files"]

    def test_a_page_it_wrote_is_listed_by_its_own_title(self):
        p = self.file("rep-run/index.html", "<html><head><title>Rep Run &amp; more</title></head></html>")
        self.step("write_file", {"path": "rep-run/index.html"}, {"resolved_path": p})
        f = self.files()[0]
        self.assertEqual((f["path"], f["title"], f["kind"], f["session_id"]), (p, "Rep Run & more", "page", "s1"))

    def test_notes_and_code_count_only_when_handed_over(self):
        md, py = self.file("notes.md"), self.file("tool.py")
        for p in (md, py):
            self.step("write_file", {"path": p}, {"resolved_path": p})
        self.assertEqual(self.files(), [])
        self.answer(f"Here it is.\n::preview{{file=\"{md}\"}}\nMEDIA:{py}")
        self.assertEqual([f["path"] for f in self.files()], [md])

    def test_what_an_answer_hands_over(self):
        a, b, c = self.file("a b.pdf"), self.file("c.png"), self.file("d.mp3")
        self.answer(f'MEDIA:"{a}" and MEDIA:{b}. Also MEDIA:`{c}`, and MEDIA:relative.png')
        self.assertEqual({f["path"] for f in self.files()}, {a, b, c})

    def test_a_picture_and_a_voice_it_made(self):
        i, s = self.file("i.png"), self.file("s.ogg")
        self.step("image_generate", {"prompt": "x"}, {"success": True, "image": i})
        self.step("image_generate", {"prompt": "x"}, {"success": True, "image": "https://x.example.com/i.png"})
        self.step("text_to_speech", {"text": "x"}, {"success": True, "file_path": s})
        self.assertEqual({f["kind"] for f in self.files()}, {"picture", "sound"})
        self.assertEqual(len(self.files()), 2)

    def test_a_write_that_failed_is_not_listed(self):
        p = self.file("x.html")
        self.step("write_file", {"path": p}, {"error": "refused", "resolved_path": p})
        self.assertEqual(self.files(), [])

    def test_its_own_keeping_and_a_projects_insides_are_not_listed(self):
        a = self.file("x/page.html", folder=self.home / "skills")
        b = self.file("node_modules/lib/demo.html")
        for p in (a, b):
            self.step("write_file", {"path": p}, {"resolved_path": p})
        self.assertEqual(self.files(), [])

    def test_what_was_there_before_the_list(self):
        p = self.file("old/index.html", "<title>Old game</title>", folder=self.home / "games")
        self.assertEqual([(f["path"], f["title"], f["session_id"]) for f in self.files()], [(p, "Old game", "")])
        os.unlink(p)
        self.assertEqual(self.files(), [])

    def test_newest_first_once_each_and_without_what_is_gone(self):
        a, b, c = self.file("a.html", at=1000), self.file("b.html", at=3000), self.file("c.html", at=2000)
        for p in (a, b, c, a):
            self.step("write_file", {"path": p}, {"resolved_path": p})
        os.unlink(c)
        self.assertEqual([f["path"] for f in self.files()], [b, a])

    def test_a_deleted_chat_leaves_the_file_without_its_name(self):
        p = self.file("a.html")
        self.step("write_file", {"path": p}, {"resolved_path": p})
        self.c.hooks["on_session_delete"](session_id="s1")
        self.assertEqual([f["session_id"] for f in self.files()], [""])

    def test_it_is_short_and_private(self):
        made = self.m.made
        for i in range(made.KEPT + 5):
            made.note(self.m.delivery.root(), self.home, [str(self.out / f"{i}.html")], "s")
        p = self.m.delivery.root() / "made.jsonl"
        self.assertEqual(len(p.read_text().splitlines()), made.KEPT)
        if os.name != "nt":
            self.assertEqual(p.stat().st_mode & 0o777, 0o600)

    def test_a_broken_step_never_stops_hermes(self):
        for args, result in ((None, None), ("x", "not json"), ({}, [1]), ({"path": 5}, {"resolved_path": 7})):
            self.c.hooks["post_tool_call"](tool_name="write_file", args=args, result=result, session_id=None)
        self.assertEqual(self.files(), [])


if __name__ == "__main__":
    unittest.main()
