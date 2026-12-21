"""Starts and stops a throwaway Hermes for testing the app, each in a folder of its own. Run it as tools/lab.sh.

    tools/lab.sh up   --home <empty folder> [--port 9300] [--scenario day.json] [--hold]
    tools/lab.sh play --home <that folder>      begins a day that was started with --hold
    tools/lab.sh down --home <that folder>

`up` prints the address to sign in at and returns once the lab is ready; the lab keeps running. `down` stops it and
deletes the folder. The folder is the lab's whole world: its Hermes folder is <folder>/.hermes, and the gateway runs
confined to it by macOS, so it can't change a file anywhere else, can't read the Hermes of the person running it, and
can't reach past this computer. It never starts in, or anywhere above, a real Hermes folder. See docs/LAB.md.
"""
import argparse
import json
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import time

MARK = ".hermsight-lab"
HERE = pathlib.Path(__file__).resolve().parent


class Refused(Exception):
    """Why a folder can't be a lab's home."""


def real_home():
    """The home folder of whoever is running this, whatever HOME has been set to."""
    try:
        import pwd
        return pathlib.Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()
    except (ImportError, KeyError):
        return pathlib.Path(os.path.expanduser("~")).resolve()


def real_hermes(home=None, env=None):
    """Every Hermes folder that must be left alone: the usual one and any the environment points at."""
    env = os.environ if env is None else env
    found = {(home or real_home()) / ".hermes"}
    if env.get("HERMES_HOME"):
        found.add(pathlib.Path(env["HERMES_HOME"]).expanduser())
    return {p.resolve() for p in found}


def guard(folder, home=None, env=None, fresh=True):
    """The folder as a safe place for a lab, or Refused with the reason. `fresh` is for starting: the folder must be
    empty or new. Stopping instead requires the mark a lab leaves in its own folder."""
    if not str(folder or "").strip():
        raise Refused("Give the lab a folder of its own with --home.")
    path = pathlib.Path(folder).expanduser().resolve()
    home = (home or real_home()).resolve()
    for real in real_hermes(home, env):
        if path == real or real in path.parents:
            raise Refused(f"{path} is inside a real Hermes folder ({real}). A lab never runs there.")
        if path == real.parent or path in real.parents:
            raise Refused(f"{path} holds a real Hermes folder ({real}). Pick an empty folder somewhere else.")
    if path == home or path in home.parents:
        raise Refused(f"{path} is your home folder or above it. Pick an empty folder somewhere else.")
    if path.exists() and not path.is_dir():
        raise Refused(f"{path} is a file, not a folder.")
    marked = (path / MARK).is_file()
    if fresh:
        if path.exists() and any(path.iterdir()) and not marked:
            raise Refused(f"{path} is not empty and was not made by a lab. Pick an empty folder.")
    elif not marked:
        raise Refused(f"{path} was not made by a lab (it has no {MARK} file), so it is left alone.")
    return path


def install(hermes=None, home=None):
    """The folders the Hermes program itself is read from. The lab may read these and nothing else of a real Hermes.
    Only ever the program: never a folder that holds the home folder, and never anything that isn't there."""
    home = (home or real_home()).resolve()
    start = pathlib.Path(hermes or shutil.which("hermes") or "hermes")
    found, seen = set(), set()
    todo = [start]
    while todo:
        p = todo.pop()
        if p in seen or not p.exists():
            continue
        seen.add(p)
        found.add(p.resolve())
        try:  # the launcher is often a two-line script that names the real program
            head = p.read_bytes()[:2000].decode("utf-8", "replace")
        except OSError:
            head = ""
        if head.startswith("#!"):
            for word in head.split():
                w = pathlib.Path(word.strip('"\''))
                if w.is_absolute() and w.is_file() and w not in seen:
                    todo.append(w)
    roots = set()
    for p in found:
        for up in (p, *p.parents):
            if up.name in ("hermes-agent", "tools") and up.parent.name == ".hermes":
                roots.add(up)
                break
        else:
            roots.add(p)
    for extra in list(roots):
        if extra.name == "hermes-agent" and (extra.parent / "tools").is_dir():
            roots.add(extra.parent / "tools")
    # A folder that the home folder sits in would open everything. Nothing that wide is ever allowed.
    return sorted(r for r in roots if r != home and r not in home.parents and len(r.parts) > 2)


def profile(folder, home=None, reads=(), browser=False):
    """The macOS sandbox rules for a lab's gateway and everything it starts. Later rules win over earlier ones."""
    home = (home or real_home()).resolve()
    q = lambda p: '"' + str(p).replace("\\", "\\\\").replace('"', '\\"') + '"'  # noqa: E731
    lines = [
        "(version 1)",
        "(allow default)",
        "; Nothing may be changed outside the lab's own folder.",
        "(deny file-write*)",
        f"(allow file-write* (subpath {q(folder)}))",
        '(allow file-write* (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper") '
        '(regex #"^/dev/(ttys|fd/|ptmx)"))',
        "; Nothing of the person's own may be read: not their Hermes, not their files.",
        f"(deny file-read* (subpath {q(home)}))",
        f"(allow file-read-metadata (literal {q(home)}) (literal {q(home / '.hermes')}) (literal {q(home / '.local')}) "
        f"(literal {q(home / '.local/bin')}))",
        *(f"(allow file-read* (subpath {q(p)}))" if pathlib.Path(p).is_dir() else f"(allow file-read* (literal {q(p)}))"
          for p in reads),
        f"(allow file-read* (subpath {q(folder)}))",
        "; Nothing past this computer.",
        "(deny network*)",
        '(allow network-outbound (remote ip "localhost:*"))',
        '(allow network-inbound (local ip "localhost:*"))',
        '(allow network-bind (local ip "localhost:*"))',
        "; Sockets that are files: the lab's own, wherever it likes inside its folder, and the system's.",
        f"(allow network-bind (local unix-socket (subpath {q(folder)})))",
        f"(allow network-inbound (local unix-socket (subpath {q(folder)})))",
        f"(allow network-outbound (remote unix-socket (subpath {q(folder)})))",
        '(allow network-outbound (remote unix-socket (subpath "/private/var/run")) '
        '(remote unix-socket (subpath "/var/run")))',
    ]
    if browser:
        # Chrome will not start without a lock of its own, which it keeps in the Mac's per-user temporary folder
        # whatever it is told about temporary folders. That one folder of Chrome's, and nothing beside it.
        own = r'#"^(/private)?/var/folders/[^/]+/[^/]+/T/(com\.google\.chrome\.for\.testing|org\.chromium\.Chromium)\.[A-Za-z0-9]+(/|$)"'
        lines += [
            "; Chrome's own lock folder, so Hermes's browser can run inside the lab.",
            f"(allow file-write* (regex {own}))",
            f"(allow network-bind (local unix-socket (regex {own})))",
            f"(allow network-inbound (local unix-socket (regex {own})))",
            f"(allow network-outbound (remote unix-socket (regex {own})))",
        ]
    return "\n".join(lines) + "\n"


def processes(hermes_home):
    """Every process started with this folder as its Hermes home."""
    try:
        out = subprocess.run(["ps", "eww", "-ax", "-o", "pid=,command="], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    want = f"HERMES_HOME={hermes_home}"
    found = []
    for line in out.splitlines():
        pid, _, rest = line.strip().partition(" ")
        if pid.isdigit() and int(pid) != os.getpid() and any(w == want for w in rest.split(" ")):
            found.append(int(pid))
    return found


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except (OSError, TypeError):
        return False


def up(a):
    folder = guard(a.home)
    browses = False
    if a.scenario:
        sys.path.insert(0, str(HERE))
        import scenario
        # A mistake in the file is reported now, before anything is started.
        browses = scenario.load(a.scenario).browses
    folder.mkdir(parents=True, exist_ok=True)
    mark = folder / MARK
    if mark.is_file():
        old = json.loads(mark.read_text("utf-8") or "{}")
        if alive(old.get("pid")):
            raise Refused(f"A lab is already running in {folder} (address http://lab.localhost:{old.get('port')}).")
    (folder / "tmp").mkdir(exist_ok=True)
    sandbox = folder / "lab.sb"
    if sys.platform == "darwin" and shutil.which("sandbox-exec"):
        sandbox.write_text(profile(folder, reads=install(), browser=browses), "utf-8")
    else:
        print("This computer has no sandbox-exec, so the lab is NOT confined to its folder.", file=sys.stderr)
    (folder / "play").unlink(missing_ok=True)
    # Hermes's browser helper talks over a socket that is a file, and such a file's whole path has to fit in about
    # a hundred characters. It gets the shortest folder the lab can offer.
    (folder / "r").mkdir(exist_ok=True)
    if browses and len(str(folder)) > 68:
        raise Refused(f"{folder} is too long a path for a lab that uses the browser. Its browser helper keeps a "
                      "socket inside the lab, and the whole path of a socket has to fit in about a hundred "
                      "characters. Pick a folder whose path is under 68 characters.")
    env = {**os.environ, "LAB_ROOT": str(folder), "LAB_PORT": str(a.port), "TMPDIR": str(folder / "tmp"),
           "BH_RUNTIME_DIR": str(folder / "r"),
           "LAB_HOLD": "1" if a.hold and a.scenario else "",
           "LAB_SANDBOX": str(sandbox) if sandbox.exists() else "", "LAB_SCENARIO": str(pathlib.Path(a.scenario).resolve())
           if a.scenario else ""}
    env.pop("HERMES_HOME", None)
    log = folder / "lab.log"
    with open(log, "w", encoding="utf-8") as out:
        p = subprocess.Popen([sys.executable, "-B", str(HERE / "lab.py")], env=env, stdout=out, stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL, start_new_session=True, cwd=str(folder))
    mark.write_text(json.dumps({"pid": p.pid, "port": a.port, "scenario": a.scenario or ""}), "utf-8")
    end = time.time() + 60 + int(os.environ.get("LAB_PATIENCE", "180"))
    ready = None
    while time.time() < end and p.poll() is None and ready is None:
        time.sleep(1)
        ready = next((line for line in log.read_text("utf-8", "replace").splitlines() if line.startswith("ready ")), None)
    if ready is None:
        tail = "\n".join(log.read_text("utf-8", "replace").splitlines()[-25:])
        for pid in [p.pid, *processes(folder / ".hermes")]:
            if alive(pid):
                os.kill(pid, signal.SIGTERM)
        raise Refused(f"The lab did not start. The end of {log}:\n{tail}")
    said = dict(line.split(" ", 1) for line in log.read_text("utf-8", "replace").splitlines()
                if line.split(" ", 1)[0] in ("token", "scenario") and " " in line)
    address = f"http://lab.localhost:{a.port}"
    print(f"address   {address}")
    print("sign in   tester / lab-pass-1")
    if said.get("token"):
        print(f"token     {said['token']}")
    print(f"scenario  {said.get('scenario', 'none: the stand-in model answers what it is told')}")
    print(f"confined  {'yes, to ' + str(folder) if sandbox.exists() else 'NO'}")
    print(f"log       {log}")
    print("launch    SIMCTL_CHILD_HERMSIGHT_CLEAN=1 "
          f"SIMCTL_CHILD_HERMSIGHT_AUTOLOGIN=\"{address}|tester|lab-pass-1\" "
          "xcrun simctl launch <device> app.hermsight.ios -installed YES -demo NO -agreed YES")
    if a.hold and a.scenario:
        print(f"begin     tools/lab.sh play --home {folder}     (the day waits for this; sign the app in first)")
    print(f"stop      tools/lab.sh down --home {folder}")


def play(a):
    folder = guard(a.home, fresh=False)
    mark = json.loads((folder / MARK).read_text("utf-8") or "{}")
    if not alive(mark.get("pid")):
        raise Refused(f"No lab is running in {folder}.")
    (folder / "play").write_text("", "utf-8")
    print(f"playing   {mark.get('scenario') or 'nothing: this lab was started without a scenario'}")


def down(a):
    folder = guard(a.home, fresh=False)
    try:
        pid = json.loads((folder / MARK).read_text("utf-8") or "{}").get("pid")
    except ValueError:
        pid = None
    if alive(pid):
        os.kill(pid, signal.SIGTERM)
        end = time.time() + 45
        while alive(pid) and time.time() < end:
            time.sleep(0.5)
    left = processes(folder / ".hermes") + ([pid] if alive(pid) else [])
    for p in left:
        try:
            os.kill(p, signal.SIGKILL)
        except OSError:
            pass
    time.sleep(0.5 if left else 0)
    if not a.keep:
        shutil.rmtree(folder, ignore_errors=True)
    print(f"stopped   {folder}" + ("" if not a.keep else " (folder kept)")
          + (f"; {len(left)} leftover process(es) ended" if left else ""))


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/lab.sh", description="A throwaway Hermes for testing the app.")
    sub = ap.add_subparsers(dest="what", required=True)
    u = sub.add_parser("up", help="start a lab in an empty folder")
    u.add_argument("--home", required=True, help="an empty folder: the lab's whole world")
    u.add_argument("--port", type=int, default=9240, help="where the app signs in; the two after it are used too")
    u.add_argument("--scenario", help="a scenario file to play (docs/LAB.md)")
    u.add_argument("--hold", action="store_true", help="set the scene, then wait for `play` before the day begins")
    pl = sub.add_parser("play", help="begin a day that was started with --hold")
    pl.add_argument("--home", required=True)
    d = sub.add_parser("down", help="stop a lab and delete its folder")
    d.add_argument("--home", required=True)
    d.add_argument("--keep", action="store_true", help="stop it and leave the folder for a look")
    a = ap.parse_args(argv)
    try:
        if a.what == "up" and not 1024 < a.port < 65500:
            raise Refused("Pick a port between 1025 and 65499.")
        {"up": up, "play": play, "down": down}[a.what](a)
    except Refused as ex:
        print(f"lab: {ex}", file=sys.stderr)
        return 2
    except Exception as ex:  # a scenario that can't be played
        if type(ex).__name__ == "Wrong":
            print(f"lab: {ex}", file=sys.stderr)
            return 2
        raise
    return 0


if __name__ == "__main__":
    sys.exit(main())
