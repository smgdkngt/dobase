# Dobase API

Dobase has a JSON API for scripts, integrations and AI assistants. It is the
same app you use in the browser: the same URLs, controllers and permissions,
answering in JSON. The [`dobase` command-line tool](../../cli/README.md) is
built on it, and Dobase is an [MCP server](mcp.md) for Claude and other MCP clients.

- [MCP](mcp.md): the same, as tools for Claude, with OAuth to connect
- [Tools](tools.md): list, show, create and rename tools; who you are
- [Assigned & due](assigned.md): open cards and todos assigned to you or with a due date
- [Search](search.md): everything you share, searched at once
- [Events](events.md): what happens in your tools as it happens, for a program that listens
- [Boards](boards.md): columns, cards, comments and attachments
- [Todos](todos.md): lists, items, completions and comments
- [Docs](docs.md): documents
- [Chat](chat.md): messages
- [Notifications](notifications.md)
- [Mail](mail.md): conversations, flags, drafts and sending
- [Calendar](calendar.md): events
- [Files](files.md): folders, files, uploads and downloads
- [Appearance](appearance.md): the theme you see the app in, and how dates and times are written

## Authentication

Create a personal access token under **Profile → API** in the browser. Give it a
name and pick a permission:

- **Read only**: `GET` and `HEAD` requests only.
- **Read and write**: everything the API offers.

The token is shown once. Dobase stores only a digest of it.

A token also says who its chat messages and comments come from:

- **You** (the default): they show under your name, marked "via" and the
  token's name.
- **Itself, for you**: they show under the token's name with an agent avatar,
  as "Claude for Sophie". You get notified of them and see them as unread,
  since you didn't write them yourself.

Either way you stay the author (`user`), so you can edit and delete them. Each
message and comment carries `via` (the name of the token that posted it, or
`null`) and `agent`. Switch a token under **Profile → API**. `GET /profile`
shows the current token's `agent`.

Send it as a bearer token and ask for JSON:

```bash
curl -H "Authorization: Bearer $DOBASE_TOKEN" -H "Accept: application/json" https://dobase.example.com/profile
```

A token acts as you inside your tools, with some limits. It cannot:

- change your account (profile, password, two-factor, sessions or other tokens)
- manage installation people, invitations or registration settings
- connect or change mail and calendar accounts
- invite or remove collaborators
- create or remove public share links
- permanently delete mail, or trash it on a mail server that has no trash folder
- delete whole tools

These actions answer `403` to token requests (trashing without a trash folder `422`), so a leaked token can't lock you
out or leave anything behind that outlives revoking it.

A request that carries a token ignores any session cookie and doesn't need a
CSRF token. Reading a tool through the API doesn't mark anything as read and
doesn't clear your unread dots. Chat and mail have their own endpoints to mark
things read.

What you change through the API shows on the pages people have open, without
their loading them again: a chat, a board, a todo list, a files tool, the list
of documents, an open document, the calendar and a mailbox.

## Requests

- Send `Accept: application/json` on every request, file downloads included.
- Send bodies as JSON with `Content-Type: application/json`. File uploads use
  `multipart/form-data` instead.
- IDs are integers. Everything inside a tool lives under `/tools/:tool_id/...`.
- Dates are `YYYY-MM-DD`. Times are ISO 8601, in your profile's time zone.
- **Rich text** (card and todo descriptions, comments, chat messages, document
  content) is HTML by default, or Markdown when its `*_format` parameter
  (`content_format`, `description_format`, `body_format`) is `"markdown"`.
  Tables in Markdown become tables in documents and in mail; task lists only in
  documents.
  Responses carry each such field twice: plain text (`description`) and
  sanitized HTML (`description_html`), with documents' `show` also including
  Markdown (`content_markdown`). Send Markdown or HTML back when you edit, so
  the formatting survives.
- Most objects have a `url` pointing at the page in the browser.

## Responses

| Status | Meaning |
|--------|---------|
| `200 OK` | The resource, after any change |
| `201 Created` | The new resource |
| `204 No Content` | Deleted |
| `401 Unauthorized` | Missing or invalid token: `{"error": "Invalid access token"}` |
| `403 Forbidden` | Read-only token, no access to the tool, or not allowed for tokens: `{"error": "..."}` |
| `404 Not Found` | No such record in this tool: `{"error": "Not found"}` |
| `409 Conflict` | Someone else is editing (documents): `{"error": "..."}` |
| `422 Unprocessable Content` | Validation failed: `{"errors": ["Title can't be blank"]}` |

When someone deletes their account, what they wrote stays. Its author (`user`,
`created_by`, `updated_by`, an assignee) is then `null`, and a reply quote shows
`"user_name": "Former member"`.
