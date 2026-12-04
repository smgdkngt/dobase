# Assigned & due (My work)

## List assigned and due work

`GET /assigned` returns open cards and todos across every tool you share that
are assigned to you or have a due date, grouped into `overdue` (before today),
`today` (due today), `next_7_days` (tomorrow through 7 days from today:
`today+1..today+7`), and `later` (beyond 7 days, plus items assigned to you
with no due date).

`today` follows the signed-in user's profile time zone (defaulting to UTC when
unset) — including for personal access token, OAuth token, and MCP requests.

Each group returns at most 100 entries. `counts` always holds the full
per-group totals (and overall `total`) before capping, so clients can tell when
a group has more items than were returned.

```json
{
  "today": "2026-12-04",
  "due": null,
  "kind": null,
  "mine": false,
  "counts": { "overdue": 1, "today": 1, "next_7_days": 1, "later": 1, "total": 4 },
  "groups": {
    "overdue": [
      {
        "kind": "card",
        "id": 4,
        "ref": "1/4",
        "title": "Design landing page",
        "due_date": "2026-12-02",
        "group": "overdue",
        "tool_id": 1,
        "tool_name": "Product Launch",
        "container": "In Progress",
        "color": "green",
        "recurrence_rule": null,
        "assignee": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@example.com" },
        "url": "https://dobase.example.com/tools/1/board?card=4"
      }
    ],
    "today": [
      {
        "kind": "card",
        "id": 5,
        "ref": "1/5",
        "title": "Review launch checklist",
        "due_date": "2026-12-04",
        "group": "today",
        "tool_id": 1,
        "tool_name": "Product Launch",
        "container": "In Progress",
        "color": null,
        "recurrence_rule": null,
        "assignee": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@example.com" },
        "url": "https://dobase.example.com/tools/1/board?card=5"
      }
    ],
    "next_7_days": [
      {
        "kind": "todo",
        "id": 9,
        "ref": "3/9",
        "title": "Write launch email newsletter",
        "due_date": "2026-12-07",
        "group": "next_7_days",
        "tool_id": 3,
        "tool_name": "Launch Tasks",
        "container": "Pre-Launch Checklist",
        "color": null,
        "recurrence_rule": null,
        "assignee": { "id": 2, "name": "Marcus Rivera", "email_address": "marcus@example.com" },
        "url": "https://dobase.example.com/tools/3/todo?item=9"
      }
    ],
    "later": []
  }
}
```

Query parameters:

- `due`:
  - `overdue`: items due before today (`due_date < today`).
  - `today`: overdue items and items due today (`due_date <= today`).
  - `week`: overdue items, items due today, and items due in the next 7 days (`due_date <= today + 7`).
  - `later`: items due more than 7 days from today, plus undated items assigned to you.
- `kind`: `card` or `todo`.
- `mine=true`: only items assigned to you (leaves out unassigned items and
  deadlines assigned to teammates).

Archived cards, cards in a multi-column board's last column (such as the
default Done column), completed todos, and deleted tools are left out of both
`groups` and `counts`. `ref` is the `TOOL/ID` reference to pass on to `card` or
`todo` commands; `container` is the column name for a card or the list title
for a todo.

A read token is enough. The MCP tool `assigned_list` takes `due`, `kind` and
`mine`; the CLI is `dobase assigned [--due overdue|today|week|later] [--kind card|todo] [--mine]`.
