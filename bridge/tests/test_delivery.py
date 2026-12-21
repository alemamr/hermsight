import importlib.util
import json
import os
import pathlib
import tempfile
import threading
import time
import unittest
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from unittest import mock

os.environ["HERMES_HOME"] = tempfile.mkdtemp()
spec = importlib.util.spec_from_file_location("delivery", pathlib.Path(__file__).parents[1] / "hermsight-push/delivery.py")
D = importlib.util.module_from_spec(spec)
spec.loader.exec_module(D)
D.home = lambda: pathlib.Path(os.environ["HERMES_HOME"])
got, fail = [], [0]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if fail[0]:
            fail[0] -= 1
            self.send_response(503)
        else:
            got.append(body)
            self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()


srv = HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()


def device(**k):
    return {"ntfy": {"enabled": True, "server": f"http://127.0.0.1:{srv.server_port}", "topic": "hermsight-abcdefgh1234", "contents": True}, "kinds": {}, "preview": True, "timezone": "UTC",
            "quiet": {"on": False}, **k}


class T(unittest.TestCase):
    def assertPrivate(self, path):
        if os.name == "posix":  # Windows has no owner-only mode; the profile folder is private there
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertTrue(path.exists())

    def setUp(self):
        got.clear()
        fail[0] = 0
        for p in D.root().rglob("*"):
            if p.is_file():
                p.unlink()

    def add(self, name="phone", **k):
        (D.root() / "devices" / f"{name}.json").write_text(json.dumps(device(**k)))

    def spool(self):
        return list((D.root() / "spool").glob("*.json"))

    def test_an_alert_left_by_another_program_goes_out_at_once(self):
        self.add()
        stop = D.start_worker()
        try:
            time.sleep(3)  # it has looked, found nothing, and would next look in half a minute
            e = {"id": "c" * 32, "kind": "approval", "title": "T", "body": "B"}
            D._write(D.root() / "spool" / "c.json", {"event": e, "created": time.time(), "tries": 0, "next": 0, "done": []})
            end = time.time() + 6
            while not got and time.time() < end:
                time.sleep(0.1)
            self.assertEqual(len(got), 1)
        finally:
            stop.set()
            time.sleep(2.5)

    # On 2026-12-20 a phone that was set up again left its first record behind, and every alert rang twice.
    def test_one_phone_registered_twice_gets_one_alert(self):
        self.add("first")
        old = D.root() / "devices" / "first.json"
        os.utime(old, (time.time() - 86400, time.time() - 86400))
        self.add("again")
        e = D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        D.process_spool()
        self.assertEqual(len(got), 1)
        self.assertEqual(list(D.devices()), ["again"])
        self.assertFalse(old.exists())
        kept = D.root() / "devices-retired" / "first.json"
        self.assertTrue(kept.exists(), "the older record is moved aside, never deleted")
        self.assertPrivate(kept)
        rows = [json.loads(x) for x in (D.root() / "sent.jsonl").read_text().splitlines()]
        self.assertEqual([(r["id"], r["device"], r["result"]) for r in rows], [(e["id"], "again", "sent")])
        D.tidy(time.time() + 13 * 86400)
        self.assertTrue(kept.exists(), "kept for two weeks, in case it is wanted")
        D.tidy(time.time() + 15 * 86400)
        self.assertFalse(kept.exists(), "then it goes, with the old alert key in it")

    def test_a_record_that_comes_back_is_still_sent_to_once(self):
        # Two records for one phone that are both in use, as when the old one is written again before it is moved.
        self.add("a")
        self.add("b")
        D.record({"kind": "done", "title": "T", "body": "B"})
        with mock.patch.object(D, "devices", lambda: {"a": device(), "b": device()}):
            D.process_spool()
        self.assertEqual(len(got), 1)
        rows = [json.loads(x)["result"] for x in (D.root() / "sent.jsonl").read_text().splitlines()]
        self.assertEqual(sorted(rows), ["same", "sent"])

    def test_two_phones_each_get_theirs(self):
        self.add("one")
        self.add("two", ntfy={"enabled": True, "server": f"http://127.0.0.1:{srv.server_port}",
                              "topic": "hermsight-zyxwvut98765", "contents": True})
        D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        self.assertEqual(len(got), 2)
        self.assertEqual(sorted(D.devices()), ["one", "two"])

    def test_logs_then_sends_once(self):
        self.add()
        D.record({"kind": "done", "title": "T", "body": "B", "session_id": "local-1/2"})
        self.assertEqual(len((D.root() / "inbox.jsonl").read_text().splitlines()), 1)
        D.process_spool()
        D.process_spool()
        self.assertEqual(len(got), 1)
        self.assertEqual(got[0]["click"], "hermsight://session/local-1%2F2")
        self.assertFalse(self.spool())

    def test_retries_until_it_works(self):
        self.add()
        fail[0] = 2
        D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        self.assertEqual(len(got), 0)
        self.assertEqual(len(self.spool()), 1)
        D.process_spool()
        self.assertEqual(fail[0], 1, "must wait for the backoff")
        D.process_spool(time.time() + 6)
        D.process_spool(time.time() + 60)
        self.assertEqual(len(got), 1)
        self.assertFalse(self.spool())

    def test_one_broken_device_does_not_resend_to_the_other(self):
        self.add("a")
        self.add("b", ntfy={"enabled": True, "server": "http://127.0.0.1:1", "topic": "hermsight-abcdefgh1234"})
        D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        D.process_spool(time.time() + 100)
        self.assertEqual(len(got), 1)

    def test_stale_approvals_are_dropped(self):
        self.add(ntfy={"enabled": True, "server": "http://127.0.0.1:1", "topic": "hermsight-abcdefgh1234"})
        D.record({"kind": "approval", "title": "T", "body": "B"})
        D.process_spool()
        D.process_spool(time.time() + 700)
        self.assertFalse(self.spool())

    def test_survives_restart_and_garbage(self):
        self.add()
        D.record({"kind": "done", "title": "T", "body": "B"})
        (D.root() / "spool/bad.json").write_text("{oops")
        (D.root() / "devices/bad.json").write_text("nope")
        D.process_spool()
        self.assertEqual(len(got), 1)
        self.assertFalse(self.spool())

    def test_preferences(self):
        noon, night = datetime(2026, 1, 1, 12, tzinfo=timezone.utc), datetime(2026, 1, 1, 2, tzinfo=timezone.utc)
        d = device(quiet={"from": 23, "to": 7}, min_seconds=30, kinds={"cron": False})
        self.assertFalse(D.wants(device(quiet={"on": False}), {"kind": "cron", "silent": True}, noon))
        self.assertTrue(D.wants(d, {"kind": "done", "seconds": 40}, noon))
        self.assertFalse(D.wants(d, {"kind": "done", "seconds": 40}, night))
        self.assertFalse(D.wants(d, {"kind": "done", "seconds": 5}, noon))
        self.assertFalse(D.wants(d, {"kind": "cron"}, noon))
        self.assertTrue(D.wants(d, {"kind": "approval"}, night))
        self.assertFalse(D.wants(device(kinds={"approval": False}), {"kind": "question"}, noon))

    def test_quiet_hours_are_on_unless_turned_off(self):
        night, noon = datetime(2026, 1, 1, 23, 30, tzinfo=timezone.utc), datetime(2026, 1, 1, 12, tzinfo=timezone.utc)
        d = {k: v for k, v in device().items() if k != "quiet"}  # an app that never said: 10 PM to 7 AM there
        self.assertEqual(D.decide(d, {"kind": "cron"}, night), "held")
        self.assertEqual(D.decide(d, {"kind": "cron"}, noon), "send")
        self.assertEqual(D.decide(d, {"kind": "approval"}, night), "send", "approvals still ring")
        self.assertEqual(D.decide(d, {"kind": "note", "ask": True}, night), "send", "so do questions")
        self.assertEqual(D.decide(device(quiet={"on": False, "from": 22, "to": 7}), {"kind": "cron"}, night), "send")
        self.assertEqual(D.decide(device(quiet={"from": 1, "to": 5}), {"kind": "cron"}, night), "send")
        # The app always says how far the phone is from UTC as well, for a computer with no time zone list.
        ny = {**d, "timezone": "America/New_York", "utc_offset": -300}
        self.assertEqual(D.decide(ny, {"kind": "cron"}, datetime(2026, 1, 1, 23, 30, tzinfo=timezone.utc)), "send",
                         "6:30 PM there")

    def test_quiet_hours_follow_the_phone_on_a_computer_with_no_time_zone_list(self):
        # Windows has no time zone data unless a package brings it, so "America/New_York" can't be looked up there.
        # CI on Windows caught a phone in New York being treated as if it were in London.
        import zoneinfo
        d = {**device(), "quiet": {"from": 22, "to": 7}, "timezone": "America/New_York", "utc_offset": -300}
        with mock.patch.object(zoneinfo, "ZoneInfo", side_effect=zoneinfo.ZoneInfoNotFoundError("none")):
            self.assertEqual(D.decide(d, {"kind": "cron"}, datetime(2026, 1, 1, 23, 30, tzinfo=timezone.utc)), "send")
            self.assertEqual(D.decide(d, {"kind": "cron"}, datetime(2026, 1, 2, 4, 30, tzinfo=timezone.utc)), "held")

    def test_how_often_each_automation_rings(self):
        noon = datetime(2026, 1, 1, 12, tzinfo=timezone.utc)
        run, same = {"kind": "cron", "job_id": "j"}, {"kind": "cron", "job_id": "j", "same": True}
        broke = {"kind": "failed", "job_id": "j"}
        mode = lambda m: device(quiet={"on": False}, jobs={"j": m})
        self.assertEqual([D.decide(mode("every"), e, noon) for e in (run, same, broke)], ["send", "send", "send"])
        self.assertEqual([D.decide(mode("changed"), e, noon) for e in (run, same, broke)], ["send", "silent", "send"])
        self.assertEqual([D.decide(mode("failures"), e, noon) for e in (run, same, broke)], ["off", "off", "send"])
        self.assertEqual([D.decide(mode("never"), e, noon) for e in (run, same, broke)], ["off", "off", "off"])
        self.assertEqual(D.decide(mode(False), run, noon), "off", "an app from before the choice")
        # Nothing chosen: an automation that runs many times a day says only what is new.
        auto = device(quiet={"on": False})
        self.assertEqual(D.decide(auto, {**same, "often": True}, noon), "silent")
        self.assertEqual(D.decide(auto, {**run, "often": True}, noon), "send")
        self.assertEqual(D.decide(auto, same, noon), "send", "a daily job says what it found every day")
        # A board that keeps itself up to date changes the board, not the phone.
        self.assertEqual(D.decide(auto, {"kind": "cron", "job_id": "b", "silent": True}, noon), "silent")
        self.assertEqual(D.decide(auto, {"kind": "failed", "job_id": "b", "silent": True}, noon), "send")

    def test_a_night_of_results_is_one_line_in_the_morning(self):
        h = datetime.now(timezone.utc).hour
        self.add(quiet={"from": h, "to": (h + 1) % 24})
        for kind in ("cron", "cron", "failed", "done"):
            D.record({"kind": kind, "title": "SECRET", "body": "SECRET", "job_id": "j"})
        D.record({"kind": "approval", "title": "Approve?", "body": "x"})
        D.process_spool()
        self.assertEqual(len(got), 1, "only the approval rang")
        self.assertEqual(got[0]["title"], "Approve?")
        self.assertEqual([o["result"] for o in self.outcomes()].count("held"), 4)
        D.process_spool()
        self.assertEqual(len(got), 1, "nothing more while it is still night")
        self.add(quiet={"from": (h + 2) % 24, "to": (h + 3) % 24})  # morning
        D.process_spool()
        D.process_spool()
        D.process_spool()
        self.assertEqual(len(got), 2, "one line, said once")
        self.assertEqual(got[1]["title"], "While you were away")
        self.assertEqual(got[1]["message"], "4 results came in overnight, 1 failed. They’re in Today.")
        self.assertNotIn("SECRET", json.dumps(got[1]))
        self.assertNotIn("SECRET", (D.root() / "held.json").read_text())

    def test_the_morning_line_goes_only_to_the_phone_that_was_quiet(self):
        h = datetime.now(timezone.utc).hour
        self.add("sleepy", quiet={"from": h, "to": (h + 1) % 24})
        self.add("awake", quiet={"on": False}, ntfy={"enabled": True, "server": f"http://127.0.0.1:{srv.server_port}",
                                                     "topic": "hermsight-awakephone", "contents": True})
        D.record({"kind": "cron", "title": "Orders", "body": "2 new"})
        D.process_spool()
        self.assertEqual([g["topic"] for g in got], ["hermsight-awakephone"])
        self.add("sleepy", quiet={"from": (h + 2) % 24, "to": (h + 3) % 24})
        D.process_spool()
        D.process_spool()
        self.assertEqual([g["topic"] for g in got], ["hermsight-awakephone", "hermsight-abcdefgh1234"])
        self.assertEqual(got[1]["message"], "1 result came in overnight. It’s in Today.")

    def test_previews_off_hides_content(self):
        self.add(preview=False)
        D.record({"kind": "done", "title": "Secret", "body": "private"})
        D.process_spool()
        self.assertNotIn("Secret", json.dumps(got))
        self.assertNotIn("private", json.dumps(got))

    def test_refuses_plain_http_and_bad_topics(self):
        for n in ({"enabled": True, "server": "http://example.com", "topic": "hermsight-abcdefgh1234"}, {"enabled": True, "server": "https://ntfy.sh", "topic": "../x"}):
            with self.assertRaises(ValueError):
                D.send_ntfy(device(ntfy=n), {"kind": "test", "id": "1"})

    def test_test_button(self):
        self.add()
        rid = "0" * 8 + "-0000-0000-0000-" + "0" * 12
        (D.root() / f"requests/{rid}.json").write_text('{"type":"test","device":"phone"}')
        (D.root() / "requests/not-an-id.json").write_text("{}")
        D.process_requests()
        self.assertEqual(json.loads((D.root() / f"requests/{rid}.result").read_text())["ok"], True)
        self.assertEqual(len(got), 1)

    def test_apns_request(self):
        (D.root() / "apns.json").write_text(json.dumps({"key_path": "x", "key_id": "K", "team_id": "T"}))
        d = device(apns={"token": "ab" * 32, "environment": "sandbox", "topic": "app.hermsight.ios"})
        e = {"id": "e1", "kind": "approval", "title": 'say "hi"', "body": "a\nb", "session_id": "s", "prompt_id": "p", "generation": 3}
        http2 = mock.Mock()
        with mock.patch.object(D, "_apns_token", return_value="JWT"), mock.patch.object(D, "h2", http2):
            http2.post.return_value = (200, b"")
            D.send(d, e)
            host, path, headers, body = http2.post.call_args[0][:4]
            self.assertEqual((host, path), ("api.sandbox.push.apple.com", "/3/device/" + "ab" * 32))
            self.assertEqual(headers["authorization"], "bearer JWT")
            self.assertEqual(json.loads(body)["aps"]["alert"]["title"], 'say "hi"')
            self.assertEqual(got, [], "ntfy is only the fallback")
            http2.post.return_value = (410, b'{"reason":"Unregistered"}')
            D.send(d, e)
            self.assertEqual(len(got), 1)
        p = D.apns_payload(d, e)
        self.assertEqual((p["prompt"], p["generation"], p["aps"]["category"]), ("p", 3, "approval"))
        # With a Lock Screen card to ask on, the alert only waits quietly: no sound, no buttons, not time sensitive.
        q = D.apns_payload({**d, "live_start": {"relay": {}}}, e)["aps"]
        self.assertEqual((q["interruption-level"], "sound" in q, q.get("category") or ""), ("passive", False, ""))
        loud = D.apns_payload({**d, "live_start": {"relay": {}}}, {**e, "loud": True})["aps"]
        self.assertEqual((loud["interruption-level"], loud["category"]), ("time-sensitive", "approval"))
        # A scheduled result offers "Fewer alerts like this", and stacks with that automation's other alerts.
        r = D.apns_payload(d, {"id": "e2", "kind": "cron", "title": "Price watch", "body": "$479", "job_id": "j1"})
        self.assertEqual((r["aps"]["category"], r["aps"]["thread-id"], r["job"]), ("result", "j1", "j1"))

    def test_log_is_trimmed(self):
        with mock.patch.object(D, "LOG_MAX", 2000), mock.patch.object(D, "LOG_KEEP", 3):
            for i in range(40):
                D.record({"kind": "done", "title": str(i), "body": "x" * 50})
        lines = (D.root() / "inbox.jsonl").read_text().splitlines()
        self.assertLess(len(lines), 20)
        self.assertEqual(json.loads(lines[-1])["title"], "39")

    def test_concurrent_records(self):
        ts = [threading.Thread(target=lambda: [D.record({"kind": "done", "title": "t", "body": "é" * 500}) for _ in range(10)]) for _ in range(8)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        self.assertEqual(len([json.loads(x) for x in (D.root() / "inbox.jsonl").read_text().splitlines()]), 80)

    def test_text(self):
        self.assertEqual(D.plain("# Hi\n\n**bold** [a](http://x)\n\n|a|b|\n|---|---|\n|1|2|\n```py\ncode\n```"), "Hi bold a a b 1 2")
        self.assertEqual(D.headline("Update my “Job search” dashboard at ~/x", False), "Job search")
        self.assertEqual(D.headline("", True), "Automation finished")

    def relay(self, **k):
        return {"url": f"http://127.0.0.1:{srv.server_port}", "address": "addr", **k}

    def test_relay_gets_only_a_locked_alert(self):
        self.add(ntfy={"enabled": False}, relay=self.relay())
        D.record({"kind": "approval", "title": "Approval needed", "body": "rm -rf secret", "session_id": "s1", "prompt_id": "p1", "generation": 3})
        with mock.patch.object(D, "seal", lambda d, e: "QUJD"):
            D.process_spool()
        # The sealed alert, and in clear only what answering it needs: its buttons and which request it is.
        self.assertEqual(sorted(got[0]), ["category", "data", "generation", "id", "prompt", "session", "to", "ttl",
                                          "urgent"])
        self.assertEqual((got[0]["category"], got[0]["prompt"], got[0]["generation"]), ("approval", "p1", 3))
        self.assertEqual(got[0]["to"], "addr")
        self.assertTrue(got[0]["urgent"])
        self.assertEqual(got[0]["ttl"], 600)
        self.assertNotIn("secret", json.dumps(got[0]))
        self.assertFalse(self.spool())

    def test_what_cannot_be_locked_says_nothing(self):
        self.add(ntfy={"enabled": False}, relay=self.relay())  # no key
        D.record({"kind": "done", "title": "SECRET", "body": "SECRET"})
        D.process_spool()
        self.assertNotIn("data", got[0])
        self.assertNotIn("SECRET", json.dumps(got[0]))

        def no(d, e):
            raise ImportError()
        with mock.patch.object(D, "seal", no):
            self.assertNotIn("SECRET", json.dumps(D.apns_payload({"alert_key": "x"}, {"id": "e", "kind": "done", "title": "SECRET", "body": "SECRET"})))
        with mock.patch.object(D, "seal", lambda d, e: "QUJD"):
            p = D.apns_payload({"alert_key": "x"}, {"id": "e", "kind": "approval", "title": "SECRET", "body": "SECRET", "session_id": "s-7"})
        self.assertNotIn("SECRET", json.dumps(p), "the words stay sealed; the chat's id is not a word")
        self.assertEqual((p["aps"]["category"], p["session"]), ("approval", "s-7"))
        self.assertEqual(p["e"], "QUJD")

    def test_ntfy_says_nothing_unless_asked(self):
        self.add(ntfy={**device()["ntfy"], "contents": False})
        D.record({"kind": "approval", "title": "SECRET", "body": "SECRET", "session_id": "SECRET"})
        D.process_spool()
        self.assertNotIn("SECRET", json.dumps(got[0]))
        self.assertEqual(got[0]["title"], "Approval needed")

    def test_a_phone_that_is_gone_is_not_retried(self):
        self.add(ntfy={"enabled": False}, relay=self.relay())

        def gone(*a):
            raise D.Gone("x")
        with mock.patch.object(D, "send_relay", gone):
            D.record({"kind": "done", "title": "T", "body": "B"})
            D.process_spool()
        self.assertFalse(self.spool())

    def test_ntfy_takes_over_when_the_relay_is_down(self):
        self.add(relay=self.relay(url="http://127.0.0.1:1"))
        D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        self.assertEqual(len(got), 1)
        self.assertFalse(self.spool())

    def test_relay_must_be_secure(self):
        for u in ("http://relay.example", "ftp://x", "", "https://"):
            with self.assertRaises(ValueError):
                D.send_relay({"relay": self.relay(url=u)}, {"id": "e", "kind": "done"})

    def outcomes(self):
        p = D.root() / "sent.jsonl"
        return [json.loads(x) for x in p.read_text().splitlines()] if p.exists() else []

    def test_a_phone_with_no_address_yet_is_waited_for(self):
        # The app writes its registration when it opens. For a moment that can be without a way to reach it.
        self.add(ntfy={"enabled": False})
        D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        self.assertEqual(len(self.spool()), 1, "the alert must wait for the phone, not vanish")
        self.assertEqual(self.outcomes()[-1]["result"], "waiting")
        self.add()
        D.process_spool(time.time() + 60)
        self.assertEqual(len(got), 1)
        self.assertFalse(self.spool())
        self.assertEqual(self.outcomes()[-1]["result"], "sent")

    def test_a_phone_that_never_gets_an_address_is_given_up_on(self):
        self.add(ntfy={"enabled": False})
        D.record({"kind": "done", "title": "T", "body": "B"})
        D.process_spool()
        D.process_spool(time.time() + D.NO_ROUTE + 400)
        self.assertFalse(self.spool())
        self.assertEqual(self.outcomes()[-1]["result"], "unreachable")
        self.assertEqual(len([o for o in self.outcomes() if o["result"] == "waiting"]), 1, "said once, not every try")

    def test_what_became_of_each_alert_is_kept_without_its_words(self):
        self.add("a")
        self.add("b", kinds={"done": False}, ntfy={"enabled": True, "server": f"http://127.0.0.1:{srv.server_port}",
                                                   "topic": "hermsight-otherphone1", "contents": True})
        e = D.record({"kind": "done", "title": "SECRET", "body": "SECRET", "session_id": "SECRET"})
        D.process_spool()
        o = {x["device"]: x for x in self.outcomes()}
        self.assertEqual((o["a"]["result"], o["a"]["via"], o["a"]["id"], o["a"]["kind"]), ("sent", "ntfy", e["id"], "done"))
        self.assertEqual(o["b"]["result"], "off")
        self.assertNotIn("SECRET", (D.root() / "sent.jsonl").read_text())
        self.assertPrivate(D.root() / "sent.jsonl")
        with open(D.root() / "sent.jsonl", "a") as f:
            f.write(json.dumps({"ts": "2020-01-01T00:00:00+00:00", "id": "old", "result": "sent"}) + "\n")
        D.tidy()
        self.assertNotIn("old", (D.root() / "sent.jsonl").read_text())
        self.assertIn(e["id"], (D.root() / "sent.jsonl").read_text())

    def test_the_log_forgets(self):
        D.record({"kind": "done", "title": "old", "body": "", "ts": "2020-01-01T00:00:00+00:00"})
        D.record({"kind": "done", "title": "new", "body": ""})
        (D.root() / "watch").mkdir(exist_ok=True)
        (D.root() / "watch" / "gone.json").write_text("{}")
        results = D.root() / "results"
        results.mkdir(exist_ok=True)
        (results / "fresh.md").write_text("kept")
        (results / "stale.md").write_text("gone")
        long_ago = time.time() - 15 * 86400
        os.utime(results / "stale.md", (long_ago, long_ago))
        with open(D.root() / "inbox.jsonl", "a") as f:
            f.write("torn{\n")
        D.tidy()
        self.assertTrue((results / "fresh.md").exists())
        self.assertFalse((results / "stale.md").exists(), "a result's full text goes when its alert does")
        t = (D.root() / "inbox.jsonl").read_text()
        self.assertIn("new", t)
        self.assertNotIn("old", t)
        self.assertNotIn("torn", t)
        self.assertFalse((D.root() / "watch" / "gone.json").exists())
        self.assertPrivate(D.root() / "inbox.jsonl")

    def test_nothing_personal_reaches_the_log(self):
        self.add(relay=self.relay(url="http://127.0.0.1:1/SECRET"), ntfy={"enabled": True, "server": "http://127.0.0.1:1", "topic": "hermsight-SECRETSECRET"})
        with self.assertLogs("hermes_plugins.hermsight_push", "DEBUG") as c:
            D.record({"kind": "done", "title": "SECRET", "body": "SECRET", "session_id": "SECRET"})
            D.process_spool()
        self.assertNotIn("SECRET", "\n".join(c.output))
        self.assertPrivate(D.root() / "devices" / "phone.json")


unittest.main(verbosity=1)
