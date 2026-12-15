"""One POST over HTTP/2, which is all Apple push needs and Python doesn't have. RFC 9113 and 7541, only the parts used."""
from __future__ import annotations

import socket
import ssl
import struct

DATA, HEADERS, RST, SETTINGS, PING, GOAWAY, CONTINUATION = 0, 1, 3, 4, 6, 7, 9
STATUS = {8: "200", 9: "204", 10: "206", 11: "304", 12: "400", 13: "404", 14: "500"}  # of the static table
DIGITS = {"00000": "0", "00001": "1", "00010": "2", **{f"{0b011001 + i:06b}": str(3 + i) for i in range(7)}}


def _int(n: int, bits: int, first: int = 0) -> bytes:
    top = (1 << bits) - 1
    if n < top:
        return bytes([first | n])
    out, n = bytearray([first | top]), n - top
    while n >= 128:
        out.append(n & 127 | 128)
        n >>= 7
    return bytes([*out, n])


def _read_int(b: bytes, i: int, bits: int) -> tuple[int, int]:
    top = (1 << bits) - 1
    n, i, shift = b[i] & top, i + 1, 0
    if n == top:
        while True:
            x, i = b[i], i + 1
            n += (x & 127) << shift
            shift += 7
            if shift > 35:
                raise ValueError("number too long")
            if x < 128:
                break
    return n, i


def _digits(b: bytes) -> str:
    bits, out, i = "".join(f"{x:08b}" for x in b), "", 0
    while len(out) < 3:
        d = next((n for n in (5, 6) if bits[i:i + n] in DIGITS), None)
        if d is None:
            break
        out, i = out + DIGITS[bits[i:i + d]], i + d
    return out


def encode(headers: list[tuple[str, str]]) -> bytes:
    """Every field in full and never kept in a table, so nothing secret is remembered."""
    out = b""
    for k, v in headers:
        a, c = k.lower().encode(), v.encode()
        out += b"\x10" + _int(len(a), 7) + a + _int(len(c), 7) + c
    return out


def status(block: bytes) -> int:
    i = 0
    while i < len(block):
        b = block[i]
        if b & 0x80:
            n, i = _read_int(block, i, 7)
            if n in STATUS:
                return int(STATUS[n])
            continue
        if b & 0xE0 == 0x20:
            _, i = _read_int(block, i, 5)
            continue
        n, i = _read_int(block, i, 6 if b & 0xC0 == 0x40 else 4)
        for part in ("value",) if n else ("name", "value"):
            packed = block[i] & 0x80
            size, i = _read_int(block, i, 7)
            raw, i = block[i:i + size], i + size
            if part == "name":
                n = 8 if raw == b":status" else 0
        if n in STATUS:
            return int(_digits(raw) if packed else raw.decode())
    raise ValueError("no status in the answer")


def _frame(kind: int, flags: int, stream: int, body: bytes = b"") -> bytes:
    return struct.pack(">I", len(body))[1:] + bytes([kind, flags]) + struct.pack(">I", stream) + body


def _tls(host: str, port: int, timeout: float, context: ssl.SSLContext):
    context.set_alpn_protocols(["h2"])
    s = context.wrap_socket(socket.create_connection((host, port), timeout=timeout), server_hostname=host)
    if s.selected_alpn_protocol() != "h2":
        s.close()
        raise OSError("the server doesn't speak HTTP/2")
    return s


def post(host: str, path: str, headers: dict, body: bytes, context: ssl.SSLContext | None = None,
         timeout: float = 15, port: int = 443, connect=None) -> tuple[int, bytes]:
    if len(body) > 16384:
        raise ValueError("too long")
    s = connect() if connect else _tls(host, port, timeout, context or ssl.create_default_context())
    with s, s.makefile("rb") as f:
        fields = [(":method", "POST"), (":scheme", "https"), (":authority", host), (":path", path),
                  *headers.items(), ("content-length", str(len(body)))]
        s.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + _frame(SETTINGS, 0, 0, struct.pack(">HIHI", 1, 0, 2, 0))
                  + _frame(HEADERS, 4, 1, encode(fields)) + _frame(DATA, 1, 1, body))
        block, code, text, over = b"", 0, b"", False
        while True:
            head = f.read(9)
            if len(head) < 9:
                raise OSError("the connection closed before an answer")
            size, kind, flags = int.from_bytes(head[:3], "big"), head[3], head[4]
            stream = int.from_bytes(head[5:], "big") & 0x7FFFFFFF
            if size > 1 << 20:
                raise OSError("the answer is too long")
            raw = f.read(size)
            if len(raw) < size:
                raise OSError("the connection closed before an answer")
            if kind == SETTINGS and not flags & 1:
                s.sendall(_frame(SETTINGS, 1, 0))
            elif kind == PING and not flags & 1:
                s.sendall(_frame(PING, 1, 0, raw))
            elif kind == GOAWAY and int.from_bytes(raw[:4], "big") & 0x7FFFFFFF < 1:
                raise OSError("the server went away")
            elif stream == 1 and kind == RST:
                raise OSError("the server refused the request")
            elif stream == 1 and kind in (HEADERS, CONTINUATION, DATA):
                if kind != CONTINUATION and flags & 8:
                    raw = raw[1:len(raw) - raw[0]]
                if kind == HEADERS and flags & 0x20:
                    raw = raw[5:]
                if kind == DATA:
                    text += raw
                else:
                    block += raw
                    if flags & 4:
                        code, block = code if code >= 200 else status(block), b""
                over = over or kind != CONTINUATION and bool(flags & 1)
                if over and code >= 200:
                    return code, text
                if len(text) > 100_000:
                    raise OSError("the answer is too long")
