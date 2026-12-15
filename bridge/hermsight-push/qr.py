"""A small QR encoder: byte mode, error correction M, versions 1 to 20.

Enough for a pairing link, with nothing to install.
"""
from __future__ import annotations

_ECC = [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26]  # codewords per block
_BLOCKS = [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16]


def _raw(v):
    n = (16 * v + 128) * v + 64
    if v >= 2:
        a = v // 7 + 2
        n -= (25 * a - 10) * a - 55
        if v >= 7:
            n -= 36
    return n


def _capacity(v):
    return _raw(v) // 8 - _ECC[v] * _BLOCKS[v]


def _mul(x, y):
    z = 0
    for i in reversed(range(8)):
        z = (z << 1) ^ ((z >> 7) * 0x11D)
        z ^= ((y >> i) & 1) * x
    return z


def _divisor(n):
    r = [0] * (n - 1) + [1]
    root = 1
    for _ in range(n):
        for j in range(n):
            r[j] = _mul(r[j], root)
            if j + 1 < n:
                r[j] ^= r[j + 1]
        root = _mul(root, 2)
    return r


def _remainder(data, div):
    r = [0] * len(div)
    for b in data:
        f = b ^ r.pop(0)
        r.append(0)
        for i, c in enumerate(div):
            r[i] ^= _mul(c, f)
    return r


def _align(v):
    if v == 1:
        return []
    n = v // 7 + 2
    step = (v * 8 + n * 3 + 5) // (n * 4 - 4) * 2
    return [6] + sorted(v * 4 + 17 - 7 - i * step for i in range(n - 1))


def encode(text: str) -> list[list[bool]]:
    data = text.encode()
    v = next((v for v in range(1, 21) if 4 + (8 if v < 10 else 16) + 8 * len(data) <= _capacity(v) * 8), None)
    if v is None:
        raise ValueError("too long for a QR code")
    bits = [0, 1, 0, 0]
    add = lambda x, n: bits.extend((x >> i) & 1 for i in reversed(range(n)))
    add(len(data), 8 if v < 10 else 16)
    for b in data:
        add(b, 8)
    cap = _capacity(v) * 8
    add(0, min(4, cap - len(bits)))
    add(0, -len(bits) % 8)
    pad = 0xEC
    while len(bits) < cap:
        add(pad, 8)
        pad ^= 0xEC ^ 0x11
    words = [sum(bits[i + j] << (7 - j) for j in range(8)) for i in range(0, len(bits), 8)]

    nb, ne, total = _BLOCKS[v], _ECC[v], _raw(v) // 8
    short, small = nb - total % nb, total // nb
    blocks, k, div = [], 0, _divisor(ne)
    for i in range(nb):
        d = words[k:k + small - ne + (0 if i < short else 1)]
        k += len(d)
        e = _remainder(d, div)
        if i < short:
            d = d + [None]
        blocks.append(d + e)
    stream = [b[i] for i in range(len(blocks[0])) for b in blocks if b[i] is not None]

    n = v * 4 + 17
    m = [[False] * n for _ in range(n)]
    fn = [[False] * n for _ in range(n)]

    def put(x, y, on):
        m[y][x], fn[y][x] = bool(on), True

    for i in range(n):
        put(6, i, i % 2 == 0)
        put(i, 6, i % 2 == 0)
    for cx, cy in ((3, 3), (n - 4, 3), (3, n - 4)):
        for dy in range(-4, 5):
            for dx in range(-4, 5):
                x, y, d = cx + dx, cy + dy, max(abs(dx), abs(dy))
                if 0 <= x < n and 0 <= y < n:
                    put(x, y, d not in (2, 4))
    al = _align(v)
    for i, ax in enumerate(al):
        for j, ay in enumerate(al):
            if (i, j) in ((0, 0), (0, len(al) - 1), (len(al) - 1, 0)):
                continue
            for dy in range(-2, 3):
                for dx in range(-2, 3):
                    put(ax + dx, ay + dy, max(abs(dx), abs(dy)) != 1)

    def fmt(mask):
        d = r = 0 << 3 | mask  # level M is 00
        for _ in range(10):
            r = (r << 1) ^ ((r >> 9) * 0x537)
        b = (d << 10 | r) ^ 0x5412
        bit = lambda i: (b >> i) & 1
        for i in range(6):
            put(8, i, bit(i))
        put(8, 7, bit(6)), put(8, 8, bit(7)), put(7, 8, bit(8))
        for i in range(9, 15):
            put(14 - i, 8, bit(i))
        for i in range(8):
            put(n - 1 - i, 8, bit(i))
        for i in range(8, 15):
            put(8, n - 15 + i, bit(i))
        put(8, n - 8, True)

    fmt(0)
    if v >= 7:
        r = v
        for _ in range(12):
            r = (r << 1) ^ ((r >> 11) * 0x1F25)
        b = v << 12 | r
        for i in range(18):
            a, c = n - 11 + i % 3, i // 3
            put(a, c, (b >> i) & 1)
            put(c, a, (b >> i) & 1)

    i, right = 0, n - 1
    while right >= 1:
        if right == 6:
            right = 5
        for vert in range(n):
            for j in range(2):
                x = right - j
                y = n - 1 - vert if (right + 1) & 2 == 0 else vert
                if not fn[y][x] and i < len(stream) * 8:
                    m[y][x] = bool((stream[i >> 3] >> (7 - (i & 7))) & 1)
                    i += 1
        right -= 2

    masks = [lambda x, y: (x + y) % 2, lambda x, y: y % 2, lambda x, y: x % 3, lambda x, y: (x + y) % 3,
             lambda x, y: (x // 3 + y // 2) % 2, lambda x, y: x * y % 2 + x * y % 3,
             lambda x, y: (x * y % 2 + x * y % 3) % 2, lambda x, y: ((x + y) % 2 + x * y % 3) % 2]

    def flip(k):
        for y in range(n):
            for x in range(n):
                if not fn[y][x] and masks[k](x, y) == 0:
                    m[y][x] = not m[y][x]

    def penalty():
        p = 0
        for lines in (m, list(zip(*m))):
            for line in lines:
                run, last = 0, None
                s = "".join("1" if c else "0" for c in line)
                for c in s + "x":
                    if c == last:
                        run += 1
                    else:
                        if run >= 5:
                            p += run - 2
                        run, last = 1, c
                q = "0000" + s + "0000"
                for at in range(len(q) - 10):
                    if q[at:at + 11] in ("10111010000", "00001011101"):
                        p += 40
        for y in range(n - 1):
            for x in range(n - 1):
                if m[y][x] == m[y][x + 1] == m[y + 1][x] == m[y + 1][x + 1]:
                    p += 3
        dark = sum(map(sum, m))
        return p + abs(dark * 20 - n * n * 10) // (n * n) * 10

    best = None
    for k in range(8):
        flip(k), fmt(k)
        p = penalty()
        if best is None or p < best[0]:
            best = (p, k)
        flip(k)
    flip(best[1]), fmt(best[1])
    return m


def svg(m) -> str:
    n = len(m) + 8
    path = "".join(f"M{x + 4} {y + 4}h1v1h-1z" for y, row in enumerate(m) for x, on in enumerate(row) if on)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {n} {n}" shape-rendering="crispEdges">'
            f'<rect width="{n}" height="{n}" fill="#fff"/><path d="{path}" fill="#000"/></svg>')


def terminal(m) -> str:
    """Two rows per line, dark on light whatever the terminal's colours are."""
    n = len(m)
    at = lambda x, y: 0 <= x < n and 0 <= y < n and m[y][x]
    blocks = {(0, 0): " ", (1, 0): "▀", (0, 1): "▄", (1, 1): "█"}
    out = []
    for y in range(-2, n + 2, 2):
        row = "".join(blocks[(int(at(x, y)), int(at(x, y + 1)))] for x in range(-3, n + 3))
        out.append("\033[30;107m" + row + "\033[0m")
    return "\n".join(out)
