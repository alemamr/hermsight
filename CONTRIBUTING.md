# Contributing

Bug reports, fixes and ideas are welcome. For anything large, open an issue first so nobody's work is wasted. Security problems go [the private way](SECURITY.md).

## Get it running

You need a Mac with Xcode 27 or later. Open `Hermsight.xcodeproj`, choose the **Hermsight** scheme and a simulator, and press Run. Tap **Look around with sample data** to use the whole app without a Hermes. Before building for your own iPhone, give it your own id: `tools/set-id.sh com.yourname.hermsight`.

## Promises a change has to keep

1. **Nothing is collected.** No analytics, logging, tracking or third-party packages. `tools/privacy-check.sh` fails if any appear.
2. **Nothing is lost or sent twice.** A message, alert or edit survives a dropped connection, a restart and a reload.
3. **Boards and links are untrusted.** They can be written by an agent that reads the open web. See the hostile-input tests.
4. **Swift and Python agree.** Board rules exist in both; `bridge/tests/watch_vectors.json` is run by both.
5. **Everyone can use it.** VoiceOver labels, Dynamic Type up to the largest size, Reduce Motion.

## Before you send it

```
xcrun swift-format lint --strict -r --configuration .swift-format App Notify Share Shared HermsightKit UITests Widgets
tools/privacy-check.sh && tools/test.sh && node --test relay/*.test.mjs && tools/build.sh
```

Add a test that fails without your change. The Xcode project is generated: change `tools/genproj.py`, not the project file. Never point `HERMSIGHT_LAB` at a Hermes you use.

By contributing you agree that your work is licensed under the [Mozilla Public License 2.0](LICENSE), and you confirm that you have the right to license it. Sign your commits off with `git commit -s` ([Developer Certificate of Origin](https://developercertificate.org)).
