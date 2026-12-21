"""An answer from an alert's button, left as a file by a phone with seconds to spare, applied inside Hermes."""
import importlib.util
import json
import pathlib
import tempfile
import threading
import unittest

P = pathlib.Path(__file__).parents[1] / "hermsight-push" / "answers.py"
spec = importlib.util.spec_from_file_location("answers", P)
A = importlib.util.module_from_spec(spec)
spec.loader.exec_module(A)


class Gate:
    """Hermes's approval gate, as much of it as answers use."""
    def __init__(self):
        self._lock = threading.Lock()
        self._gateway_queues = {"agent:main:local:dm:s1": [object()]}
        self.waiting = {"agent:main:local:dm:s1": [{"request_id": "0d207b99"}]}
        self.resolved = []

    def list_gateway_approvals(self, key):
        return self.waiting.get(key, [])

    def resolve_gateway_approval(self, key, choice, request_id=None):
        self.resolved.append((key, choice, request_id))
        self.waiting[key] = [p for p in self.waiting[key] if p["request_id"] != request_id]
        return 1


class T(unittest.TestCase):
    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp())
        (self.root / "answers").mkdir()
        self.notes = []
        self.gate = Gate()

    def drop(self, name, **a):
        (self.root / "answers" / f"{name}.json").write_text(json.dumps(a))

    def test_an_allow_from_the_lock_screen_reaches_the_waiting_request(self):
        self.drop("a", prompt="0d207b99", generation=1, choice="once", session="s1", **{"from": "alert"})
        self.assertEqual(A.apply(self.root, self.notes.append, gate=self.gate), 1)
        self.assertEqual(self.gate.resolved, [("agent:main:local:dm:s1", "once", "0d207b99")])
        self.assertEqual(self.notes[-1]["step"], "answer from the phone applied")
        self.assertFalse(list((self.root / "answers").glob("*")), "applied once, then gone")

    def test_the_same_answer_twice_is_applied_once(self):
        self.drop("a", prompt="0d207b99", choice="once")
        self.drop("b", prompt="0d207b99", choice="once")
        A.apply(self.root, self.notes.append, gate=self.gate)
        self.assertEqual(len(self.gate.resolved), 1)
        self.assertIn("came after the request had ended", self.notes[-1]["step"])

    def test_nonsense_is_refused(self):
        self.drop("a", prompt="x; rm -rf ~", choice="once")
        self.drop("b", prompt="0d207b99", choice="yes please")
        A.apply(self.root, self.notes.append, gate=self.gate)
        self.assertEqual(self.gate.resolved, [])
        self.assertTrue(all(n["step"] == "answer from the phone was not readable" for n in self.notes))


class Relayed(unittest.TestCase):
    def test_an_answer_left_at_the_relay_is_applied_once_and_only_from_its_own_phone(self):
        import base64
        import os
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        key = base64.b64encode(os.urandom(32)).decode()
        other = base64.b64encode(os.urandom(32)).decode()

        def seal(k, v):
            n = os.urandom(12)
            return base64.urlsafe_b64encode(n + AESGCM(base64.b64decode(k)).encrypt(
                n, json.dumps(v).encode(), b"answer-1")).rstrip(b"=").decode()
        boxes = {A.box(key): [seal(key, {"prompt": "0d207b99", "generation": 1, "choice": "once", "session": "s1"}),
                              seal(other, {"prompt": "0d207b99", "choice": "always"})]}
        asked = []

        def post(url, body):
            asked.append((url, body["box"]))
            return {"items": boxes.pop(body["box"], [])}
        root = pathlib.Path(tempfile.mkdtemp())
        devs = {"phone": {"relay": {"url": "https://relay.example", "address": "x"}, "alert_key": key}}
        self.assertEqual(A.pull(devs, root, post), 1, "one from this phone; the other key's item is not its")
        self.assertEqual(asked, [("https://relay.example/v1/answers", A.box(key))])
        gate, notes = Gate(), []
        A.apply(root, notes.append, gate=gate)
        self.assertEqual(gate.resolved, [("agent:main:local:dm:s1", "once", "0d207b99")])
        self.assertIn("by the relay", notes[-1]["via"])
        self.assertEqual(A.pull(devs, root, post), 0, "handed over once")


if __name__ == "__main__":
    unittest.main()
