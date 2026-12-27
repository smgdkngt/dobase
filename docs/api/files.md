# Files

## List and search files

`GET /tools/:tool_id/files` lists the folders and files at the top level. Add
`?folder_id=5` to list that folder instead. `folder` is `null` at the top
level, and `breadcrumbs` are the folders above it, from the top down. `shared`
is true when a folder or file has a [share link](#share-links).

Optional query parameters:
- `q`: searches across file names, folder paths, and the text of text, markdown,
  CSV/TSV, and DOCX files (across the whole tool, or within `folder_id` and its
  subfolders). Each matching file includes `folder_path` and `excerpt` (when the
  match is in the file's text).
- `sort`: `name` (default), `size`, or `date`.
- `dir`: `asc` or `desc` (defaults to `asc` for `name`, `desc` for `size` and
  `date`). When `q` is given without `sort`, files are ordered by relevance.

```json
{
  "tool": { "id": 5, "name": "Team Files", "type": "files", "url": "...", "created_at": "...", "updated_at": "..." },
  "url": "https://dobase.example.com/tools/5/files?folder_id=5",
  "sort": "name",
  "dir": "asc",
  "folder": { "id": 5, "name": "Photos", "parent_id": 1 },
  "breadcrumbs": [
    { "id": 1, "name": "Brand Assets", "parent_id": null }
  ],
  "folders": [
    {
      "id": 6,
      "name": "Launch Event",
      "parent_id": 5,
      "shared": false,
      "new_since_visit": true,
      "url": "https://dobase.example.com/tools/5/files?folder_id=6",
      "created_at": "2026-09-14T15:52:04.113Z",
      "updated_at": "2026-09-14T15:52:04.113Z"
    }
  ],
  "files": [
    {
      "id": 16,
      "name": "budget.csv",
      "content_type": "text/csv",
      "file_size": 34,
      "folder_id": 5,
      "creator": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" },
      "shared": false,
      "url": "https://dobase.example.com/tools/5/files/items/16",
      "download_url": "https://dobase.example.com/tools/5/files/items/16/download",
      "created_at": "2026-09-14T15:52:04.323Z",
      "updated_at": "2026-09-14T15:52:04.336Z"
    }
  ]
}
```

`file_size` is in bytes.

`new_since_visit` is true when someone else added a file to that folder after
you last opened it in the browser (or, for a folder you never opened, after you
joined the tool). Opening a folder in the browser clears it; this request
doesn't.

## Files

### Show

`GET /tools/:tool_id/files/items/:id` returns the file fields above plus
`share`, its public link or `null`:

```json
{
  "id": 12,
  "name": "team-contacts.txt",
  "shared": true,
  "share": {
    "url": "https://dobase.example.com/s/Qm9vbXNoYXJlLWxpbmstZXhhbXBsZS10b2tlbg",
    "expires_at": "2026-10-01T00:00:00.000Z",
    "password_protected": true,
    "download_count": 0,
    "created_at": "2026-09-14T15:52:05.235Z"
  }
}
```

### Upload

`POST /tools/:tool_id/files/uploads` as `multipart/form-data` with one or more
`files[]` fields (or a single `file`) and an optional `folder_id`. Each file can
be up to 200 MB. Returns `201` and an array with the new files, and lets the
tool's collaborators know.

```bash
curl -H "Authorization: Bearer $DOBASE_TOKEN" -H "Accept: application/json" \
  -F "files[]=@budget.csv" -F "files[]=@launch-notes.md" -F folder_id=5 \
  https://dobase.example.com/tools/5/files/uploads
```

By default, uploading a file with the same name as an existing one adds it
alongside the existing file. Pass `on_conflict` to handle duplicates instead:
- `ask`: returns `409` with `{ "error": "...", "conflicts": [{ "id", "name", "file_size", "updated_at" }] }`
  and saves nothing when a file with the same name already exists.
- `replace`: moves the existing file to the trash (kept for 30 days) and adds
  the new file under that name.
- `keep`: saves the new file under a numbered name (e.g. `budget (2).csv`).
- `skip`: skips conflicting files and uploads only the rest (returns `200` and `[]` if all were skipped).

When a file is refused, because it is too large or a blocked type such as
`.exe` or `.sh`, none of the files are saved and you get `422`:

```json
{ "errors": ["deploy.sh: File type .sh is not allowed for security reasons"] }
```

### Download

`GET /tools/:tool_id/files/items/:item_id/download` sends the file itself, as
an attachment with its name. This is the `download_url` of a file.

### What is in a file

`GET /tools/:tool_id/file_previews/:id` gives what Dobase can read out of a
file without downloading it. It is the `preview_url` of a file here, and of an
attachment of a mail, a card or a todo and of a file in a chat: the same
address in every tool, with that tool's id.

```json
{
  "id": 41,
  "name": "budget.xlsx",
  "content_type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  "byte_size": 6700,
  "kind": "table",
  "download_url": "...",
  "sheets": [
    { "name": "Budget", "rows": [["Date", "Item", "Amount"], ["2026-10-09", "Paper", "12.5"]], "more": false }
  ]
}
```

- `kind` says what follows. `table` (a csv, tsv or xlsx) has `sheets`: every
  cell as text, a formula as its last result, a date as `2026-10-09`, a
  percentage as `25%`, the first 1,000 rows and 50 columns (fewer of a very
  large workbook), and `more` when the
  file has more. Every row is as wide as the widest, and a sheet that the
  workbook hides is left out. `document` (a docx) has `blocks`:
  `{"kind": "heading", "text": "...", "level": 1}`, `paragraph` and `list_item`
  with `text`, and `table` with `rows`; and `more` when the document goes on
  past what is given (3,000 blocks, 500,000 characters). `text` (plain text,
  markdown, code) has `text` (the first 512 KB) and `more` when the file is
  larger.
- `image`, `pdf`, `audio` and `video` have nothing more: download the file.
  `kind` is `null` for a file Dobase can't read (a presentation, a zip, an
  older Office file), an xlsx or docx over 20 MB or one that unpacks to more
  than is read, or a file that isn't what its name says. A csv of any size is
  read from its start.
- An `id` that is not a file of this tool is `404`.

### Beside the list

`GET /tools/:tool_id/files/pane?file_id=12` is what the page shows beside the list
for one file: `{"file": {...}}`, the file as above. `?folder_id=3` is a folder with
what is in it: `{"folder": {...}, "file_count": 4, "folder_count": 1, "folders": [...],
"files": [...]}`, the first 50 of each by name. A read token may ask.

### Rename and move

`PATCH /tools/:tool_id/files/items/:id` with `{"name": "contacts.txt"}` renames
the file, and `{"folder_id": 3}` moves it into folder 3. Use `null` to move it
to the top level. A folder of another tool is `404`. Returns the file.

### Delete and restore

- `DELETE /tools/:tool_id/files/items/:id` moves the file to the trash (kept for
  30 days) and returns `204`.
- `POST /tools/:tool_id/files/items/:item_id/restoration` restores a trashed file
  and returns it. If its folder is still in the trash, the file lands at the top
  level.

## Folders

- `POST /tools/:tool_id/files/folders` with `{"name": "Launch Event", "parent_id": 5}`
  creates a folder, at the top level without `parent_id`, and returns `201` and
  the folder as it appears in the list above.
- `PATCH /tools/:tool_id/files/folders/:id` with `{"name": "Product Photos"}`
  renames it, and `{"parent_id": 1}` moves it into folder 1 (`null` for the top
  level). Returns the folder. Moving a folder into itself or one of its
  subfolders is `422`. Folders nest at most 10 levels deep.
- `DELETE /tools/:tool_id/files/folders/:id` moves the folder with everything in
  it to the trash (kept for 30 days), and returns `204`.
- `POST /tools/:tool_id/files/folders/:folder_id/restoration` restores a trashed
  folder with everything trashed along with it, and returns the folder.
- `GET /tools/:tool_id/files/trash` lists top-level trashed folders and files,
  each with `trashed_at`. Emptying the trash and permanently deleting trashed
  items stay browser-only (tokens get `403`).
- `GET /tools/:tool_id/files/folders/:folder_id/download` sends a zip of the
  folder, subfolders included. Zips are limited to 1 GB and 1,000 files; a
  larger folder is `413` with an `error` saying so.

## Share links

A share link is a public URL. Anyone who has it can download the file, or
browse and download the folder, without signing in.

`GET /tools/:tool_id/files/items/:item_id/share` for a file, or
`GET /tools/:tool_id/files/folders/:folder_id/share` for a folder, returns the
link, or `404` when there is none.

Links are created, changed and removed in the browser only. Tokens get `403`, because a
public link made with a leaked token would keep working after the token is revoked.

```json
{
  "url": "https://dobase.example.com/s/Qm9vbXNoYXJlLWxpbmstZXhhbXBsZS10b2tlbg",
  "expires_at": "2026-10-01T00:00:00.000Z",
  "password_protected": true,
  "download_count": 0,
  "created_at": "2026-09-14T15:52:05.235Z"
}
```

The password is never returned, only whether there is one.
