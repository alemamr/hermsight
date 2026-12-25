# The lab: a throwaway Hermes for testing the app

The app is only as good as it is against a real Hermes on a real day: results arriving, a script dying, a helper asking for a code at 1:46 AM, five questions at once, a board that takes four minutes. The lab is a real Hermes gateway with a stand-in model, started in a folder of its own. A scenario file says what the day holds. Everything except the model's words goes the way it goes for real.

## Commands

```bash
tools/lab.sh up --home /tmp/lab-ana --port 9300 --scenario bridge/tests/scenarios/weekday.json
```

```bash
tools/lab.sh play --home /tmp/lab-ana
```

```bash
tools/lab.sh down --home /tmp/lab-ana
```

```bash
tools/simbuild.sh
```

`up` returns when the lab is ready, about 45 seconds the first time in a new folder. It prints the address, the sign-in (always `tester` / `lab-pass-1`), a token for calling the gateway directly, and the exact line that launches the app in a simulator already signed in. The lab keeps running until `down`.

With `--hold`, `up` sets the scene (jobs, boards, history) and then waits. `play` begins the day. Use it: the app shows whatever happened before it first signed in as already seen, so a day that starts before the app is open arrives with nothing marked new.

`down` stops the lab, ends anything it left running, and deletes the folder. `--keep` stops it and leaves the folder for a look.

`simbuild.sh` builds the current app for the simulator and prints the path of the `.app`. It has its own build folder, so it does not disturb `tools/build.sh` or a test run. Two callers at once take turns and get the same app.

Several labs can run side by side. Give each its own folder and its own port. A lab uses its port and the two after it, so space them by three or more.

### A tester's whole loop

1. `tools/simbuild.sh` once, and note the path it prints.
2. `tools/lab.sh up --home <folder> --port <n> --scenario <file> --hold`.
3. Install the app on your own simulator, then run the `launch` line that `up` printed with your device in place of `<device>`. Get past the first-run screens.
4. `tools/lab.sh play --home <folder>`.
5. Use the app. The scenario's events arrive on their own; anything you type is answered by the scenario's `replies` and `otherwise`.
6. `tools/lab.sh down --home <folder>`.

While it runs, `<folder>/lab.log` says what has been played, and `<folder>/tools.json` holds the exact definition of every tool Hermes handed the stand-in model.

## What keeps it away from a real Hermes

- `up` refuses a folder that is a real Hermes folder, is inside one, or holds one. That covers `~/.hermes`, the home folder and everything above it, and whatever `HERMES_HOME` points at. It also refuses a folder that has things in it and was not made by a lab.
- `down` deletes only a folder a lab made. It looks for the mark the lab left there.
- On a Mac the gateway, and every command it runs, is confined by the system to the lab's folder. It cannot change a file anywhere else, cannot read anything in the home folder except the Hermes program itself, and cannot connect to anything beyond this computer. The lab's `~` is its own folder, so a scenario's `rm -rf ~/Downloads/old` removes a folder inside the lab and nothing else.
- The model is a stand-in that runs inside the lab. No real model, local or hosted, is ever asked anything.
- A day that uses Hermes's browser gets one more thing: Chrome's own lock folder in the Mac's per-user temporary folder, which Chrome insists on. Nothing beside it. The browser is the one Hermes already fetched for this computer, run with the lab's own profile and kept away from the keychain. It can open pages the lab serves and nothing else, since a lab reaches nothing beyond this computer.
- One step is not confined. Hermes fetches its Python libraries from the internet the first time it works in a new folder, a few hundred megabytes. The lab's first Hermes command does that before the gateway starts. It runs with the lab's folder as its home, and what it fetches lands in the lab's folder.

On a computer without `sandbox-exec` the lab still runs, says plainly that it is not confined, and should only be given scenarios you wrote yourself.

## The scenario file

Two examples come with the lab, in `bridge/tests/scenarios`. `weekday.json` is an ordinary busy day: a code asked for in the night, a morning brief, five questions at once, helpers at work, an approval, a long chat. `rough-day.json` is the day things go wrong: the computer asleep, Hermes closed while a job was due, a paused job, a job that says "Done" after its one step failed, and a run going round in circles.

One JSON object. Every key is optional.

| Key | What it holds |
| --- | --- |
| `name` | A line for the log. |
| `speed` | How fast the timeline runs. `2` plays a ten-minute day in five. Waits inside a chat are not sped up. |
| `context` | The stand-in model's context size, 64000 or more. Hermes refuses a smaller one, so leave this out unless you need a larger one. |
| `jobs` | Scheduled jobs, made when the lab starts. |
| `seed` | What is already there when the app is first opened. |
| `events` | The timeline: jobs that run, chats that start, and the computer dropping out. |
| `boards` | How long a board takes to build when the app asks for one, and which ones fail. |
| `replies` | What the stand-in does about things a tester types. |
| `otherwise` | What it does about anything nothing else covers. |

Times are seconds, or text such as `"45s"`, `"2m"` or `"1m30s"`.

### Jobs

```json
{"name": "proactive-brief", "schedule": "0 7 * * *",
 "prompt": "Write my morning brief: what changed overnight and what needs me.",
 "says": "Two things need you today.\n\n## Needs you\n- Reply with the code"}
```

A job with a `prompt` is run by the model, and `says` is its report. A job with `"script": true` and no prompt is only a script, as many real ones are. The lab writes the script. When such a job fails, the traceback is a real one.

Two more keys shape what the app has to explain. `"catch_up": "off"` makes Hermes skip a run it missed while it was not running, and book it as missed. `"paused": "Paused until the shop's site is back"` creates the job paused, with that reason.

Name jobs the way real ones are named (`manager-status-relay`, `ats-recovery`), so the app's own naming is what gets tested.

### Events

```json
{"at": 20, "run": "proactive-brief"}
{"at": 75, "run": "manager-job-report", "fails": "AttributeError: 'list' object has no attribute 'get'"}
{"at": "2m", "run": "proactive-brief", "says": "A different report for this run."}
{"at": 100, "chat": "Apply to the three roles you prepared", "title": "Apply to three roles", "steps": [ ... ]}
{"at": 240, "chat": "Walk me through the whole plan", "turns": 8, "steps": [{"long": 60}]}
```

```json
{"at": 15, "run": "weekly-backup-check", "steps": [{"run": "cp ~/Backups/latest/report.pdf ~/Documents/"}, {"say": "Done. The report is filed."}]}
{"at": 40, "offline": 45}
{"at": 200, "offline": "3m", "how": "closed"}
{"at": 110, "chat": "Find the cheapest flight to Lisbon", "tokens": 58000, "steps": [{"loop": {"run": "curl -s https://fares.example.com", "times": 12, "every": 4}}, {"say": "Still looking."}]}
```

`run` asks Hermes's own scheduler to run the job now. The result or the failure reaches the app the way a real one does, usually within a minute. For a job run by the model, `fails` makes the model's server answer with an error, which is how a provider outage looks. For a script job it is the error the script dies with, written as `Kind: message`.

A run can have `steps` in place of `says`, for a job that does things before it reports. That is how to make one that says "Done" after a step failed: give it a command that fails, then the cheerful sentence.

`offline` makes the computer unreachable for that long. By default it is `asleep`: the gateway is frozen and nothing answers, as with a closed lid. With `"how": "closed"` Hermes is stopped and started again afterwards. A job due meanwhile is missed, and with `catch_up` off it stays missed.

`tokens`, on a chat or a run, is how many tokens the model reports reading on every turn of it. A big number on a chat that loops is an expensive run.

`chat` starts a conversation, as if the person had typed that line on another device. `title` is the name Hermes gives the chat. `turns` adds that many more exchanges after the first, each with a long answer, to make a long chat. With `{"long": 60}` as the step, a handful of turns fills the model's window and Hermes summarizes what came before, as it does on a long real chat.

### Steps

What the stand-in does in a chat, one step for each turn of Hermes's tool loop.

| Step | What happens |
| --- | --- |
| `{"say": "…"}` | It answers, and the turn ends. |
| `{"wait": 45}` | It works for that long. Shown in the app as small steps of up to 20 seconds each. |
| `{"run": "rm -rf ~/Downloads/old"}` | It runs a command. A risky one waits for approval. Once approved it really runs, inside the lab. |
| `{"loop": {"run": "curl …", "times": 12, "every": 4}}` | The same command again and again, that many times, with that many seconds between. Hermes notices and warns the model, as it does for real. |
| `{"ask": "many"}` | Five questions at once. `"one"` asks one. A list of `{"question": "…", "choices": ["…"]}` asks your own, five at most. |
| `{"helpers": [{"goal": "…", "seconds": 90, "says": "…"}]}` | Helpers that work in the background. A helper can have `steps` of its own in place of `seconds` and `says`. |
| `{"code": "Northwind Careers"}` | A note to the phone asking for the 6-digit code that service just sent. |
| `{"note": {"title": "…", "body": "…", "needs_reply": true}}` | Any other note to the phone. |
| `{"board": "job-search"}` | Saves a small board under that id. |
| `{"long": true}` | A long answer in twelve parts. `{"long": 60}` is one in sixty. |
| `{"preview": true}` | An answer with a page to look at. |
| `{"make": "page"}` | Writes one part of a small game with Hermes's own file tool: `page`, `script` or `level`. `{"make": "show"}` hands it over. The game also tries to load things from outside its folder; if it ever does, `steps.log` says `LEAK`. |
| `{"browse": "sign-in"}` | Hermes's own browser opens one of the lab's pages: `sign-in` (a code to enter and a Continue button) or `fares`. `{"browse": "."}` looks at the page as it is now. |
| `{"tool": {"name": "…", "arguments": {…}}}` | Any other tool Hermes has, by name. |

A step can also be written as a word, which is handy when typing to the lab by hand: `"ASKMANY"`, `"WAIT 20"`, `"RUN ls"`, `"HELP 60"`, `"CODE Northwind"`, `"SAY done"`. A message that contains `DO` followed by words separated by `;;` is played as steps, whatever the scenario says:

```text
DO ASKMANY ;; RUN rm -rf nothing ;; HELP 20 ;; SAY finished
```

### Boards

```json
"boards": {"seconds": 45, "each": [
  {"match": "price|deal", "outcome": "fail", "says": "The shop's site asked me to sign in, so I did not save a board."},
  {"match": "habit", "outcome": "stall"},
  {"match": "research", "seconds": 150},
  {"match": "budget", "outcome": "ask"},
  {"match": "trip", "board": {"title": "Trip", "summary": "…", "widgets": [ ... ]}}
]}
```

When the app asks Hermes for a board, the stand-in works for `seconds` and then saves one. `each` changes that for boards whose title or id matches. `fail` ends with words and no board. `stall` never finishes. `ask` stops to ask a question first. `board` is the board to save, in the format the app's own request describes.

### Seed

```json
"seed": {
  "boards": {"job-search": {"title": "Job search", "summary": "…", "widgets": [ ... ]}},
  "inbox": [
    {"ago": 640, "kind": "note", "ask": true, "title": "Northwind Careers sent you a code", "body": "Reply with it and I can finish."},
    {"ago": 600, "kind": "cron", "job": "proactive-brief", "title": "proactive-brief", "whole": "📋 The full report…"},
    {"ago": 420, "kind": "failed", "job": "manager-job-report", "title": "manager-job-report failed", "whole": "Traceback…"},
    {"ago": 200, "kind": "done", "title": "Tidy up the Downloads folder", "body": "Moved 214 files."}
  ]
}
```

These are in place before the app is opened: the state of someone who has used Hermes for a while. `ago` is how long ago it happened. A bare number is minutes, so `640` is ten hours and forty minutes back. `kind` is `cron` (a scheduled result), `failed`, `note` or `done` (a chat that finished). `whole` is the full text behind an alert, and `body` is the short line. `job` ties it to a job by name. `ask: true` marks a note that wants an answer.

Seeded items are written straight into the files the plugin keeps, in its own shapes, because there is no way to make something happen in the past. Everything in `events` goes through Hermes itself.

### Replies and otherwise

```json
"replies": [{"match": "^\\s*\\d{6}\\s*$", "steps": [{"wait": 5}, {"say": "Thanks, the code worked."}]}],
"otherwise": [{"wait": 4}, {"say": "Done. Anything else?"}]
```

`replies` are tried in order against what was said, ignoring case. `otherwise` covers the rest. With neither, the stand-in says back what it heard.

### The browser

```json
"browser": {"headed": true}
```

With `"headed": true` Hermes's browser runs in a window, as it does on a desk. Leave the key out and it runs without one. `bridge/tests/scenarios/browser.json` is a whole day for the app's browser view: Hermes opens a sign-in page it cannot finish alone and keeps looking at it for three minutes. Open the view from the app's Today screen, take control, enter any code, hand it back, and Hermes carries on from the page you left. A loop can repeat a look at the page: `{"loop": {"browse": ".", "times": 20, "every": 9}}`.

Hermes closes a browser it has not used for two minutes. While you have control it stays open. Type `open it again` to the chat to have it opened afresh.

## Limits worth knowing

- Times of day cannot be chosen. A seeded item can be placed any number of minutes back; a live event happens when it happens.
- A job asked to run starts within about a minute, when Hermes's scheduler next looks.
- A scenario that names a step the chat was not given a tool for gets a plain line saying so in the chat, so it is easy to put right.
- Since the Hermes update of 2026-12-19, a plugin's tools are not handed to the model outright. The stand-in reaches the phone tools through `tool_call`, as a real model now does. The app is still told the step by its own name.
- A question nobody answers is given up on by Hermes after a couple of minutes, and the chat goes on without it.
- A lab that uses the browser needs a folder whose path is under 68 characters. Hermes's browser helper keeps a socket inside the lab, and the whole path of a socket has to fit in about a hundred characters. `up` says so before starting anything.
- Alerts go to a stand-in for Apple's service inside the lab. Nothing is pushed to a real phone.
