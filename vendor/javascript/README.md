# The vendored editor bundle

`rhino-editor.js` is not the package from npm. It is one esbuild bundle of
rhino-editor together with the TipTap extensions Dobase adds, all sharing a
single copy of `@tiptap/core`. A separately pinned extension would pull in a
second copy, giving the editor two schemas, and the extension would quietly do
nothing.

What it holds today:

| Export | Package | Used by |
| --- | --- | --- |
| `TipTapEditor`, `AttachmentManager` | `rhino-editor` | every editor |
| `Mention` | `@tiptap/extension-mention` | chat, card and todo comments |
| `Collaboration`, `CollaborationCaret` | `@tiptap/extension-collaboration`, `-caret` | documents, where several people write at once |
| `Table`, `TableRow`, `TableHeader`, `TableCell` | `@tiptap/extension-table` | documents |
| `TaskList`, `TaskItem` | `@tiptap/extension-list` | documents |
| `Y`, `Awareness`, `applyAwarenessUpdate`, `encodeAwarenessUpdate`, `removeAwarenessStates` | `yjs`, `y-protocols` | `services/document_sync.js` |

## Rebuilding it

The packages are taken as they were on 18 September 2026 (`--before`): TipTap 3.31.3, yjs 13.6.32,
@tiptap/y-tiptap 3.0.9, y-protocols 1.0.7, esbuild 0.28.2. Without the date npm takes newer yjs and
y-tiptap, and with those the browser test "a document two people have open stays open when the first
of them leaves" (`docs_test.rb`) failed two to four times in six (5 December 2026). Built without the table and list lines,
the same command gives the bundle of September byte for byte.

```bash
npm i --before=2026-09-18T23:59:00Z rhino-editor@0.18.3 "@tiptap/extension-mention@^3" "@tiptap/suggestion@^3" \
      "@tiptap/extension-collaboration@^3" "@tiptap/extension-collaboration-caret@^3" \
      "@tiptap/extension-table@^3" "@tiptap/extension-list@^3" \
      yjs y-protocols esbuild
```

`entry.js` re-exports everything in the table above:

```js
export { TipTapEditor, AttachmentManager } from "rhino-editor"
export { Mention } from "@tiptap/extension-mention"
export { Collaboration } from "@tiptap/extension-collaboration"
export { CollaborationCaret } from "@tiptap/extension-collaboration-caret"
export { Table, TableRow, TableHeader, TableCell } from "@tiptap/extension-table"
export { TaskList, TaskItem } from "@tiptap/extension-list"
export * as Y from "yjs"
export { Awareness, applyAwarenessUpdate, encodeAwarenessUpdate, removeAwarenessStates } from "y-protocols/awareness"
```

```bash
npx esbuild entry.js --bundle --format=esm --minify --outfile=rhino-editor.js
```

Check the bundle's last `export{...}` still lists every name above before
copying it over, and run the browser tests for documents and chat.
