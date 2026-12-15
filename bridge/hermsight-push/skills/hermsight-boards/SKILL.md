---
name: hermsight-boards
description: "Create or update a dashboard (board) the user sees in the Hermsight app on their iPhone. Use when the user asks for a dashboard, tracker, board or a page that stays up to date, or when a task produces results worth keeping an eye on, such as job applications, prices, a project or research. Also for goals, alerts, playbooks and notes in that app."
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
