"""Setup from every starting point, with a pretend computer. Nothing here touches a real Hermes or Tailscale."""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import sys
import tempfile
import time
import types
import unittest
import unittest.mock
import urllib.parse
import urllib.request

os.environ["HERMES_HOME"] = tempfile.mkdtemp()
P = pathlib.Path(__file__).parents[1] / "hermsight-push"
pkg = types.ModuleType("tpp")
pkg.__path__ = [str(P)]
sys.modules["tpp"] = pkg
def load(n):
    s = importlib.util.spec_from_file_location("tpp." + n, P / f"{n}.py")
    m = importlib.util.module_from_spec(s)
    sys.modules["tpp." + n] = m
    setattr(pkg, n, m)
    s.loader.exec_module(m)
    return m
delivery, qr, pair = load("delivery"), load("qr"), load("pair")
REAL_SCREEN = pair.screen
HOST = "mac.tail1.ts.net"


class Computer:
    """What each command would answer, and what it changes."""
    def __init__(self, **k):
        self.settings = {"webapp.enabled": "true", "webapp.port": "9120", "dashboard.basic_auth.username": "hermes", "webapp.public_url": ""}
        self.settings.update(k.pop("settings", {}))
        self.installed, self.backend, self.certs, self.web, self.funnel, self.tcp = True, "Running", [HOST], {}, {}, {}
        self.needs_ok = self.denied = False
        self.screen = True
        self.gateway_up = True
        self.agents = 0
        self.log = []
        self.opened = []
        self.ticks = 0
        self.on_tick = []
        for a, b in k.items():
            setattr(self, a, b)

    def run(self, cmd, timeout=60, stdin=None, quiet=False):
        self.log.append(" ".join(map(str, cmd[1:])))
        c = cmd[1:]
        if c[:2] == ["config", "get"]:
            return 0, self.settings.get(c[2], "") + "\n"
        if c[:2] == ["config", "set"]:
            self.settings[c[2]] = c[3]
            return 0, ""
        if c[:2] == ["dashboard", "password"]:
            self.password = stdin.strip()
            self.settings["dashboard.basic_auth.username"] = c[3]
            return 0, ""
        if c[:1] == ["webapp"]:
            return 0, ""
        if c[:2] in (["gateway", "restart"], ["gateway", "start"]):
            self.gateway_up = getattr(self, "service", True)
            return 0, ""
        if c[:2] == ["status", "--json"]:
            return 0, "warning: x\n" + json.dumps({"BackendState": self.backend, "Self": {"DNSName": HOST + "."}, "CertDomains": self.certs})
        if c[:3] == ["serve", "status", "--json"]:
            return 0, json.dumps({"TCP": self.tcp, "Web": self.web, "AllowFunnel": self.funnel})
        if c[:1] == ["up"]:
            self.backend = "Running" if self.backend == "Stopped" else self.backend
            return 0, "To authenticate, visit:\n\thttps://login.tailscale.com/a/abc\n"
        if c[:2] == ["serve", "--bg"]:
            if self.denied:
                return 1, "error: Access denied: serve config denied"
            if self.needs_ok:
                return 1, "Serve is not enabled on your tailnet.\nTo enable, visit:\n\thttps://login.tailscale.com/f/serve?node=x"
            p = c[2].split("=")[1]
            self.web[f"{HOST}:{p}"] = {"Handlers": {"/": {"Proxy": c[3]}}}
            return 0, ""
        return 0, ""

    def alive(self, base):
        if not self.gateway_up:
            return None
        if base.startswith("http://127.0.0.1:"):
            return {"version": "1", "auth_providers": self.providers()}
        ok = any(base == f"https://{w[:-4] if w.endswith(':443') else w}" for w in self.web) or base == getattr(self, "own", None)
        return {"version": "1", "auth_providers": self.providers()} if ok else None

    def providers(self):
        return ["basic"] if self.settings["dashboard.basic_auth.username"] else []

    def sleep(self, s):
        self.ticks += 1
        for f in self.on_tick:
            f(self, self.ticks)
        if self.ticks > 400:
            raise AssertionError("waited forever")


class T(unittest.TestCase):
    def setup_on(self, c, **a):
        c.ret = []
        saved = pair.run, pair.alive, pair.time.sleep, pair.find_tailscale, pair.webbrowser.open, pair.pause, pair.MAC, pair.shutil.which
        pair.screen = lambda: c.screen
        pair.run, pair.alive = c.run, c.alive
        pair.background = lambda *a: types.SimpleNamespace(poll=lambda code=c.run(["hermes", *a])[0]: code)
        pair.time = types.SimpleNamespace(sleep=c.sleep, time=lambda: c.ticks * 2.0)
        pair.find_tailscale = lambda: "/ts" if c.installed else None
        pair.webbrowser = types.SimpleNamespace(open=lambda u: c.opened.append(u) or True)
        pair.pause = lambda t: c.ret.append(t)
        pair.MAC = True
        delivery._write(delivery.root().parent / "gateway_state.json", {"gateway_state": "running", "active_agents": c.agents})
        out = io.StringIO()
        s = pair.Setup(types.SimpleNamespace(address=None, username=None, **{k: v for k, v in a.items() if k not in ("address",)}))
        s.args.address = a.get("address")
        try:
            with contextlib.redirect_stdout(out):
                s.hermes_ready()
                s.reachable()
                s.apply()
                s.verify()
        finally:
            c.said = out.getvalue()
            import time as t, webbrowser as w
            pair.run, pair.alive, _, pair.find_tailscale, _, pair.pause, pair.MAC, _ = saved
            pair.time, pair.webbrowser = t, w
        return s

    def restarted(self, c):
        return "gateway restart" in c.log

    def test_everything_already_there_changes_nothing(self):
        c = Computer(settings={"webapp.public_url": f"https://{HOST}:44300"}, web={f"{HOST}:44300": {"Handlers": {"/": {"Proxy": "http://localhost:9120"}}}})
        s = self.setup_on(c)
        self.assertEqual(s.address, f"https://{HOST}:44300")
        self.assertFalse(self.restarted(c))
        self.assertFalse([x for x in c.log if " set " in x or "--bg" in x or "password" in x and "get" not in x])

    def test_brand_new_hermes(self):
        c = Computer(settings={"webapp.enabled": "false", "dashboard.basic_auth.username": ""})
        s = self.setup_on(c)
        self.assertEqual(s.address, f"https://{HOST}")
        self.assertTrue(self.restarted(c))
        self.assertEqual(c.settings["webapp.public_url"], f"https://{HOST}")
        self.assertRegex(s.password, r"^([a-z2-9]{4}-){3}[a-z2-9]{4}$")
        self.assertEqual(c.password, s.password)
        self.assertIn(s.password, c.said)
        self.assertFalse([x for x in c.log if s.password in x], "the password must never be on a command line")
        self.assertEqual(c.ret, [], "nothing to ask when nothing is running")

    def test_busy_hermes_asks_before_restarting(self):
        c = Computer(agents=1)
        self.setup_on(c)
        self.assertEqual(len(c.ret), 1)
        self.assertTrue(self.restarted(c))
        self.assertIn("middle of a task", c.said)

    def test_tailscale_missing_then_installed(self):
        c = Computer(installed=False)
        c.on_tick = [lambda c, n: setattr(c, "installed", n >= 3)]
        self.assertEqual(self.setup_on(c).address, f"https://{HOST}")
        self.assertIn("https://tailscale.com/download", c.opened)

    def test_signed_out_then_signed_in(self):
        c = Computer(backend="NeedsLogin")
        c.on_tick = [lambda c, n: setattr(c, "backend", "Running" if n >= 2 else "NeedsLogin")]
        self.assertEqual(self.setup_on(c).address, f"https://{HOST}")

    def test_switched_off_is_switched_on(self):
        c = Computer(backend="Stopped")
        self.setup_on(c)
        self.assertEqual(c.backend, "Running")

    def test_secure_addresses_off(self):
        c = Computer(certs=None)
        c.on_tick = [lambda c, n: setattr(c, "certs", [HOST] if n >= 2 else None)]
        self.setup_on(c)
        self.assertIn("https://login.tailscale.com/admin/dns", c.opened)

    def test_no_screen_says_where_to_go(self):
        c = Computer(certs=None, screen=False)
        c.on_tick = [lambda c, n: setattr(c, "certs", [HOST] if n >= 2 else None)]
        self.setup_on(c)
        self.assertEqual(c.opened, [])
        self.assertIn("https://login.tailscale.com/admin/dns", c.said)

    def test_in_a_container(self):
        with unittest.mock.patch.object(pair, "CONTAINER", True), self.assertRaises(pair.Stop) as e:
            self.setup_on(Computer(installed=False))
        self.assertIn("tailscale serve --bg 9120", str(e.exception))
        self.assertIn("--address", str(e.exception))

    def test_what_counts_as_a_screen(self):
        def screen(system, env=(), wsl=False, box=False):
            with unittest.mock.patch.multiple(pair, WSL=wsl, CONTAINER=box), \
                    unittest.mock.patch.object(pair.platform, "system", lambda: system), \
                    unittest.mock.patch.dict(os.environ, dict(env), clear=True):
                return REAL_SCREEN()
        self.assertTrue(screen("Darwin"))
        self.assertTrue(screen("Windows"))
        self.assertFalse(screen("Linux"))
        self.assertTrue(screen("Linux", {"DISPLAY": ":0"}))
        self.assertTrue(screen("Linux", {"WAYLAND_DISPLAY": "wayland-0"}))
        self.assertFalse(screen("Linux", {"DISPLAY": ":0"}, wsl=True))
        self.assertFalse(screen("Linux", {"DISPLAY": ":0"}, box=True))
        self.assertFalse(screen("Darwin", {"SSH_CONNECTION": "1 2 3 4"}))

    def test_sharing_needs_ok(self):
        c = Computer(needs_ok=True)
        c.on_tick = [lambda c, n: setattr(c, "needs_ok", n < 2)]
        self.setup_on(c)
        self.assertEqual(c.opened, ["https://login.tailscale.com/f/serve?node=x"], "opened once, not again and again")

    def test_not_an_administrator(self):
        with self.assertRaises(pair.Stop) as e:
            self.setup_on(Computer(denied=True))
        self.assertIn("--operator", str(e.exception))

    def test_port_in_use_by_something_else(self):
        c = Computer(web={f"{HOST}:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:3000"}}}}, tcp={"8443": {}})
        self.assertEqual(self.setup_on(c).address, f"https://{HOST}:10443")
        self.assertIn("3000", c.web[f"{HOST}:443"]["Handlers"]["/"]["Proxy"], "never replaces what's there")

    def test_never_uses_a_public_share(self):
        c = Computer(web={f"{HOST}:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:9120"}}}}, funnel={f"{HOST}:443": True})
        with self.assertRaises(pair.Stop) as e:
            self.setup_on(c)
        self.assertIn("whole internet", str(e.exception))

    def test_own_address(self):
        c = Computer(own="https://hermes.example.com")
        self.assertEqual(self.setup_on(c, address="https://hermes.example.com/").address, "https://hermes.example.com")
        self.assertFalse([x for x in c.log if "serve" in x])
        with self.assertRaises(pair.Stop):
            self.setup_on(Computer(), address="http://hermes.example.com")

    def test_hermes_not_running_is_started(self):
        c = Computer(gateway_up=False, settings={"webapp.public_url": f"https://{HOST}"}, web={f"{HOST}:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:9120"}}}})
        self.setup_on(c)
        self.assertIn("gateway start", c.log)

    def test_hermes_in_a_window_is_started_by_the_person(self):
        c = Computer(settings={"webapp.enabled": "false"})
        c.service = False
        c.on_tick = [lambda c, n: setattr(c, "gateway_up", n >= 300)]
        self.setup_on(c)
        self.assertIn("Start Hermes again the way you usually do", c.said)

    def test_a_warning_is_not_a_setting(self):
        code = "import sys; sys.stderr.write('⚠ out of sync'); print(9240)"
        self.assertEqual(pair.run([sys.executable, "-X", "utf8", "-c", code], quiet=True), (0, "9240\n"))
        self.assertIn("out of sync", pair.run([sys.executable, "-X", "utf8", "-c", code])[1])

    def test_gives_up_kindly(self):
        c = Computer(installed=False)
        c.sleep = lambda s: setattr(c, "ticks", c.ticks + 200)
        with self.assertRaises(pair.Stop) as e:
            self.setup_on(c)
        self.assertIn("carries on from here", str(e.exception))

    def test_check_tells_about_alerts_without_failing(self):
        # A phone that is connected but can't be alerted yet, or a missed alert, is worth saying. It isn't a broken setup.
        root = delivery.root()
        (root / "devices").mkdir(parents=True, exist_ok=True)
        phone = root / "devices" / "check-phone.json"
        phone.write_text(json.dumps({"kinds": {}}))
        delivery._write(root / "bridge.json", {"version": delivery.VERSION})
        delivery.note({"id": "e" * 32, "kind": "done"}, "check-phone", "waiting")
        s = {"webapp.enabled": "true", "webapp.public_url": "https://x.example", "webapp.port": "9120"}
        out = io.StringIO()
        try:
            with unittest.mock.patch.object(pair, "setting", lambda k: s.get(k, "")), \
                    unittest.mock.patch.object(pair, "alive", lambda b: {"version": "1"}), \
                    contextlib.redirect_stdout(out):
                code = pair.check()
        finally:
            phone.unlink()
            (root / "sent.jsonl").unlink()
        self.assertEqual(code, 0, out.getvalue())
        self.assertIn("hasn't said how to reach it", out.getvalue())
        self.assertIn("Last alert: waiting", out.getvalue())

    def test_link(self):
        s = pair.Setup(types.SimpleNamespace(address=None, username="a b"))
        s.address = f"https://{HOST}:44300"
        s.username = "a b"
        u = urllib.parse.urlsplit(s.link("c+/=", "k"))
        q = dict(urllib.parse.parse_qsl(u.query))
        self.assertEqual((u.scheme, u.netloc, q), ("hermsight", "pair", {"u": s.address, "c": "c+/=", "k": "k", "n": "a b"}))
        self.assertLessEqual(len(qr.encode(s.link("x" * 43, "y" * 64))), 73)

    def test_page_is_local_and_secret(self):
        p = pair.Page()
        try:
            p.show("hermsight://pair?u=1")
            s = json.load(urllib.request.urlopen(p.url + "/state"))
            self.assertEqual(s["link"], "hermsight://pair?u=1")
            self.assertIn("<svg", s["svg"])
            for r in (urllib.request.Request(p.url.rsplit("/", 1)[0] + "/"), urllib.request.Request(p.url, headers={"Host": "evil.test"})):
                with self.assertRaises(urllib.error.HTTPError):
                    urllib.request.urlopen(r)
        finally:
            p.close()


unittest.main()
