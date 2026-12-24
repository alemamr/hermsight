#!/usr/bin/env python3
"""Puts the public places into the app and builds the website. Fill in Config/public.json first, then: tools/links.py

  repo       owner/name on GitHub            contact    an email address people may write to
  site       https://… without a final /     owner      who the privacy policy speaks for
  date       2026-12-31, for the policy      app_store  the App Store link, once there is one
"""
import html
import json
import pathlib
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
C = json.loads((ROOT / "Config/public.json").read_text())
for k, ok in (("repo", r"([\w.-]+/[\w.-]+)?"), ("site", r"(https://[\w./-]*\w)?"), ("contact", r"([^@\s<>\"]+@[^@\s<>\"]+)?"), ("app_store", r"(https://apps\.apple\.com/\S+)?"), ("date", r"(\d{4}-\d\d-\d\d)?")):
    if not re.fullmatch(ok, C[k]):
        sys.exit(f"Config/public.json: “{k}” doesn't look right.")

C["app_id"] = ""
if "--find-app" in sys.argv and not C["app_store"] and C["owner"]:
    # Once the app is in the App Store, the page links to it by itself. The seller has to match, not only the app's id.
    bundle = re.search(r'^APP_ID = "(.*?)"', (ROOT / "tools/genproj.py").read_text(), re.M).group(1)
    try:
        ask = "https://itunes.apple.com/lookup?" + urllib.parse.urlencode({"bundleId": bundle})
        with urllib.request.urlopen(ask, timeout=20) as r:
            found = json.load(r).get("results", [])
        match = next((x for x in found if x.get("sellerName", "").casefold() == C["owner"].casefold()), None)
        C["app_store"] = match["trackViewUrl"].split("?")[0] if match else ""
    except (OSError, ValueError, KeyError) as e:
        print(f"The App Store couldn't be asked ({type(e).__name__}).")
if m := re.search(r"/id(\d+)", C["app_store"]):
    C["app_id"] = m[1]

swift = lambda v: json.dumps(v) if v else "nil"
p = ROOT / "App/Support/Links.swift"
s = p.read_text()
for k in ("repo", "site", "contact"):
    s = re.sub(rf"(static let {k}: String\? = ).*", lambda m: m.group(1) + swift(C[k]), s)
p.write_text(s)

OUT = ROOT / "build/site"
shutil.rmtree(OUT, ignore_errors=True)
OUT.mkdir(parents=True)


def picture(src, out, longest=None, top=None):
    """One picture for the site: made smaller, or only its top rows. macOS has sips for it; elsewhere Pillow does it."""
    if shutil.which("sips"):
        args = ["-s", "format", "jpeg", "-s", "formatOptions", "82"] if out.suffix == ".jpg" else []
        args += ["-Z", str(longest)] if longest else ["--cropToHeightWidth", str(top[1]), str(top[0]), "--cropOffset", "1", "1"]
        subprocess.run(["sips", *args, str(src), "--out", str(out)], check=True, capture_output=True)
        return
    from PIL import Image
    with Image.open(src) as im:
        kept = {"icc_profile": im.info["icc_profile"]} if "icc_profile" in im.info else {}
        im = im.convert("RGB") if out.suffix == ".jpg" else im.copy()
    if longest:
        im.thumbnail((longest, longest), Image.Resampling.LANCZOS)
    else:
        im = im.crop((0, 0, *top))
    im.save(out, **({"quality": 82} if out.suffix == ".jpg" else {}), **kept)


def inline(t):
    t = html.escape(t, quote=False).replace("'", "’")
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", t)
    t = re.sub(r"\*([^*]+)\*", r"<em>\1</em>", t)
    return re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r'<a href="\2">\1</a>', t)


def markdown(text):
    """Just what our own pages use: headings, paragraphs and lists."""
    out = []
    for block in re.split(r"\n\s*\n", text.strip()):
        m = re.match(r"(#{1,3}) (.*)", block)
        if m:
            out.append(f"<h{len(m[1])}>{inline(m[2])}</h{len(m[1])}>")
        elif block.startswith("- "):
            out.append("<ul>" + "".join(f"<li>{inline(x[2:])}</li>" for x in block.split("\n")) + "</ul>")
        else:
            out.append(f"<p>{inline(' '.join(block.split()))}</p>")
    return "\n".join(out)


def fill(t, esc=html.escape):
    """{{name}} is a value; <!--if name-->…<!--end--> stays only when there is one."""
    t = re.sub(r"<!--if (\w+)-->(.*?)(?:<!--else-->(.*?))?<!--end-->", lambda m: m[2] if C[m[1]] else m[3] or "", t, flags=re.S)
    return re.sub(r"\{\{(\w+)\}\}", lambda m: esc(C[m[1]]), t)


def text(name):
    return fill((ROOT / f"site/{name}.md").read_text(), str)


(ROOT / "SECURITY.md").write_text(f"""# Security

Please report problems privately: on GitHub under Security, *Report a vulnerability*{f", or by writing to {C['contact']}" if C["contact"] else ""}. Include what you did, what happened and what you expected. Please don't test against other people's computers or the shared relay.

You'll get an answer within a week. There is no bounty, and you'll be thanked by name if you like.

The [threat model](docs/THREAT_MODEL.md) says what is and isn't protected.
""")
(ROOT / "docs/PRIVACY.md").write_text(text("privacy").rstrip() + "\n")
page = (ROOT / "site/page.html").read_text()
for name, title, body in (("index", "Hermsight", (ROOT / "site/home.html").read_text()),
                          ("privacy", "Privacy policy", "<article>" + markdown(text("privacy")) + "</article>"),
                          ("support", "Support", "<article>" + markdown(text("support")) + "</article>"),
                          ("404", "Not here", "<article><h1>Not here</h1><p>That page doesn’t exist. "
                           "Try <a href=\"{{site}}/\">the start</a>.</p></article>")):
    t = page.replace("[[title]]", title if name == "index" else f"{title} · Hermsight").replace("[[body]]", body).replace("[[page]]", name)
    if name == "404":  # it can be shown for any address, so what it needs is named in full
        t = re.sub(r'href="(?=[a-z0-9]+\.(?:html|css|png))', 'href="{{site}}/', t)
    (OUT / f"{name}.html").write_text(fill(t))
shutil.copy(ROOT / "site/style.css", OUT)
for n in ("today", "chat", "board", "live", "manage"):
    src = next((ROOT / "store/screenshots").glob(f"?-{n}.png"))
    picture(src, OUT / f"{n}.jpg", longest=1300)
picture(ROOT / "App/Assets.xcassets/AppIcon.appiconset/icon.png", OUT / "icon.png", longest=180)
# What a link to the site shows when it's shared: the top of the first screenshot.
today = next((ROOT / "store/screenshots").glob("?-today.png"))
picture(today, OUT / "share.jpg", top=(1320, 693))
missing = [k for k, v in C.items() if not v and k not in ("app_store", "app_id")]
print(f"Website built in {OUT.relative_to(ROOT)}." + (f" Still empty in Config/public.json: {', '.join(missing)}." if missing else ""))
