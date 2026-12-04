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

## Show a document

`GET /tools/:tool_id/docs/documents/:id` returns the fields above plus
`creator` and the content, as plain text and as HTML:

```json
{
  "creator": { "id": 2, "name": "Marcus Rivera", "email_address": "marcus@moonshot-snacks.com" },
  "content": "Frequently Asked Questions\n\nQ: Can I actually eat these in space?\n\nA: Technically yes! ...",
  "content_html": "<h1>Frequently Asked Questions</h1>\n<p><strong>Q: Can I actually eat these in space?</strong></p>\n<p>A: Technically yes! ...</p>"
}
```

## Create a document

`POST /tools/:tool_id/docs/documents` with:

```json
{ "docs_document": { "title": "Launch plan", "content": "<h1>Launch plan</h1><p>Step one</p>" } }
```

Both are optional: without a title the document is called "Untitled". Returns
`201` and the document, and notifies the tool's other collaborators.

## Update a document

`PATCH /tools/:tool_id/docs/documents/:id` with `title` and/or `content` under
`docs_document`. The content replaces the whole document, so to change part of
it, fetch `content_html`, edit that and send all of it back. Returns the
document. Anyone reading it in the browser sees the change straight away.
An update that changes nothing (the same title and text) returns the document
as it is, without making you its last editor.

While someone else has the document open in the editor, updates answer `409`,
because their editor would save over your change:

```json
{ "error": "Marcus Rivera is editing this document" }
```

Try again once `locked` is false. Your own editor doesn't stop you, and a
write that goes through replaces the shared copy the editors were using: an
editor that is still open loads the document again with your text, and what
was being typed in it at that moment is dropped.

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
