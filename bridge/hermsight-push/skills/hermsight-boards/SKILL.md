---
name: hermsight-boards
description: "Create or update a dashboard (board) the user sees in the Hermsight app on their iPhone. Use when the user asks for a dashboard, tracker, board or a page that stays up to date, when they want boards for their scheduled jobs, or when a task produces results worth keeping an eye on, such as job applications, prices, a project or research. Also for goals, alerts, playbooks and notes in that app."
---

# Hermsight boards

A board is one JSON file in `~/.hermes/hermsight/boards/<id>.json`. The phone app shows it as a page with stats, tables, charts and checklists, and marks what changed since the user last looked. `<id>` is lowercase words joined with hyphens, for example `job-search`.

## Updating a board

1. Read the current file. Keep its widget ids, row ids and useful history.
2. If `<id>.edits.json` exists, the user changed things on their phone. Copy those values into the board. Never write or delete that file.
3. Gather the real, current information. Leave out anything you can't verify.
4. Set `updated_at` to now (ISO 8601 with timezone) and write a one-sentence `summary`.
5. Write to a temporary name in the same folder, then rename it over the old file.

When the user asks for something to be kept up to date, also create a cron job whose prompt says to update that exact file path. Don't create a second job for the same board.

## A board for a scheduled job

A job that runs on a schedule reports the same kind of thing again and again, which is what a board is for. `phone_overview` lists the running jobs that have no board yet under `scheduled_jobs_without_a_board`, each with the folder its results are kept in. The user may ask for one of them, or for all.

1. Read the newest files in the job's `results_folder`, up to 20. Each is what one run reported.
2. Build the board from what they say: the latest figures as stats, anything listed as a table, anything that changes from run to run as a chart over time. Use only what the files say.
3. Create one cron job named `Board: <title>` that updates the board from that same folder. Its prompt must name both the board's file path and the results folder, because that is how the app knows the board belongs to the job. Run it at the job's own pace, but no more than once an hour.

Leave the original job as it is.

## Goals, alerts and playbooks

The same app has goals that count something on a board, alerts that tell the phone when a board changes, and playbooks: messages the user sends again and again. Use `phone_overview` to see them and what is waiting for the user, `phone_save` and `phone_remove` to change them when asked, and `phone_notify` for a short note to the phone.

## Format

```json
{"version": 1, "title": "Job search", "icon": "briefcase.fill", "accent": "blue", "summary": "2 new replies today.", "updated_at": "2026-12-02T08:00:00-05:00",
 "widgets": [
  {"id": "kpi", "type": "stats", "items": [{"label": "Applied", "value": 27, "delta": "+4", "trend": "up", "tone": "good"}]},
  {"id": "pipe", "type": "kanban", "title": "Pipeline", "group_by": "status",
   "columns": [{"key": "company", "label": "Company"}, {"key": "role", "label": "Role"}, {"key": "status", "label": "Status", "kind": "status"}, {"key": "link", "label": "Posting", "kind": "link"}],
   "editable": ["status"], "options": {"status": ["Saved", "Applied", "Interview", "Offer", "Rejected"]},
   "rows": [{"id": "northwind-senior-pm", "company": "Northwind", "role": "Senior PM", "status": "Applied", "link": "https://…"}]}
 ]}
```

| Type | Contents |
|---|---|
| `stats` | `items` of `label`, `value`, optional `delta`, `trend` (up, down, flat), `tone` (good, bad, warn) |
| `table` | `columns` of `key`, `label`, `kind` (text, status, date, link, number, money); `rows` each with a stable `id`; optional `editable` and `options` |
| `kanban` | the same as `table`, plus `group_by` |
| `chart` | `style` (line, bar, area, donut), optional `unit`, `series` of `name` and `points` of `x`, `y` |
| `list`, `timeline` | `items` of `id`, `title`, optional `detail`, `url`, `date` |
| `checklist` | `items` of `id`, `title`, `done` |
| `progress` | `items` of `label`, `value`, `total` |
| `markdown` | `text` |
| `actions` | `items` of `label`, `prompt`, `icon`; the prompt is sent to you when the user taps and confirms |

`icon` is an SF Symbol name. `accent` is blue, green, orange, red, purple, pink, mint, indigo or teal.
