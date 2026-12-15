"""The small HTTP/2 sender, against a pretend server and, where there is one, Node's real one."""
import importlib.util
import pathlib
import shutil
import socket
import subprocess
import threading
import unittest

spec = importlib.util.spec_from_file_location("h2", pathlib.Path(__file__).parents[1] / "hermsight-push/h2.py")
h2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(h2)

NODE = """
const s = require('http2').createServer()
s.on('stream', (st, h) => { let b = ''; st.on('data', d => b += d); st.on('end', () => {
  st.respond({ ':status': Number(h['x-want']), 'x-a': 'b'.repeat(40) })
  st.end(JSON.stringify({ path: h[':path'], auth: h.authorization, body: b })) }) })
s.listen(0, '127.0.0.1', () => console.log(s.address().port))
"""


def answer(*frames):
    """A connection whose other end reads everything and sends these frames."""
    a, b = socket.socketpair()
    b.sendall(b"".join(frames))
    b.shutdown(socket.SHUT_WR)
    threading.Thread(target=lambda: [None for _ in iter(lambda: b.recv(9999), b"")], daemon=True).start()
    return lambda: a


class T(unittest.TestCase):
    def post(self, *frames, body=b"{}"):
        return h2.post("example.com", "/x", {"a": "b"}, body, connect=answer(*frames))

    def test_status_from_the_table_and_spelled_out(self):
        for block, want in ((b"\x88", 200), (b"\x8c", 400), (b"\x48\x03403", 403), (b"\x08\x03410", 410),
                            (b"\x48\x83\x68\x0c\xff", 403),
                            (b"\x3f\xe1\x1f\x88", 200), (b"\x00\x01a\x01b\x88", 200), (b"\x10\x07:status\x03503", 503)):
            self.assertEqual(h2.status(block), want, block)
        self.assertRaises(ValueError, h2.status, b"\x00\x01a\x01b")

    def test_answers(self):
        f = h2._frame
        self.assertEqual(self.post(f(h2.SETTINGS, 0, 0), f(h2.HEADERS, 5, 1, b"\x88")), (200, b""))
        self.assertEqual(self.post(f(h2.HEADERS, 4, 1, b"\x8c"), f(h2.DATA, 0, 1, b"no"), f(h2.PING, 0, 0, b"12345678"),
                                   f(h2.DATA, 1, 1, b"pe")), (400, b"nope"))
        self.assertEqual(self.post(f(h2.HEADERS, 1, 1, b"\x48\x03"), f(h2.CONTINUATION, 4, 1, b"403")), (403, b""))
        self.assertEqual(self.post(f(h2.HEADERS, 0x2D, 1, b"\x02" + b"\0" * 5 + b"\x88" + b"\0\0")), (200, b""))

    def test_refusals(self):
        f = h2._frame
        for frames in ((), (f(h2.RST, 0, 1, b"\0" * 4),), (f(h2.GOAWAY, 0, 0, b"\0" * 8),),
                       (f(h2.HEADERS, 4, 1, b"\x88")[:-1],), (b"\xff\xff\xff\0\0\0\0\0\1",)):
            self.assertRaises(OSError, self.post, *frames)
        self.assertRaises(ValueError, self.post, body=b"x" * 20000)

    @unittest.skipUnless(shutil.which("node"), "no node")
    def test_a_real_server(self):
        p = subprocess.Popen([shutil.which("node"), "-e", NODE], stdout=subprocess.PIPE, text=True)
        try:
            port = int(p.stdout.readline())
            for want in (200, 400, 403, 410, 429, 500, 503):
                code, text = h2.post("localhost", "/3/device/ab", {"authorization": "bearer " + "x" * 300, "x-want": str(want)},
                                     "{\"ü\": 1}".encode(), connect=lambda: socket.create_connection(("127.0.0.1", port), 5))
                self.assertEqual(code, want)
                self.assertIn("x" * 300, text.decode())
                self.assertIn("ü", text.decode())
        finally:
            p.kill()
            p.stdout.close()
            p.wait()


if __name__ == "__main__":
    unittest.main()
