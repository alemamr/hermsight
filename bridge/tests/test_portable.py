"""What differs on Windows: no fcntl, text files that aren't UTF-8 unless asked, no time zone list."""
import builtins
import importlib.util
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import time
import types
import unittest
from datetime import datetime, timezone
from unittest import mock

PLUGIN = pathlib.Path(__file__).parents[1] / "hermsight-push"


def load_without_fcntl(home):
    real = builtins.__import__
    msvcrt = types.ModuleType("msvcrt")
    msvcrt.LK_NBLCK, msvcrt.held = 2, set()

    def locking(fd, mode, size):
        key = os.fstat(fd).st_ino
        if key in msvcrt.held:
            raise OSError("busy")
        msvcrt.held.add(key)

    msvcrt.locking = locking

    def fake(name, *a, **k):
        if name == "fcntl":
            raise ImportError(name)
        return msvcrt if name == "msvcrt" else real(name, *a, **k)

    with mock.patch("builtins.__import__", fake):
        spec = importlib.util.spec_from_file_location("delivery_windows", PLUGIN / "delivery.py")
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
    m.home = lambda: pathlib.Path(home)
    return m, msvcrt


class Portable(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp()
        self.d, self.msvcrt = load_without_fcntl(self.home)

    def test_records_without_fcntl(self):
        e = self.d.record({"kind": "done", "title": "Fertig ✓ 完了", "body": "😀", "session_id": "s"})
        self.msvcrt.held.clear()
        log = (pathlib.Path(self.home) / "hermsight" / "inbox.jsonl").read_text("utf-8")
        self.assertEqual(json.loads(log)["title"], "Fertig ✓ 完了")
        self.assertTrue((pathlib.Path(self.home) / "hermsight" / "spool" / f"{e['id']}.json").exists())

    def test_tidies_without_fcntl(self):
        self.d.record({"kind": "done", "title": "a", "body": "", "session_id": "s"})
        self.msvcrt.held.clear()
        self.d.tidy(time.time() + 20 * 86400)
        self.assertEqual((pathlib.Path(self.home) / "hermsight" / "inbox.jsonl").read_text("utf-8"), "")

    def test_only_one_worker(self):
        with open(pathlib.Path(self.home) / "lock", "w") as a:
            self.d._lock(a)
            with self.assertRaises(OSError):
                self.d._lock(a)

    def test_quiet_hours_without_a_time_zone_list(self):
        phone = {"timezone": "Nowhere/Nothing", "utc_offset": -420, "quiet": {"from": 23, "to": 7}}
        at = lambda h: datetime(2026, 1, 1, h, tzinfo=timezone.utc)
        self.assertTrue(self.d._quiet(phone, at(8)))    # 01:00 there
        self.assertFalse(self.d._quiet(phone, at(20)))  # 13:00 there
        self.assertFalse(self.d._quiet({**phone, "utc_offset": "nonsense"}, at(8)))

    def test_a_damaged_file_does_not_hold_up_the_rest(self):
        spool = self.d.root() / "spool"
        (self.d.root() / "devices" / "p.json").write_text(json.dumps({"min_seconds": "x", "ntfy": {"enabled": True}}))
        for i, bad in enumerate(['[]', '{"event":{}}', '{"event":{"id":1,"kind":"done"}}', 'nope', '"x"',
                                 '{"event":{"id":"a","kind":"done"},"created":"x","next":0,"tries":0,"done":[]}',
                                 '{"event":{"id":"a","kind":"done"},"created":1,"next":0,"tries":0,"done":{}}']):
            (spool / f"0{i}.json").write_text(bad)
        self.d.record({"kind": "done", "title": "good", "body": "", "session_id": "s", "seconds": 5})
        self.msvcrt.held.clear()
        self.d.process_spool()
        left = list(spool.glob("*.json"))
        self.assertEqual(len(left), 1)  # only the good one, waiting to be tried again
        self.assertEqual(json.loads(left[0].read_text("utf-8"))["event"]["title"], "good")

    def test_odd_requests(self):
        for i, bad in enumerate(["[]", "7", '"x"', "{", '{"device":[]}']):
            (self.d.root() / "requests" / f"{i}0000000-0000-0000-0000-000000000000.json").write_text(bad)
        self.d.process_requests()
        answers = [json.loads(p.read_text("utf-8")) for p in (self.d.root() / "requests").glob("*.result")]
        self.assertEqual(len(answers), 5)
        self.assertTrue(all(a["ok"] is False for a in answers))

    def test_prints_the_code_on_a_console_that_is_not_utf8(self):
        script = (
            "import sys, types, pathlib; p = types.ModuleType('t'); p.__path__ = [sys.argv[1]]; sys.modules['t'] = p\n"
            "from t import pair\n"
            "pair.check = lambda: (pair.done('✓ ready'), pair.say(pair.qr.terminal(pair.qr.encode('handheldforhermes://pair'))), 0)[2]\n"
            "raise SystemExit(pair.main(types.SimpleNamespace(action='check')))\n")
        env = {**os.environ, "PYTHONIOENCODING": "cp1252", "PYTHONDONTWRITEBYTECODE": "1", "HERMES_HOME": self.home}
        r = subprocess.run([sys.executable, "-c", script, str(PLUGIN)], env=env, capture_output=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr.decode("utf-8", "replace"))
        self.assertIn("█", r.stdout.decode("utf-8"))


if __name__ == "__main__":
    unittest.main()
