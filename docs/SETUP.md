# Setting up and building Hermsight

A native iPhone app for the Hermes Agent running on your own computer. No accounts and no server in between.

The name is Hermes and sight: you keep your agent in sight. Hermes Agent belongs to Nous Research, and their name appears only to say what the app works with.

## Put it on your iPhone with TestFlight (Apple Developer Program, no cable)

1. Join the Apple Developer Program ($99 a year): in the Apple Developer app on the iPhone, Account, Enroll Now.
2. In Xcode: Settings, Apple Accounts, add the same Apple Account.
3. Once: `tools/set-id.sh TEAMID` (on developer.apple.com/account, Membership details). It is kept on this Mac, out of git. Building your own version? Add an id of your own: `tools/set-id.sh com.yourname.hermsight TEAMID`.
4. On appstoreconnect.apple.com: Apps, +, New App. Platform iOS, the id from step 3, and a name. If the name is taken, pick another.
5. `tools/testflight.sh`. It builds and uploads; run it again for every update.
6. In App Store Connect, TestFlight, make an internal group and add yourself. Then install Apple's TestFlight app on the iPhone and accept.

TestFlight builds have Apple push turned on. They stop after 90 days; upload again before then.

Run the upload while the Mac is unlocked. Xcode keeps your Apple Account sign-in where macOS locks it together with the screen, and a signed build started on a locked Mac makes Xcode forget the account: uploads then fail with "Failed to Use Accounts" until you press Sign In… again, even though Xcode's settings still list the account. The script refuses to start on a locked Mac for that reason (`tools/testflight.sh --wait` waits for you to unlock it). An App Store Connect key takes the Apple Account out of the upload altogether; the top of `tools/testflight.sh` says where it goes.

To use your own Apple push key: Certificates, Identifiers & Profiles, Keys, +, Apple Push Notifications service. Save the downloaded file in `~/.hermes/hermsight/` and write `apns.json` as described under Instant alerts.

## Or with a cable (free)

1. In Xcode: Settings, Apple Accounts, add your Apple Account.
2. Give the app its own id. Any reverse domain works, for example `tools/set-id.sh com.yourname.hermsight`.
3. Plug in the iPhone, trust the Mac, and turn on Developer Mode (iPhone Settings, Privacy & Security).
4. Open `Hermsight.xcodeproj`, choose the **Hermsight Sideload** scheme and your iPhone, pick your team under Signing for the app, widget and share targets, and press Run.
5. On the iPhone: Settings, General, VPN & Device Management, trust your certificate.

A free Apple Account has limits Apple sets: the app stops opening after 7 days until you press Run again, and Apple push isn't available.

## Connect

On the computer that runs Hermes, on any system:

    hermes plugins install alemamr/hermsight/bridge/hermsight-push --enable --force
    hermes hermsight

From a copy of this project on a Mac or Linux, `bridge/install.sh` does the first step.

It checks everything first and changes only what's missing: the plugin, Hermes's web connection, a sign-in, Tailscale and a private address. It never replaces an existing Tailscale share, refuses a public one, and asks before restarting a busy Hermes. Then it shows a QR code, in the browser or, without a screen, in the terminal. In the app: Get started, and scan.

The code holds a one-time sign-in from Hermes itself, good for two minutes and one use. It never contains your password. `hermes hermsight check` says what works and what doesn't. Without Tailscale, use your own https address: `hermes hermsight --address https://…`.

When something is wrong later, the app's "Fix" names the problem (offline, Tailscale off, different Tailscale account, computer asleep, Hermes stopped…), says what to do, and reconnects by itself.

### Other places

- **A server, over SSH, or a NAS:** the code appears in the terminal. Links to open appear as text; open them anywhere.
- **Docker:** Tailscale belongs on the computer around the container. Run the container with `--network host` (or publish port 9120 to 127.0.0.1 and set `webapp.host` to `0.0.0.0`). There, `tailscale serve --bg 9120`. Then, with the address it prints: `docker exec -it hermes hermes hermsight --address https://…`.
- **WSL:** works like Linux. If Tailscale is only on Windows, that one is used. Not covered by the tests.
- **Hermes in a terminal window:** it can't restart itself, so setup asks you to start it again and carries on. `hermes gateway install` makes it start by itself, so alerts also come after a reboot.

## Instant alerts

The setup above installs the plugin. Hermes loads it straight away; no restart.

- **The app from TestFlight or the App Store:** alerts work once the plugin is installed. Setup turns them on and says so when they are ready. They arrive with the app closed.
- **A build of your own, without a paid Apple Developer account:** Apple gives it no alerts. You can turn on ntfy under Settings › Notifications › Advanced. Those alerts pass through ntfy's public server under a random topic, and leave the contents out unless you choose to include them.
- **A build of your own, with a paid Apple Developer account:** create an APNs key and save `~/.hermes/hermsight/apns.json`:
  `{"key_path": "~/.hermes/hermsight/AuthKey_XXXX.p8", "key_id": "XXXX", "team_id": "YYYY"}`. Use the normal **Hermsight** scheme. Approve and Deny then work from the lock screen.

`bridge/uninstall.sh` removes everything and keeps your boards.

## Run the relay

One small program, no database. With a free Cloudflare account:

1. In `relay/wrangler.toml`, set `APNS_TOPIC` to your app id. Your team id and key id go on the command line in the next step, so they stay out of the file.
2. `cd relay && npx wrangler login`, then `sh deploy.sh`. It reads your Team ID from `Config/Team.xcconfig` and the key id from the key's file name, and passes both, so a deploy never leaves them blank (`npx wrangler deploy --var APNS_TEAM_ID:<your team id> --var APNS_KEY_ID:<your key id>` does the same by hand; a plain `npx wrangler deploy` breaks every alert). Cloudflare asks you to pick a free `workers.dev` name the first time.
3. `sh secrets.sh` sets the two secrets: a random `RELAY_SECRET`, made once and never replaced, and `APNS_KEY` from your `.p8` file. Put the address the deploy printed in `AlertRelay.deployed` in `App/Services/Push.swift`, and allow it in the "Only expected addresses" line of `tools/privacy-check.sh`.

Or on any Linux host with Node 22+: `RELAY_SECRET=… APNS_KEY_FILE=… APNS_KEY_ID=… APNS_TEAM_ID=… APNS_TOPIC=… node server.mjs`, behind HTTPS, with your web server's access log turned off.

## Voices for reading aloud

The app’s Voice screen lists the voices Hermes has: the kind it is set to, and every entry under `tts.providers` in its `config.yaml`. Choosing one sets `tts.provider`, which changes how Hermes sounds everywhere it speaks. The reading speed is applied on the phone, so it works with any voice.

To add a voice that runs on your computer, give Hermes a command that turns a text file into a sound file. `label` and `description` are what the app shows:

```yaml
tts:
  providers:
    my-voice:
      type: command
      label: My voice
      description: Runs on this computer
      command: 'my-tts --text-file {input_path} --out {output_path}'
      output_format: wav
```

If the command fails, the app reads with the iPhone's voice instead. Don't delete an entry while it is the one in use: Hermes falls back to its default, Edge, which sends the text to Microsoft.

## What is kept on the computer

Alerts, goals, playbooks and progress are kept in `~/.hermes/hermsight/app.json` on the computer, so they survive reinstalling.

## Develop

- `tools/genproj.py` writes the Xcode project; new files in `App`, `Widgets` or `Shared` need no project edit.
- `xcrun swift-format format -i -r App HermsightKit …` formats the code; the rules are in `.swift-format`.
- `swift test --package-path HermsightKit` runs the logic tests. `HERMSIGHT_LAB=<url>` also runs them against a throwaway gateway. Never point it at a real one.
- `tools/test.sh` runs the logic and push plugin tests, `tools/uitest.sh` whole journeys in the Simulator.
- `tools/before-push.sh` runs what GitHub no longer runs on each push, because it needs a Mac. Before an upload to TestFlight, also start GitHub's own Mac checks: `gh workflow run Checks` and `gh workflow run Systems`.
- Board alerts are worked out twice, in `Watch.swift` and `bridge/hermsight-push/watch.py`. `bridge/tests/watch_vectors.json` is run by both and keeps them the same.
