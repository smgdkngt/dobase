# Docs

## Documents

`GET /tools/:tool_id/docs` returns the documents, last edited first, 30 per
page, each with its `word_count` and a plain-text `preview` of the start of its
content. Query parameters:

- `q` — filter to documents whose title or text contains every word (`"quoted words"` stay together).
- `page` — page number, starting at 1.

```json
{
  "tool": { "id": 4, "name": "Launch Docs", "type": "docs", "url": "...", "created_at": "...", "updated_at": "..." },
  "url": "https://dobase.example.com/tools/4/docs",
  "page": 1,
  "total_pages": 1,
  "total_count": 1,
  "documents": [
    {
      "id": 3,
      "title": "FAQ Draft",
      "word_count": 42,
      "preview": "Frequently Asked Questions Q: Can I actually eat these in space? A: Technically yes! Our snacks are crumb-free by design...",
      "locked": true,
      "changed_since_read": true,
      "locked_by": { "id": 2, "name": "Marcus Rivera", "email_address": "marcus@moonshot-snacks.com" },
      "updated_by": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" },
      "url": "https://dobase.example.com/tools/4/docs/documents/3",
      "created_at": "...",
      "updated_at": "..."
    }
  ]
}
```

When `q` is given, `query` echoes the search query in the response.

`locked` is true while someone has the document open in the browser editor,
and `locked_by` names one of them (otherwise it is `null`). People in the
editor write in a shared copy of the text that merges what they type, so they
don't wait for each other; this field is there for writes from outside the
editor, which replace the text wholesale. It clears when the last of them
leaves, and lapses after five minutes if their browsers stop checking in.

`changed_since_read` is true when someone else edited the document after you
last opened it in the browser, to read or to edit (or, for a document you never
opened, after you joined the tool). The list and a document's own `GET` have
it; reading through the API doesn't clear it.

## Show a document

`GET /tools/:tool_id/docs/documents/:id` returns the fields above plus
`creator` and the content, as plain text, HTML and Markdown:

```json
{
  "creator": { "id": 2, "name": "Marcus Rivera", "email_address": "marcus@moonshot-snacks.com" },
  "content": "Frequently Asked Questions\n\nQ: Can I actually eat these in space?\n\nA: Technically yes! ...",
  "content_html": "<h1>Frequently Asked Questions</h1>\n<p><strong>Q: Can I actually eat these in space?</strong></p>\n<p>A: Technically yes! ...</p>",
  "content_markdown": "# Frequently Asked Questions\n\n**Q: Can I actually eat these in space?**\n\nA: Technically yes! ..."
}
```

Requesting `GET /tools/:tool_id/docs/documents/:id.md` returns the document
directly as `text/markdown` (with `# <title>` prepended unless the body already
starts with it). Passing `?download=1` on `.md` or `.html` sets
`Content-Disposition: attachment` (and returns a standalone HTML document for
`.html`). Complex table cell content (such as lists, code blocks, or multiple
paragraphs) is simplified into semicolon-separated text in Markdown.

## Create a document

`POST /tools/:tool_id/docs/documents` with:

```json
{ "docs_document": { "title": "Launch plan", "content": "# Launch plan\n\n- Step **one**", "content_format": "markdown" } }
```

`content_format` is `"html"` (default) or `"markdown"` (converted on the server
to editor HTML; raw HTML in Markdown is escaped). Both `title` and `content` are
optional: without a title the document is called "Untitled". Returns `201` and
the document, and notifies the tool's other collaborators.

## Update a document

`PATCH /tools/:tool_id/docs/documents/:id` with `title`, `content` and optional
`content_format` (`"html"` or `"markdown"`) under `docs_document`. The content
replaces the whole document; prefer [append](#append-to-a-document) or
[replace](#edit-part-of-a-document) for targeted changes. Returns the document.
Anyone reading it in the browser sees the change straight away. An update that
changes nothing (the same title and text) returns the document as it is, without
making you its last editor.

Pass an optional `if_updated_at` to guard against overwriting someone else's
edit in between. The check is advisory (checked before writing, without taking
a lock across concurrent requests) and compared at millisecond precision in UTC:
send the exact ISO 8601 timestamp with milliseconds from the document's
`updated_at`, such as `2026-09-14T15:47:13.519Z` (an unparseable value answers
`422`). If the document changed since then, the request answers `409`:

```json
{ "error": "Document was updated since then", "updated_at": "2026-09-14T15:47:13.519Z" }
```

While someone else has the document open in the editor, updates answer `409`,
because their editor would save over your change:

```json
{ "error": "Marcus Rivera is editing this document" }
```

Try again once `locked` is false. Your own editor doesn't stop you, and a
write that goes through replaces the shared copy the editors were using: an
editor that is still open loads the document again with your text, and what
was being typed in it at that moment is dropped.

## Append to a document

`POST /tools/:tool_id/docs/documents/:document_id/append` adds content to the
end of a document without replacing what is already there:

```json
{ "content": "- Follow up with Marcus", "content_format": "markdown", "if_updated_at": "2026-09-14T15:47:13.519Z" }
```

`content_format` is `"html"` (default) or `"markdown"`, and `if_updated_at` is
optional. Returns `200` and the updated document. Answers `409` while someone
else has the document open or if `if_updated_at` no longer matches, and `422`
when `content` is blank.

## Edit part of a document

`POST /tools/:tool_id/docs/documents/:document_id/replacement` replaces a
plain-text passage that appears exactly once in the document, keeping
surrounding formatting, attachments, mentions and tables intact:

```json
{ "replace": "draft", "with": "**final**", "content_format": "markdown", "if_updated_at": "2026-09-14T15:47:13.519Z" }
```

- `content_format` is `"text"` (default: inserts `with` as plain text, turning
  newlines into `<br>`) or `"markdown"` (formats `with` as inline Markdown —
  bold, italic, strikethrough, inline code, links and line breaks; block-level
  Markdown answers `422`). HTML mode is not supported.
- `replace` is matched against the rendered text returned by
  `GET /tools/:tool_id/docs/documents/:id` (never raw HTML tags, attributes or
  attachment `sgid`s) and applied at text-node level. A passage that spans
  formatting boundaries cannot be replaced in place and answers `422`; match a
  shorter unformatted passage or update the whole document instead.
- `with` may be `""` to remove the matched passage.
- `if_updated_at` is optional (same advisory millisecond-precision check as
  update).

Returns `200` and the updated document. Answers `422` when `replace` is blank,
not found, matches more than once, or spans formatting boundaries, and `409`
while someone else has the document open or if `if_updated_at` no longer
matches.

## Delete a document

`DELETE /tools/:tool_id/docs/documents/:id` moves the document to the trash (kept
for 30 days) and returns `204`. Like an update, it answers `409` while someone
else has the document open in the editor.

## Trash and restore

- `GET /tools/:tool_id/docs/trash` returns trashed documents, newest first, each
  with `trashed_at`.
- `POST /tools/:tool_id/docs/documents/:document_id/restoration` restores a
  trashed document and returns it.
- Emptying the trash and permanently deleting a trashed document stay browser-only
  (tokens get `403`).
