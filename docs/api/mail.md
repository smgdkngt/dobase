# Mail

A mail tool is connected to a real mailbox over IMAP and SMTP. Dobase keeps a
copy of the mail and syncs it with the mail server: flags, archiving and moves
are copied to the server in the background, and sending sends real email.

If the tool's mail account isn't connected yet, mail endpoints answer `404`
with `{"error": "Mail account not configured"}`. Connect it in the browser.

Tokens can't permanently delete mail, empty the trash, rename or delete folders,
or connect or change the mail account. Those actions answer `403`. Tokens can
move mail to the trash when the mail server has a trash folder, see [Trash](#trash).

## Conversations

### List

`GET /tools/:tool_id/mails` returns the conversations in a folder, newest first,
30 per page. Optional parameters:

- `folder`: `inbox` (default), `drafts`, `starred`, `sent`, `archive`, `junk`,
  `trash`, or one of the `custom_folders`
- `q`: search instead of listing a folder (see [Search](#search))
- `page`: page number, from 1

```json
{
  "tool": { "id": 8, "name": "Mail", "type": "mail", "url": "...", "created_at": "...", "updated_at": "..." },
  "account": { "email_address": "sophie@moonshot-snacks.com", "display_name": null },
  "url": "https://dobase.example.com/tools/8/mails?folder=inbox",
  "folder": "inbox",
  "page": 1,
  "total_pages": 1,
  "total_count": 5,
  "counts": { "inbox_unread": 3, "drafts": 0, "trash": 0, "junk_unread": 1, "folders": { "Receipts": 2 } },
  "folders": ["inbox", "drafts", "starred", "sent", "archive", "junk", "trash"],
  "custom_folders": ["Receipts"],
  "labels": ["Urgent", "VIP"],
  "conversations": [
    {
      "id": 4,
      "thread_id": "<004@moonshot-snacks.com>",
      "subject": "Seed Round Follow-up",
      "from": "Rachel Kim",
      "from_address": "rachel@northstarvc.com",
      "preview": "Sophie, Thanks for the pitch yesterday. The team loved the product samples (the Nebula Bites were gone in 5 minutes)....",
      "sent_at": "2026-09-14T10:53:12.439Z",
      "read": false,
      "starred": true,
      "draft": false,
      "has_attachments": false,
      "unread_count": 1,
      "participants": ["Rachel Kim"],
      "folder": "inbox",
      "status": "picked_up",
      "status_stale": false,
      "labels": ["Urgent"],
      "messages_count": 1,
      "latest_note": {
        "id": 9,
        "text": "Picked up by support · reply drafted",
        "status": "picked_up",
        "by": "Claude for Sophie",
        "via": "Claude",
        "agent": true,
        "created_at": "2026-09-14T11:10:00.000Z"
      },
      "url": "https://dobase.example.com/tools/8/mails/4?folder=inbox"
    }
  ]
}
```

A conversation's `id` is its newest message in this folder, and its counts only
include messages in this folder. Use the `id` to show the conversation. Its
`folder` is where that message is listed: one of `folders` or `custom_folders`.
`counts.folders` lists unread counts per custom folder when any custom folder
has unread mail. `latest_note` is the conversation's newest note with text
(status-only notes with an empty `body` are skipped), or `null`.

### Search

`GET /tools/:tool_id/mails?q=harbour fees` looks through every folder at once
(the inbox, sent mail, the archive, drafts aside, and the account's own folders
and their subfolders; not the trash or junk), in each message's subject, its
sender and recipients (names and addresses), its text and the names of its
files. Every word must be there, as a word or the start of one ("harb" finds
"harbour"); words in double quotes are looked for as they stand, one after the
other. Accents don't matter.

Operators can be written in `q` (before or alongside words, or on their own) or
passed as separate query parameters:

- `from:stripe` / `from:"Ann Lee"` (param `from`): match sender name or address
- `to:bob@example.com` (param `to`): match To, Cc, Bcc, or recipient names
- `label:Urgent` / `label:"Needs review"` (param `label`): match conversations with that label
- `has:attachment` (param `has_attachment=true`): only messages with attachments
- `is:unread` (param `unread=true`) / `is:read` (param `read=true`): filter by read state
- `is:starred` (param `starred=true`): only starred messages
- `before:2026-04-01` (param `before`): sent before that date (`YYYY-MM-DD`, `YYYY-MM`, or `YYYY`)
- `after:2026-03-01` (param `after`): sent on or after that date (`YYYY-MM-DD`, `YYYY-MM`, or `YYYY`)

Optional parameters besides `q`, filters and `page`:

- `in`: look in one folder only (a `folder` value, `trash` and `junk` too)
- `sort`: `relevance` (default when words are given: a match in the subject or
  the people counts most, then the files, then the text) or `date` (newest
  first, default when only operators/filters are given)

The answer is the list's, with each conversation's `folder` saying where it
is, its counts only of the messages that matched, and what was searched:

```json
"search": { "query": "harbour fees", "in": "all", "sort": "relevance" }
```

### Show

`GET /tools/:tool_id/mails/:id` returns the whole conversation the message
belongs to, oldest message first, whatever folder each message is in. Reading
a conversation this way doesn't mark it read.

```json
{
  "id": 4,
  "thread_id": "<004@moonshot-snacks.com>",
  "subject": "Seed Round Follow-up",
  "status": "picked_up",
  "status_stale": false,
  "labels": ["Urgent"],
  "account": { "email_address": "sophie@moonshot-snacks.com", "display_name": null },
  "messages": [
    {
      "id": 4,
      "subject": "Seed Round Follow-up",
      "from_name": "Rachel Kim",
      "from_address": "rachel@northstarvc.com",
      "to": ["sophie@moonshot-snacks.com"],
      "cc": [],
      "sent_at": "2026-09-14T10:53:12.439Z",
      "read": false,
      "starred": true,
      "archived": false,
      "trashed": false,
      "draft": false,
      "sending": false,
      "folder": "INBOX",
      "message_id": "<004@moonshot-snacks.com>",
      "in_reply_to": null,
      "list_unsubscribe": null,
      "body": "Sophie, Thanks for the pitch yesterday. ...",
      "body_html": "<p>Sophie,</p><p>Thanks for the pitch yesterday. ...</p>",
      "attachments": [],
      "calendar_invites": [],
      "url": "https://dobase.example.com/tools/8/mails/4"
    },
    {
      "id": 7,
      "subject": "Re: Seed Round Follow-up",
      "from_name": "Sophie Chen",
      "from_address": "sophie@moonshot-snacks.com",
      "to": ["rachel@northstarvc.com"],
      "cc": [],
      "sent_at": "2026-09-14T11:53:12.459Z",
      "read": true,
      "starred": false,
      "archived": false,
      "trashed": false,
      "draft": false,
      "sending": false,
      "folder": "Sent",
      "message_id": "<007@moonshot-snacks.com>",
      "in_reply_to": "<004@moonshot-snacks.com>",
      "list_unsubscribe": null,
      "body": "Hi Rachel, So glad the team enjoyed the samples! ...",
      "body_html": "<p>Hi Rachel,</p><p>So glad the team enjoyed the samples! ...</p>",
      "attachments": [],
      "calendar_invites": [],
      "url": "https://dobase.example.com/tools/8/mails/7"
    }
  ],
  "notes": [
    {
      "id": 9,
      "body": "Picked up by support · reply drafted",
      "status": "picked_up",
      "via": "Claude",
      "agent": true,
      "created_at": "2026-09-14T11:10:00.000Z",
      "by": "Claude for Sophie",
      "user": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" }
    }
  ]
}
```

- `body` is the plain-text part, or the text of the HTML for HTML-only mail.
  `body_html` is the HTML part as it arrived, or `null`. It isn't sanitized:
  sanitize it before you display it.
- `folder` is the folder on the mail server: `INBOX`, `Sent`, `Drafts` or a
  custom folder.
- Attachments look like
  `{"id": 3, "filename": "agenda.pdf", "content_type": "application/pdf", "file_size": 20480, "download_url": "..."}`.
  `download_url` downloads it with your token, for someone in the mailbox (a
  redirect to a storage link that lasts five minutes);
  `preview_url` gives what can be read out of the file (see [Files](files.md#what-is-in-a-file)).
- Calendar invitations found in a message are listed under `calendar_invites`
  as `{"id", "method", "summary", "starts_at", "ends_at", "all_day", "location", "organizer_name", "organizer_email", "status"}`.
- `list_unsubscribe` is the raw `List-Unsubscribe` header saved at sync, or `null`.
- Drafts have `"draft": true`, and their `url` opens them in the compose form.
- Mail sent from the compose page is in Sent with `"sending": true` until the
  mail server has taken it. Mail it refuses becomes a draft again.
- `status` is the conversation's current status (`picked_up`, `waiting_on_us`,
  `waiting_on_other`, `done`, or `null`), `status_stale` is `true` when the
  newest incoming message (not from the account itself, not a draft) is newer
  than the note that set `status` (always `false` for a status imported from
  IMAP keywords), `labels` lists its labels alphabetically, and `notes` lists
  its internal notes oldest first. See [Notes](#notes) and [Labels](#labels).

## Notes

Internal notes attached to a conversation (keyed by thread, so they survive
archiving, moving, replies and full resyncs). Note texts never leave Dobase:
they are never included in outgoing email and never synced to the IMAP server.
When a note sets a `status`, that status is also synced to the IMAP server as a
keyword (`$Opgepakt`, `$WachtOpOns`, `$WachtOpAnder`, `$Klaar`) on each message
of the conversation if the server supports custom keywords (`PERMANENTFLAGS \*`),
replacing any previous status keyword without touching `\Flagged` (`status: "none"`
removes all four status keywords without adding a new one). Messages that arrive
later in the conversation inherit the status in Dobase without getting the keyword
written onto them on the server. Creating a note emits a `mail.noted` event
(including any status change). Notes remain stored and available through the
API even when the account's `notes_panel` setting is switched off.

`GET /tools/:tool_id/mails/:id/notes` lists the conversation's notes, oldest
first, along with its derived `status` (the status of the newest note that set
one, `null` if cleared with `none`, or the synced IMAP status keyword when no
note sets a status) and `status_stale` (`true` when the newest incoming message
— not from the account itself, not a draft — arrived after the note that set
`status`; `false` for an IMAP-synced status). Allowed with a read-only token:

```json
{
  "mail_id": 4,
  "thread_key": "<004@moonshot-snacks.com>",
  "status": "picked_up",
  "status_stale": false,
  "notes": [
    {
      "id": 9,
      "body": "Picked up by support · reply drafted",
      "status": "picked_up",
      "via": "Claude",
      "agent": true,
      "created_at": "2026-09-14T11:10:00.000Z",
      "by": "Claude for Sophie",
      "user": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" }
    }
  ]
}
```

`POST /tools/:tool_id/mails/:id/notes` adds a note and returns `201` with the
created note:

```json
{ "body": "Picked up · fix in review", "status": "picked_up" }
```

- `body` is plain text or short Markdown, up to 2000 characters. It is required
  unless `status` is given; omitting `body` (or leaving it blank) with a
  `status` creates a status-only note (`"body": ""`), which `latest_note` on
  list and board responses skips.
- `status` is optional: `picked_up`, `waiting_on_us`, `waiting_on_other`,
  `done`, `none` (clears the conversation's status until a newer note sets one),
  or omitted/`null` to leave the conversation's status unchanged.
- Validation errors and attempts to add a note to a draft return `422` with
  `{"errors": [...]}`.

`DELETE /tools/:tool_id/mails/:id/notes/:note_id` deletes a note and returns
`204`. Only the note's author or a tool owner may delete it (`403` otherwise).

## Labels

Labels are arbitrary IMAP keywords attached to a conversation (keyed by thread,
so they survive archiving, moving, replies and full resyncs). Custom keywords
found on any message of a conversation during IMAP sync are imported into the
conversation's labels; system flags (`\Seen`, `\Flagged`, `\Answered`, `\Draft`,
`\Deleted`, `\Recent`), all `$`-prefixed keywords other than the four status
keywords, and known mail-client non-label keywords (`NonJunk`, `Junk`,
`NotJunk`, `Forwarded`, `MDNSent`) are ignored. Status keywords (`$Opgepakt`,
`$WachtOpOns`, `$WachtOpAnder`, `$Klaar`) set the conversation's `status` when
Dobase has no note status for it (and clear it again if the server no longer
carries a status keyword).

When the server's `PERMANENTFLAGS` on `INBOX` includes `\*`, adding or removing
a label syncs its valid IMAP atom form (spaces replaced with `_`, atom-specials
stripped) to every non-draft message of the conversation in the background. A
message that arrives later in the conversation inherits its labels in Dobase
only — the keyword is not written onto that new message on the server. When the
server does not support custom keywords, labels stay in Dobase and nothing is
written to the server (`"synced_to_server": false`). Adding or removing labels
emits no event (changing a conversation's status through a note emits
`mail.noted`).

`POST /tools/:tool_id/mails/:id/labels` adds a label to the conversation and
returns `201`:

```json
{ "name": "Needs review" }
```

```json
{
  "mail_id": 4,
  "thread_key": "<004@moonshot-snacks.com>",
  "label": "Needs review",
  "imap_keyword": "Needs_review",
  "labels": ["Needs review", "Urgent"],
  "synced_to_server": true
}
```

- Validation errors (blank name, double quotes `"`, reserved system keyword, no
  valid characters) return `422` with `{"errors": [...]}`.

`DELETE /tools/:tool_id/mails/:id/labels/:name` removes the label from the
conversation (and from the server when supported) and returns `204`. URL-encode
`:name` when it contains spaces or special characters.

## Board

The mail board groups conversations into five status columns:

- `new`: inbox conversations (not archived) with no active status, plus `done`
  conversations that received a newer unarchived inbox message (by arrival time
  in Dobase)
- `picked_up`, `waiting_on_us`, `waiting_on_other`: conversations with that
  status from any folder except Trash and Junk
- `done`: conversations whose status became `done` today (in the viewer's
  timezone), from any folder except Trash and Junk (unless a newer unarchived
  inbox message moved them back to `new`)

Within each column, conversations are ordered newest first. Each column returns
at most 50 conversations by default.

`GET /tools/:tool_id/mails/board` returns the five columns with their
conversations. Allowed with a read-only token. Optional parameters:

- `more`: column key (`new`, `picked_up`, `waiting_on_us`, `waiting_on_other`,
  `done`) to load more conversations in that column (100 by default)
- `limit`: with `more`, up to 500 conversations for that column

```json
{
  "tool": { "id": 8, "name": "Mail", "type": "mail", "url": "...", "created_at": "...", "updated_at": "..." },
  "account": { "email_address": "sophie@moonshot-snacks.com", "display_name": null, "archive_on_done": false, "notes_panel": true },
  "url": "https://dobase.example.com/tools/8/mails/board",
  "columns": [
    {
      "key": "new",
      "name": "New",
      "total_count": 1,
      "has_more": false,
      "conversations": [
        {
          "id": 3,
          "thread_id": "<003@moonshot-snacks.com>",
          "subject": "Packaging samples ready for pickup",
          "from": "PrintCo Express",
          "from_address": "orders@printco-express.com",
          "sent_at": "2026-09-14T12:00:00.000Z",
          "read": false,
          "starred": false,
          "has_attachments": false,
          "unread_count": 1,
          "folder": "inbox",
          "can_move_to_new": true,
          "status": null,
          "status_stale": false,
          "labels": [],
          "messages_count": 1,
          "latest_note": null,
          "url": "https://dobase.example.com/tools/8/mails/3?folder=inbox"
        }
      ]
    }
  ]
}
```

- `can_move_to_new` is `true` when the conversation is in the inbox or has
  archived inbox/archive-folder mail that can be unarchived back to the inbox,
  and `false` for sent-only or custom-folder conversations.
- `latest_note` is the conversation's newest note with text (status-only notes
  with an empty `body` are skipped), or `null`.

`POST /tools/:tool_id/mails/:id/board_move` moves a conversation to a column by
creating a status-only note (`"body": ""`, with `status: "none"` for `new`) and
syncing its IMAP status keyword. Moving an archived conversation to `new` also
unarchives its inbox or archive-folder messages back to the inbox. When moving
to `done` on an account with `archive_on_done` enabled, the conversation is also
archived. Returns `200`:

```json
{ "column": "picked_up" }
```

```json
{
  "mail_id": 3,
  "thread_key": "<003@moonshot-snacks.com>",
  "column": "picked_up",
  "status": "picked_up",
  "archived": false,
  "note": {
    "id": 12,
    "body": "",
    "status": "picked_up",
    "via": "Claude",
    "agent": true,
    "created_at": "2026-09-14T12:15:00.000Z",
    "by": "Claude for Sophie",
    "user": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" }
  }
}
```

- `column` must be one of `new`, `picked_up`, `waiting_on_us`,
  `waiting_on_other`, or `done` (`422` otherwise).
- Moving a conversation that is neither in the inbox nor unarchivable from the
  archive (e.g. sent-only or custom-folder mail) to `new` returns `422` with
  `{"errors": [...], "error_code": "not_in_inbox"}`.
- Drafts return `422`. Read-only tokens return `403`.

### Original

`GET /tools/:tool_id/mails/:id/original` fetches the raw RFC 5322 source of a
single message on request from the IMAP server (using `BODY.PEEK[]`, so reading
it doesn't mark the message read). Allowed with a read-only token; switched off
in demo mode (`403`). `raw` holds at most the first 512 KB of the source:
`size` is the whole message in bytes, `truncated` says whether `raw` is only its
start, and `download_url` gives the whole message as an `.eml` file.

```json
{
  "id": 4,
  "message_id": "<004@moonshot-snacks.com>",
  "subject": "Seed Round Follow-up",
  "filename": "Seed Round Follow-up.eml",
  "download_url": "https://dobase.example.com/tools/8/mails/4/original.eml",
  "size": 4182,
  "truncated": false,
  "raw": "From: Rachel Kim <rachel@northstarvc.com>\r\nTo: sophie@moonshot-snacks.com\r\n..."
}
```

`GET /tools/:tool_id/mails/:id/original.eml` downloads the exact raw bytes as
`message/rfc822` with `Content-Disposition: attachment`. Answers `404` if the
message isn't found on the mail server, and `502` if the mail server can't be
reached or turns down the login.

## Flags, archive and folders

Each of these returns `200` and the message (the fields above):

| Request | Does |
|---------|------|
| `POST /tools/:tool_id/mails/:id/read` | Mark read |
| `DELETE /tools/:tool_id/mails/:id/read` | Mark unread |
| `POST /tools/:tool_id/mails/:id/star` | Star (flag) |
| `DELETE /tools/:tool_id/mails/:id/star` | Unstar |
| `POST /tools/:tool_id/mails/:id/archive` | Archive |
| `DELETE /tools/:tool_id/mails/:id/archive` | Unarchive |
| `POST /tools/:tool_id/mails/:id/move` with `{"folder": "Receipts"}` | Move to a folder |

Read, star, archive and move changes are copied to the mail server in the
background, and tried again for a few minutes while the server can't be
reached. Archiving moves the message to the account's archive folder if it
has one, and otherwise only marks it read on the server. Unarchiving moves it
from the archive folder back to the folder it was archived from, or marks it
unread when there's no archive folder. Mail that another mail program put in
the archive folder is listed under `archive` too; archiving it changes nothing,
and unarchiving moves it to the inbox. A message archived here keeps the
`folder` it was archived from (where unarchiving returns it), while the server
has it in the archive folder; once the archive folder has synced, it is there
as a copy too, which the conversation leaves out. Reading or starring either
one does the same to the other, and to the message in the server's archive
folder. A conversation in a list is unread when one of its messages is unread
in every copy.

Archive and move act on the whole conversation in the folder you're looking
at, the way the list shows it: pass that folder as `folder` when archiving and
as `current_folder` when moving (both default to `inbox`). Read and star only
change the message itself.

The `folder` to move to is `INBOX`, `Sent` (the server's sent folder, whatever
the server calls it) or one of the `custom_folders`, by the name the list gives
it. That is the name the mail server has for the folder, which for names with
`&` or letters outside ASCII is modified UTF-7: "Büro" is `B&APw-ro`, "R & D"
is `R &- D`. A folder the account doesn't have returns `422` with
`{"errors": ["Invalid folder name"]}`.

Some mail servers keep every folder inside the inbox, so "Receipts" is
`INBOX.Receipts` there. The list gives that whole name; moving to it and
listing it (`folder`) take the short name too, `Receipts`.

`POST /tools/:tool_id/folder` with `{"folder_name": "Receipts"}` creates a new
folder on the mail server (under the account's folder prefix when it has one)
and returns `201`:

```json
{ "folder": "Receipts", "name": "Receipts" }
```

### Bulk actions

`POST /tools/:tool_id/bulk` runs one action on up to 200 messages at once:

```json
{ "message_ids": [4, 7], "action_type": "archive", "folder": "inbox" }
```

`action_type` can be `archive`, `unarchive`, `trash`, `restore`, `junk`,
`not_junk`, `mark_read`, `mark_unread`, `star`, `unstar`, or `move_to_folder`
(with `target_folder`). `folder` defaults to `inbox` (pass `all` for messages
across folders). Returns `{"action": "archive", "count": 2}` (plus `folder` for
`move_to_folder`). If any id isn't in this account, it returns `404` naming the
missing ids without changing any message. Permanent deletion (`delete`) stays
browser-only (`403` for tokens). Trashing requires a server trash folder (`422`
otherwise), and `junk` requires a junk folder.

To act on every message in a folder or matching a search query (beyond the 200
message limit), pass `"select_all": true` with `folder` and/or `q` (and optional
`in`) instead of `message_ids`:

```json
{ "select_all": true, "action_type": "archive", "folder": "Receipts" }
```

```json
{ "select_all": true, "action_type": "archive", "q": "from:stripe has:attachment", "in": "all" }
```

The work runs in the background and returns `202` with
`{"action": "archive", "count": 812, "queued": true}` (or `200` with
`"queued": false` when nothing matches). Passing `"folder": "all"` without a
search query returns `422`.

## Trash

| Request | Does |
|---------|------|
| `POST /tools/:tool_id/mails/:id/trash` | Move to the trash |
| `DELETE /tools/:tool_id/mails/:id/trash` | Restore from the trash |

Both return `200` and the message. Trashing moves the mail to the mail
server's trash folder, whatever the server calls it ("Deleted Messages",
"Bin", `[Gmail]/Trash`): here that folder is always `Trash`, and it isn't one
of the folders to move to. Nothing is deleted, and restoring moves the mail
back to the inbox.

Like archiving, trashing acts on the whole conversation in the folder you're
looking at: pass that folder as `folder` (default `inbox`). A draft is the
exception: it goes to the trash by itself, and the conversation it answers
stays where it is. A draft in the trash keeps `"draft": true` next to
`"trashed": true`, is left out of `drafts`, and its `url` opens it as mail.
Restoring makes it a draft again, in Drafts. The same goes for moving: a draft
moves by itself.

On a mail server without a trash folder, trashing deletes the mail there right
away. With a token that answers `422` and nothing happens:

```json
{ "error": "This account's mail server has no trash folder, so trashing would delete the mail there. Archive it instead." }
```

## Junk

| Request | Does |
|---------|------|
| `POST /tools/:tool_id/mails/:id/junk` | Move to junk |
| `DELETE /tools/:tool_id/mails/:id/junk` | Not junk: move back to the inbox |

Both return `200` and the message. Junk is the mail server's junk folder,
whatever the server calls it ("Spam", `INBOX.spam`, `[Gmail]/Spam`): here that
folder is always `Junk`, and it isn't one of the folders to move to. Only an
account whose server has one lists `junk` in `folders` and `junk_unread` in
`counts`; moving to junk on a server without one answers `422`. Like
archiving, both act on the whole conversation in the folder you're looking at
(`folder`, default `inbox`; `junk` for moving it out).

Mail that arrives in junk gives no `mail.received` event and doesn't count as
unread mail. Images in it stay hidden, also from a trusted sender.

## Drafts

`POST /tools/:tool_id/mails/drafts` saves a draft. Nothing is sent:

```json
{ "to": "rachel@northstarvc.com", "subject": "Re: Seed Round Follow-up", "body": "<p>Thursday at 2pm works. See you then!</p>", "in_reply_to": "<004@moonshot-snacks.com>" }
```

`to`, `cc` and `bcc` are comma-separated addresses, and `body` is HTML (or Markdown
with `"body_format": "markdown"`). An address
may come with a name (`Ann Lee <ann@example.com>`): a draft and the copy in Sent
keep the addresses, and the mail goes out to each person under the name the
account knows them by, the one given here when it had none. `in_reply_to`
is the `message_id` of the message you're replying to, and puts the draft in
its conversation. `quoted_message_id` is the `id` of the message a reply answers
or a forward forwards: it's kept out of `body` and added below it as it was
written (a reply's quote, or a forward's header block) when the mail goes out,
with the pictures it shows. `quote_html` is that quote as it should go out
instead: the whole of it, header line included, with a part taken out or
changed. It is kept the way mail is shown (no scripts), and a picture of the
quoted mail goes along while its `cid:` address is still in it. A draft answers
with `quote` (text) and `quote_html`: what it goes out with below `body`, as
written or as changed. `forward_attachment_ids` are the `id`s of
attachments of other mail in this account, which a forward takes along: they are
copied onto the draft. Returns `201` and the draft, which is copied to the
server's Drafts folder in the background, quote and attachments included.

`PATCH /tools/:tool_id/mails/drafts/:id` with any of the same fields changes
only those and returns the draft. Its attachments, `in_reply_to` and the
message it quotes stay as they are, and so does what was changed in the quote.
`remove_attachment_ids` names attachments of the draft itself to take off it.
`"quote_html": null` quotes the mail as it was written again, and so does
naming `quoted_message_id` without `quote_html`; `"quoted_message_id": null`
quotes nothing.

Both take `autosave: 1`, which the compose page sends when it saves a draft by
itself while someone writes: the draft is saved at once, and its copy in the
server's Drafts folder waits until it hasn't been saved again for 30 seconds.

`POST /tools/:tool_id/mails/drafts/:id/attachments` attaches files to a draft:
a `multipart/form-data` request with one or more `files[]` parts. They are
added to the attachments the draft has, which can be 25 MB together. Returns
`201` and the draft, with every attachment listed. No files, or too much,
answers `422` with `errors`.

```bash
curl -X POST https://dobase.example.com/tools/8/mails/drafts/12/attachments \
  -H "Authorization: Bearer $TOKEN" -H "Accept: application/json" \
  -F "files[]=@offer.pdf" -F "files[]=@terms.pdf"
```

A draft is discarded by moving it to the [trash](#trash). Drafts are deleted
for good in the browser.

## Sending

`POST /tools/:tool_id/mails` sends real email through the account's SMTP server:

```json
{ "to": "rachel@northstarvc.com", "cc": "", "bcc": "", "subject": "Re: Seed Round Follow-up", "body": "<p>Thursday at 2pm works. See you then!</p>", "in_reply_to": "<004@moonshot-snacks.com>" }
```

`to`, `cc` and `bcc` are comma-separated addresses, and `body` is HTML (or Markdown
with `"body_format": "markdown"`). An
address can have a name in front of it, as in `Rachel Kim <rachel@northstarvc.com>`.
A reply sends `in_reply_to`, the `message_id` of the message it answers: the
email gets `In-Reply-To` and `References` headers, so mail programs keep it in
that conversation, and its copy in Sent joins the conversation in Dobase. With
`quoted_message_id` the answered (or forwarded) message is quoted below `body`,
as for drafts, and `quote_html` is that quote as it should go out instead.
The API sends right away and says whether it went (the compose page sends in the
background instead, and keeps mail that couldn't be sent as a draft).
It returns `201` with the recipients and subject, and a copy goes into Sent:

```json
{ "to": ["rachel@northstarvc.com"], "cc": [], "bcc": [], "subject": "Re: Seed Round Follow-up" }
```

To send a saved draft, send its fields with `"draft_id": 12`, and the `id`s of
its attachments as `forward_attachment_ids` (only the attachments named there
go out); the draft is deleted once the email is sent. As in the browser, the email is made from the
fields in the request, not from what the draft holds, so send a reply draft's
`in_reply_to` too. The one exception is a quote that was changed: a request
that names the draft's `quoted_message_id` without `quote_html` sends the quote
as the draft has it, never the mail as it was written.

An invalid address returns `422` without sending anything, and so does a `draft_id`
that is no draft of this account (any more): a draft that was sent or deleted is
never sent a second time. A mail server that
refuses the email or can't be reached returns `422` too, and so does one that
offers no encryption while the account asks for it (then neither the password nor
the email was sent):

```json
{ "errors": ["Invalid email address: not an address"] }
```

## Sync

`POST /tools/:tool_id/sync` starts fetching new mail from the server in the
background and returns the sync status, which `GET /tools/:tool_id/sync` also
returns:

```json
{ "status": "syncing", "last_synced_at": null }
```

`status` is `pending`, `syncing`, `synced` or `error`, and `last_synced_at` is
the time of the last successful sync.

When the mail server turns down the username or password, the status is
`error` and the scheduled sync stops trying. It starts again when the account's
connection settings change, or after a `POST /tools/:tool_id/sync`.

## Contacts

`GET /tools/:tool_id/mails_contacts?q=ra` returns up to 8 people you have
mailed or received mail from whose name or address contains `q`. The people
you write to come first, those written to lately and often before the others
(mail in Sent counts, whichever mail program sent it), then the people who
only wrote to you. What begins a name or an address comes before what is
somewhere inside one:

```json
[
  { "email_address": "tom@galacticadventures.com", "name": "Tom Bradley" },
  { "email_address": "rachel@northstarvc.com", "name": "Rachel Kim" }
]
```

Without `q`, `GET /tools/:tool_id/mails_contacts` returns all remembered
contacts for the mailbox:

```json
[
  { "id": 1, "email_address": "rachel@northstarvc.com", "name": "Rachel Kim", "times_contacted": 3, "last_contacted_at": "2026-09-14T11:53:12.459Z" }
]
```

`PATCH /tools/:tool_id/mails_contacts/:id` with `{"name": "Rachel K."}` updates
a remembered contact's name (pass an empty string to clear it) and returns `200`
with the contact.

`DELETE /tools/:tool_id/mails_contacts/:id` removes a remembered contact and
returns `204`.
