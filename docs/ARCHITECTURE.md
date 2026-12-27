# Architecture

## Principles

1. **The person's computer is the source of truth.** The phone caches; it never owns data.
2. **One writer per file.** Hermes writes boards, the phone writes edits, and neither touches the other's file.
3. **Write first, send second.** Messages, alerts and shared items are stored before delivery is attempted, with ids fixed at creation, so any retry is safe.
4. **Nothing readable leaves the person's devices.**
5. **No dependencies** unless the platform can't do it. There are none.

## Connection

Sign-in is Hermes's own native-app flow (RFC 8252, PKCE S256). Tokens live in the Keychain of that device only. Refreshing is single-flight: rotating one refresh token twice would sign the person out. The WebSocket is opened with a single-use ticket.

Every event carries a sequence number and a replay epoch. After a drop the client asks for what it missed. If the server can't replay that far, it loads a full snapshot. Events that arrive during a rebuild wait, so the transcript never goes backwards. Streaming text is applied in 45 ms batches, and Markdown is parsed incrementally, so a fast reply doesn't redraw the screen per token.

## Sending

Each message gets an id, is written to the outbox, and is then delivered, oldest first, one at a time per chat. Hermes ignores an id it has already accepted. A conflict on a known id means an earlier attempt got through, so it counts as delivered.

## Boards

`~/.hermes/hermsight/boards/<id>.json` is written by Hermes; `<id>.edits.json` by the phone. Edits are laid over the board by row id and drop out once Hermes has folded them in. Decoding is per widget: one malformed part never hides the rest. The text comes from an agent that reads the open web, so links are limited to web schemes and action buttons show the exact message before sending it.

`BoardFacts` flattens a board into comparable facts. Alerts, history, goals and loose ends all read it, so they can't disagree.

## The browser view

The plugin answers five calls on the gateway's own socket, `plugin.hermsight-push.browser.status`, `frame`, `take`, `give` and `act`, so pictures and touches travel on the app's signed-in connection and nowhere else. It finds Hermes's browsers where Hermes keeps them: the profile named in `browser.user_data_dir`, or the throwaway profiles under `cache/browser/chromium`, one per chat. Each has a DevTools port on the loopback address, and the plugin checks that what answers there is the browser that wrote the note before using it. With `browser.use_real_profile` on, there is no view at all.

`frame` is one JPEG of the visible page. The app asks about four times a second while the view is open and holds only the newest. `take` hands out a key. While it is good, a `pre_tool_call` hook refuses Hermes's own browser tools with fixed words, and `act` passes a tap, a scroll, typing or a key to the page. The key stops being good when it is handed back, 45 seconds after the app last asked, or 3 minutes after the last touch. Hermes closes a browser it has not used for two minutes, so while the key is good the plugin tells Hermes the browser is in use.

`BrowserScreen` in the kit works out what the view says from what is known: connecting, live, a picture that is old and how old, unreachable, closed, no view, or an older plugin. `BrowserModel` in the app has a browser of its own for the sample data that answers the same five calls, and can act out each kind of trouble for the UI tests.

## Pages Hermes makes

`PageRoom` in the kit is the web view for pages Hermes made. A page and its files are served to it under a scheme of its own, `hermes-page:`, by a handler that asks the person's computer for each file over the signed-in connection. `PageRules` decides which files: what is in the page's folder or below it, and pictures from anywhere, because Hermes often keeps those elsewhere. Every file goes out with a content policy, a content rule list blocks the same things one layer down, and a script that runs first removes WebRTC. Each page has a persistent data store named by a hash of its path, so a game keeps its progress and no page reads another's. Closing a page sends it to an empty one first, because many games save as they are left. `PageRoomTests` runs a page that tries some thirty ways out against a listener on the same computer and expects to hear nothing. `tools/privacy-check.sh` fails if another web view appears, apart from the one under Links, or one of these layers goes.

## Links

A web address alone on its line, with or without a title, becomes `MarkdownBlock.link`, and `LinkCard` shows it as a button that always names the site. Only `https` addresses with no user name in them count, and at most two in one paragraph, so a list of sources stays a list. A tap opens the page in `SFSafariViewController`, Apple's own browser view, over the chat. The app can't read what happens in it, and nothing is fetched before the tap. A page there may ask for the microphone, and iOS puts that question to the person. `tools/privacy-check.sh` allows that view in this one file.

A link to the computer the app is connected to, by the same host name, opens in `OwnPageView` instead: a web view that fills the screen, because there is no stranger's site to name. It has no saved data, a content rule list drops every request that isn't to the address and port the page came from, a link that leads elsewhere opens in Safari, and the app hands the page nothing but its name in the user agent. The first time a page there wants the microphone the app asks, and remembers a yes for that address. The camera is refused. `OwnPage` in the kit holds the rules.

`made.py` in the plugin notes each file Hermes writes, generates or hands over in `hermsight/made.jsonl`, by path. `plugin.hermsight-push.made` answers with those that still exist, together with what is in Hermes's own `games`, `reports`, `artifacts` and `documents` folders.

## Alerts

```mermaid
sequenceDiagram
    participant H as Hermes turn
    participant P as Plugin
    participant R as Relay
    participant A as Apple
    participant N as Unlocker on iPhone
    H->>P: finished / needs approval
    P->>P: append to log, put in spool (fsync)
    P->>P: encrypt, pad
    P->>R: address + locked bytes
    R->>R: open address, sign
    R->>A: push token + locked bytes
    A->>N: deliver
    N->>N: decrypt, show
    Note over P,R: no answer? retry with backoff, then the next channel
    Note over N: missed? the app reads the log when it opens
```

Hooks only append and return, so they never slow a turn. One worker per machine (file lock) sends. Hermes reloads every plugin when any one changes, possibly mid-task: turns in progress live outside the module, and the old worker hands over.

The relay stores nothing. Registering returns the phone's push token encrypted with the relay's key, and the phone gives that to its own computer. The relay therefore needs no database and has no list of who uses it.

## Privacy by construction

Ephemeral network sessions with no cache or cookies. Caches excluded from backup. Keychain items device-only and cleared on a fresh install. A window above everything covers the screen in the app switcher. Signing out removes the phone from the computer. `tools/privacy-check.sh` enforces the rest.

## Decisions

| Decision | Instead of | Because |
|---|---|---|
| Native SwiftUI | Web wrapper, React Native | The problems are alerts, background work and widgets, where a wrapper is weakest |
| Boards as files Hermes writes | A database and a sync service | Any model can write JSON, the person can read it, and there's no server |
| Stateless relay | A database of devices | Nothing to leak, nothing to delete |
| Own encryption of alerts | Trusting the transport | Apple and the relay operator shouldn't have to be trusted |
| Deterministic brief and loose ends | Asking a model to summarise | It must never invent something that needs attention |
| Progress counted in weeks, capped daily | Daily streaks | Rest shouldn't be punished, and there should be nothing to grind |

## Testing

- **Pure logic** (`HermsightKit`): transcript reduction, Markdown, boards, alerts, history, goals, encryption, pairing, diagnosis.
- **Shared vectors**: alert rules and locked alerts are produced by one language and checked by the other.
- **End to end** against a sandboxed real Hermes with a fake model: streaming, interruption, approvals, replay, files, schedules, pairing, sharing, alerts from the computer.
- **Plugin**: retries, reloads mid-task, setup from 16 starting points, what may reach a log.
- **Relay**: malformed input, limits, every answer Apple gives, HTTP/2 reconnects.
- **In the Simulator**: whole journeys, hundreds of random taps, Apple's accessibility audit.
- **By hand in the Simulator**: every screen, light and dark, largest text, offline, app killed.
- **On each system**: a real Hermes on macOS, Windows, Linux and Docker, set up from nothing, sending every kind of alert (`bridge/tests/live.py`, `live_setup.py`).
- **When**: every push runs the Linux and Windows checks on GitHub. The ones that need a Mac run on your own with `tools/before-push.sh`, and on GitHub when started by hand (`gh workflow run Checks`, `gh workflow run Systems`), before each upload to TestFlight.
- **On a real iPhone**: a locked alert sent through the relay and Apple's push service, unlocked and shown on the Lock Screen.
- **Against a lab Hermes** (`bridge/tests/lab.py`): a scripted model asks five questions at once, starts helpers, stops for approvals and points at a page, while a second client joins late. The lab has its own home folder, so nothing signed in to it can reach a real `~/.hermes`.
- **Replayed from a real session**: the row and event shapes one long chat produced (summaries mid-turn, helper reports, failed turns, a phone that joined late) are unit tests in `RealSessionTests`.
- **Not yet**: answering an approval from the Lock Screen of a real iPhone (the alert's actions and the card's buttons), a page with pictures on a real iPhone, camera, Face ID, WSL.
