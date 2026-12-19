# The bar every screen has to clear

Hermsight shows what a computer did to someone who was not watching. Most of what arrives was written by programs for programs: job names like `manager-status-relay`, reports laid out for a chat app, errors that are tracebacks. Shown as it comes, the app is accurate and unreadable.

These rules apply to every screen, alert and widget, old or new. The tests listed at the end fail when one is broken.

## What a person sees first

1. A name is one a person would write. The name the person chose comes first, whether they typed it with touch and hold or had Hermes choose it. Without one, the name on the computer is tidied up ("Manager status relay"). The name on the computer itself is kept one tap away, on the job's page.
2. A row is led by what the thing says about itself. A report's own first heading or first sentence is its title, with the job's name small beneath it.
3. A preview says what is in the thing. Sections with their counts, or the first full sentence. Never the first stretch of whatever came, and never cut inside a word.
4. A result keeps its structure. Headings, lists and labelled lines are drawn as headings, lists and labels, whether the job wrote markdown or laid it out with symbols and bullets.
5. A failure is explained. What happened, the likely reason in plain words, what it means for the next run, and one main action. The computer's own words sit behind "Show details".
6. Every row goes somewhere. If it can be read it can be tapped, and what opens is finished: a title, the content, and what to do next.
7. A request looks like a request. Anything Hermes is waiting on is under "Needs you", with a place to answer, and the answer goes to a chat that can still act on it.
8. A suggestion earns its place. It says what it is, why now, and does it in one tap. Turned down, it stays turned down.

## What a person can do from where they are

Reading is half of it. Each thing on screen also has to offer the obvious next steps, there, without a trip to another tab.

1. Everything that can be seen opens. A row opens a finished view of that thing, never a bare choice of Done or Later.
2. A detail view says what the thing is, why it is there, since when, and what it came from.
3. A detail view offers more than one action that settles it, as buttons in view. The one most worth doing is filled; the rest sit beside it. Nothing a person is likely to want is hidden in a menu.
4. A row offers the same actions on touch and hold, and the commonest on a swipe.
5. Going elsewhere is one choice among them. "Open the automation" sits next to "Ask Hermes about this" and "Run again"; it is not the only way out.

## What never appears as a main line

- A program's name for something: `manager-status-relay`, `job_search_daily`.
- "Traceback", "stderr", "stdout", an exit code, or the name of a program error such as `AttributeError`.
- A file path, a raw id, or raw JSON.
- Text cut off in the middle of a word.

These can appear where a person asked for them: behind "Show details", in a code block of a chat, or in the one line that states a job's name on the computer.

## How it is done

One place decides the words, and every screen uses it. All of it is in HermsightKit.

| For | Use |
|---|---|
| A job's or file's name | `PlainName.title`, `CronJob.displayName`; the person's own names through `ProModel.rename` |
| A result's title and preview | `InboxEvent.headline`, `displayTitle`, `displaySummary`, `alertBody` |
| A report's layout | `ResultText(raw).markdown`, then the usual markdown view |
| An error | `Failure(raw)`: `what`, `why`, `place`, and `raw` for the details |
| A command | `CommandExplainer` |
| Cutting text to fit | `HumanText.shorten`, which stops at a word or a sentence |
| Checking a label | `HumanText.problems(in:)` |

A new screen that shows something from the computer starts from this table. If the kind of thing is new, add its reader to the kit with tests first.

## What holds the line

- `HumanTextTests` runs every reader over real-shaped input (job names, a sectioned report, a labelled report, both run together into one line, a well-written markdown report, a traceback) and passes every main line through `HumanText.problems`.
- `ReadableTests` starts the app with untidy sample data (`HERMSIGHT_DEMO_ROUGH`) and walks Today, an answer sheet, suggestions, a result, a failed run, the brief, a loose end, Automations and renaming a job. It reads every label on each screen and fails on any that breaks the list above.
- The same walk checks actions: that a result's page and a loose end's page each open, say where the thing came from, and offer at least three named actions that settle it, and that a result's row offers them on touch and hold.
- When a new screen is added, add it to that walk. When a new kind of raw text turns up in real use, add its shape to the sample data and to `HumanTextTests` before fixing how it is shown.
