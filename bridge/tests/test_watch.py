import importlib.util
import json
import pathlib
import sys
import tempfile
import unittest

P = pathlib.Path(__file__).parents[1] / "hermsight-push"
def load(n):
    s = importlib.util.spec_from_file_location(n, P / f"{n}.py")
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m
W, D = load("watch"), load("delivery")


class T(unittest.TestCase):
    def test_vectors(self):
        for v in json.loads((pathlib.Path(__file__).parent / "watch_vectors.json").read_text()):
            with self.subTest(v["name"]):
                self.assertEqual([t for _, t in W.hits(v["rule"], v["old"], v["new"], v.get("edits"), v.get("now"))], v["want"])

    def test_watcher(self):
        root = pathlib.Path(tempfile.mkdtemp())
        (root / "boards").mkdir()
        got = []
        f = root / "boards" / "jobs.json"

        def put(*rows):
            import os, time
            f.write_text(json.dumps({"title": "Jobs", "updated_at": put.n, "widgets": [{"id": "t", "type": "table", "columns": ["c", "s"], "rows": [{"id": a, "c": a, "s": b} for a, b in rows]}]}))
            put.n += 60
            os.utime(f, (put.n, put.n))
        put.n = 1800000000
        (root / "app.json").write_text(json.dumps({"rules": [{"id": "r1", "board": "jobs", "kind": "equals", "widget": "t", "field": "s", "value": "Offer"}, "junk", {"board": "other", "kind": "changed"}]}))
        w = W.Watcher(root, got.append, D._write)
        put(("A", "Applied"))
        self.assertEqual(w.check(), 0)
        put(("A", "Offer"))
        self.assertEqual(w.check(), 1)
        self.assertEqual(w.check(), 0)
        self.assertEqual(got[0]["board_id"], "jobs")
        self.assertEqual(got[0]["body"], "A: Offer")
        self.assertEqual(got[0]["kind"], "board")
        put(("A", "Offer"), ("B", "Applied"))
        self.assertEqual(w.check(), 0)
        # A change made while the Mac was off is still noticed after a restart.
        put(("A", "Offer"), ("B", "Offer"))
        self.assertEqual(W.Watcher(root, got.append, D._write).check(), 1)
        self.assertEqual(W.Watcher(root, got.append, D._write).check(), 0)
        f.write_text('{"half')
        self.assertEqual(w.check(), 0)
        put(("A", "Offer"), ("B", "Offer"), ("C", "Offer"))
        self.assertEqual(w.check(), 1)
        (root / "app.json").write_text("broken")
        put(("D", "Offer"))
        self.assertEqual(w.check(), 0)

    def test_watches_what_hermes_saved(self):
        """An alert Hermes made is watched before the phone has opened and seen it."""
        import os
        root = pathlib.Path(tempfile.mkdtemp())
        (root / "boards").mkdir()
        got = []
        f = root / "boards" / "jobs.json"

        def put(n, status):
            f.write_text(json.dumps({"title": "Jobs", "updated_at": n, "widgets": [{"id": "t", "type": "table", "columns": ["c", "s"], "rows": [{"id": "A", "c": "A", "s": status}]}]}))
            os.utime(f, (n, n))
        rule = {"board": "jobs", "kind": "equals", "widget": "t", "field": "s", "updatedAt": "2026-12-01T10:00:00Z"}
        mine = [{**rule, "id": "phone", "value": "Rejected"}, {**rule, "id": "off", "value": "Offer", "enabled": False}]
        (root / "app.json").write_text(json.dumps({"rules": mine, "active": ["phone"]}))
        (root / "from-hermes.json").write_text(json.dumps({"rules": [{**rule, "id": "hermes", "value": "Offer"}]}))
        w = W.Watcher(root, got.append, D._write)
        put(1800000000, "Applied")
        self.assertEqual(w.check(), 0)
        put(1800000060, "Offer")
        self.assertEqual(w.check(), 1)
        self.assertEqual([e["body"] for e in got], ["A: Offer"])

    def test_ntfy_opens_the_board(self):
        sent = []
        D._post = lambda u, d, h: sent.append(json.loads(d)) or 200
        D.send_ntfy({"ntfy": {"topic": "hermsight-abcdefgh1234", "contents": True}}, {"id": "1", "kind": "board", "title": "Jobs", "body": "x", "board_id": "job-search"})
        self.assertEqual(sent[0]["click"], "handheldforhermes://board/job-search")


unittest.main()
