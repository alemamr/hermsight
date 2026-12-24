# Hermsight

**A private, native iPhone app for [Hermes Agent](https://hermes-agent.nousresearch.com), the AI agent that runs on your own computer.**

Give it work, watch every step, approve what it does, and keep its results on live boards, from anywhere. No account, no analytics, no server that can read your data. The name is Hermes and sight: you keep your agent in sight, and see every step it takes.

![Hermsight](docs/screens.png)

## Why it exists

An agent that works on your computer for an hour is only useful if you find out when it finishes, can answer when it asks, and can find the result later. In a mobile browser, iOS suspends the page, alerts stop and results get lost in the chat history.

## What it fixes

Hermsight is free, with no purchases and no ads.

| Hermes in a phone's browser | With Hermsight |
|---|---|
| You walk away and don't know it finished, failed or is waiting for you | An alert for each, and Approve or Deny from the Lock Screen |
| A browser tab loses its place when you lock the phone or lose signal | The chat catches up from where it was, and what you wrote offline goes out once, in order |
| You can't tell what it's doing | Each search, site, command and file as it happens. Guide it, ask on the side, or stop it |
| Good results sink into old chats | Boards Hermes keeps up to date, with what changed marked and alerts when it matters |
| A site asks Hermes for a code or a sign-in and the run stalls | Watch Hermes’s browser live and take control: do that step yourself, hand it back, and Hermes carries on |
| Skills, models, schedules and memory need a terminal | Manage them from the phone |
| Getting at your computer from outside is hard to do safely | One command and one code to scan. Nothing is opened to the internet |
| Alerts sent through other services can be read there | Locked by your computer, opened on your phone |

## Where Hermes can run

Hermsight doesn't care what your computer is. [These tests](.github/workflows/systems.yml) install a real Hermes on each system, run real tasks with a stand-in model, and check that every kind of alert leaves the computer, encrypted, also when the connection fails or Hermes crashes first. The last step, from Apple to a phone, isn't part of them.

| | |
|---|---|
| **macOS** | Apple silicon |
| **Windows** | 11 on ARM, Server 2025 on Intel/AMD |
| **Linux** | Ubuntu (Intel/AMD and ARM), Debian, Fedora, Arch |
| **Docker** | The official image, Intel/AMD and ARM |

[![Systems](https://github.com/alemamr/hermsight/actions/workflows/systems.yml/badge.svg?branch=main)](https://github.com/alemamr/hermsight/actions/workflows/systems.yml) WSL, servers without a screen and NAS boxes: see [setting up](docs/SETUP.md#other-places).

## How it fits together

```mermaid
flowchart LR
    subgraph phone [iPhone]
        App[Hermsight app]
        NSE[Alert unlocker]
    end
    subgraph computer [Your computer]
        Hermes[Hermes gateway]
        Plugin[hermsight-push plugin]
        Files[(Boards and settings)]
    end
    App <-- "HTTPS + WebSocket over Tailscale" --> Hermes
    Hermes --> Plugin
    Hermes --> Files
    Plugin -- "AES-256-GCM, locked" --> Relay[Relay: no storage, no logs]
    Relay --> Apple[Apple push]
    Apple -- "still locked" --> NSE
```

The app talks only to your Hermes. Alerts are encrypted by your computer and opened on your phone; the relay and Apple carry something they can't read. [Architecture](docs/ARCHITECTURE.md) · [Threat model](docs/THREAT_MODEL.md) · [Privacy](docs/PRIVACY.md)

## How the hard parts work

| Part | How | Where |
|---|---|---|
| Connection | Sequence-numbered replay after a drop, a full snapshot when replay is cut short, heartbeat, backoff with jitter | [Socket](HermsightKit/Sources/HermsightKit/Socket.swift), [Transcript](HermsightKit/Sources/HermsightKit/Transcript.swift) |
| Sending | Outbox on disk, ids fixed at creation, one message at a time, de-duplicated by Hermes | [ChatStore](App/Model/ChatStore.swift) |
| Alerts | Encrypted end to end and padded. The relay is stateless: the address a phone gets is its own push token, encrypted | [relay](relay/core.mjs), [Alerts](HermsightKit/Sources/HermsightKit/Alerts.swift) |
| Pairing | The QR code holds a one-time PKCE code that lasts two minutes, never a password | [pair.py](bridge/hermsight-push/pair.py), [Pairing](HermsightKit/Sources/HermsightKit/Pairing.swift) |
| Live work | Gateway events become steps, plans, helpers and thoughts in one value type, fuzzed with random events | [Transcript](HermsightKit/Sources/HermsightKit/Transcript.swift), [Work](HermsightKit/Sources/HermsightKit/Work.swift) |
| Shared data | One writer per file. Edits are laid over a board by row | [phone.py](bridge/hermsight-push/phone.py), [Board](HermsightKit/Sources/HermsightKit/Board.swift) |
| Board rules | Written in Swift and Python, kept the same by one set of test cases | [Watch.swift](HermsightKit/Sources/HermsightKit/Watch.swift), [watch.py](bridge/hermsight-push/watch.py), [vectors](bridge/tests/watch_vectors.json) |
| Privacy | A check that fails the build if tracking, logging or an unknown address appears | [privacy-check](tools/privacy-check.sh), [PrivacyView](App/Views/Settings/PrivacyView.swift) |
| Speed | A 1,500-row board went from 1.4 s on the main thread to 37 ms off it. The tests hold it there | [SpeedTests](HermsightKit/Tests/HermsightKitTests/SpeedTests.swift) |

## What's in here

- **`App/`** SwiftUI, iOS 26+, Swift 6 strict concurrency, no third-party code. Widgets, Live Activity, Siri and Shortcuts, share sheet.
- **`HermsightKit/`** the logic, as a package with no user interface.
- **`bridge/`** the Hermes plugin (Python, standard library): durable alerts, board rules, and the `hermes hermsight` setup command.
- **`relay/`** the alert relay (about 110 lines, no dependencies). Runs on Cloudflare Workers or any Node host.

## Checks

```
tools/privacy-check.sh     nothing can track, log or phone home
tools/test.sh              logic and plugin tests
node --test relay/*.test.mjs         relay tests
tools/uitest.sh            UI flows, random taps and Apple's accessibility audit
tools/build.sh             the app, with no warnings
tools/before-push.sh       what to run before a push: the checks above, briefly, and live alerts if the plugin changed
```

The logic tests also run end to end against a throwaway Hermes gateway when `HERMSIGHT_LAB` points at one.

**Not covered by automation:** camera, Face ID, real push delivery, and widgets on a Lock Screen. See [testing notes](docs/ARCHITECTURE.md#testing).

[Set it up or build it](docs/SETUP.md) · [Contribute](CONTRIBUTING.md) · [Report a security problem](SECURITY.md)

## License

[Mozilla Public License 2.0](LICENSE): use it, read it, change it, and publish your changes to these files if you distribute them. The name and icon are [not included](TRADEMARKS.md).

Made by [Alemam Alrefaei](https://github.com/alemamr). Hermsight is independent and not affiliated with Nous Research.
