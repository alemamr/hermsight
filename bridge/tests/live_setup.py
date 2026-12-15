"""Connects a phone to a Hermes that was never set up for one: `hermes hermsight`, from nothing to connected.

Needs lab.localhost in the hosts file. Like live.py, it uses a throwaway HERMES_HOME and starts its own Hermes.
"""
import os
import shlex
import shutil
import subprocess
import sys
import threading
import time

import live
from live import HERE, HERMES, HOME, hermes, wait

ADDRESS = f"http://lab.localhost:{live.PORT}"
CONFIG = live.CONFIG.replace(f'webapp: {{enabled: true, port: {live.PORT}, public_url: "{live.BASE}"}}',
                             f"webapp: {{port: {live.PORT}}}")

if __name__ == "__main__":
    for s in (sys.stdout, sys.stderr):
        s.reconfigure(encoding="utf-8", errors="replace")
    assert "public_url" not in CONFIG
    HOME.mkdir(parents=True, exist_ok=True)
    (HOME / "config.yaml").write_text(CONFIG, "utf-8")
    shutil.copytree(HERE / "hermsight-push", HOME / "plugins/hermsight-push", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("__pycache__"))
    pair = live.load_pair()
    live.serve(live.Model, live.MODEL)
    local = f"http://127.0.0.1:{live.PORT}"
    start = shlex.split(os.environ["LIVE_GATEWAY"]) if os.environ.get("LIVE_GATEWAY") else HERMES
    service = "service" in sys.argv[1:]
    out = open(HOME / "gateway.out", "ab")

    def gateway():
        if service:
            for step in ("install", "start"):
                code, text = hermes("gateway", step, stdin="y\n" * 5)
                print(step, code, text.strip()[-300:], flush=True)
            return None
        return subprocess.Popen([*start, "gateway", "run"], env=live.ENV, stdin=subprocess.DEVNULL, stdout=out, stderr=out)

    said, ok, g = [], False, None
    try:
        g = gateway()
        wait("the worker", (HOME / "hermsight/bridge.json").exists, 600)
        p = subprocess.Popen([*HERMES, "hermsight", "--address", ADDRESS, "--terminal"], env=live.ENV, text=True,
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             encoding="utf-8", errors="replace")

        def read():
            global g
            for line in p.stdout:
                said.append(line)
                if "█" not in line:
                    print("   ", line.rstrip()[:150], flush=True)
                if "Start Hermes again" in line:  # as the person would
                    g = gateway()
        threading.Thread(target=read, daemon=True).start()
        t = time.time()
        wait("a code to scan", lambda: p.poll() is not None or any("Scan this" in x for x in said), 1500)
        assert p.poll() is None, "setup ended early"
        live.phone("iphone")  # what the app does once it has signed in
        wait("the end of setup", lambda: p.poll() is not None, 60)
        assert p.returncode == 0 and any("connected" in x for x in said)
        code, text = hermes("hermsight", "check")
        assert code == 0 and "The address works" in text, text
        ok = True
        print(f"ok    set up from nothing ({time.time() - t:.0f} s)", flush=True)
    finally:
        if not ok:
            print((HOME / "gateway.out").read_text("utf-8", "replace")[-3000:])
            log = HOME / "logs/gateway.log"
            print(log.read_text("utf-8", "replace")[-3000:] if log.exists() else "")
        hermes("gateway", "stop")
        if service:
            hermes("gateway", "uninstall", stdin="y\n")
        elif g:
            live.stop(g)
