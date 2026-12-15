"""Boards are written by an agent that reads the open web. Nothing in one may stop the alerts."""
import importlib.util
import json
import pathlib
import random
import unittest
P = pathlib.Path(__file__).parents[1] / "hermsight-push"
def load(n):
    s = importlib.util.spec_from_file_location("h" + n, P / f"{n}.py")
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m
W, Q = load("watch"), load("qr")
ODD = [None, True, False, 0, -1, 1e308, float("inf"), float("nan"), 10**400, "", "\0", "é😀", "$1,1,1", "1.2.3", "--5", "9" * 5000, [], {}, [[]], {"id": None}, {"label": 3}, [1, None, "a"]]


class T(unittest.TestCase):
    def test_boards(self):
        r = random.Random(7)

        def v(d=0):
            if d > 3 or r.random() < .6:
                return r.choice(ODD)
            if r.random() < .5:
                return [v(d + 1) for _ in range(r.randrange(4))]
            return {r.choice(["id", "type", "title", "items", "rows", "columns", "key", "label", "value", "done", "text", "detail", "total"]): v(d + 1) for _ in range(r.randrange(5))}
        prev = None
        for _ in range(6000):
            b = {"title": v(), "updated_at": v(), "widgets": r.choice([v(), [{**(x if isinstance(x := v(), dict) else {}), "type": r.choice(["stats", "table", "kanban", "list", "checklist", "timeline", "progress", "chart", "x", None]), "items": v(), "rows": v(), "columns": v(), "id": v()} for _ in range(3)]])}
            for k in ("new_item", "equals", "below", "above", "changed", "stale", "x", None):
                W.hits({"id": "r", "kind": k, "number": v(), "field": r.choice(["value", "done", "", None, 3]), "value": v(), "widget": r.choice(["", "x", None]), "item": v()}, prev, b, v() if r.random() < .5 else None, 1e9)
            prev = b

    def test_qr(self):
        r = random.Random(3)
        for _ in range(60):
            Q.svg(Q.encode("".join(chr(r.randrange(32, 0x2000)) for _ in range(r.randrange(0, 180)))))
        with self.assertRaises(ValueError):
            Q.encode("x" * 5000)


unittest.main()
