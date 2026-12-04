import { test } from "node:test"
import assert from "node:assert/strict"
import { clipboardFiles, droppedFiles, isExternalFileDrag, mergeFiles, normalizeFile } from "services/chat_files"

test("clipboardFiles reads files from clipboardData.files without duplicating items", () => {
  const shot = new File([ "png" ], "screenshot.png", { type: "image/png" })
  const clipboard = {
    files: [ shot ],
    items: [ { kind: "file", getAsFile: () => shot } ]
  }

  assert.deepEqual(clipboardFiles(/** @type {any} */ (clipboard)), [ shot ])
})

test("clipboardFiles falls back to clipboardData.items when files is empty", () => {
  const shot = new File([ "png" ], "", { type: "image/png" })
  const clipboard = {
    files: [],
    items: [
      { kind: "string", getAsFile: () => null },
      { kind: "file", getAsFile: () => shot }
    ]
  }

  assert.deepEqual(clipboardFiles(/** @type {any} */ (clipboard)), [ shot ])
})

test("clipboardFiles skips files when clipboard carries non-empty text/plain (e.g. spreadsheets or Word)", () => {
  const shot = new File([ "png" ], "image.png", { type: "image/png" })
  const clipboard = {
    files: [ shot ],
    items: [
      { kind: "string", getAsFile: () => null },
      { kind: "file", getAsFile: () => shot }
    ],
    getData: (/** @type {string} */ type) => (type === "text/plain" ? "Column A\tColumn B" : "")
  }

  assert.deepEqual(clipboardFiles(/** @type {any} */ (clipboard)), [])
})

test("clipboardFiles still takes files when text/plain is empty or whitespace", () => {
  const shot = new File([ "png" ], "screenshot.png", { type: "image/png" })
  const clipboard = {
    files: [ shot ],
    items: [ { kind: "file", getAsFile: () => shot } ],
    getData: (/** @type {string} */ type) => (type === "text/plain" ? "   \n" : "")
  }

  assert.deepEqual(clipboardFiles(/** @type {any} */ (clipboard)), [ shot ])
})

test("clipboardFiles returns empty array for plain text or missing clipboard", () => {
  assert.deepEqual(clipboardFiles(null), [])
  assert.deepEqual(clipboardFiles(/** @type {any} */ ({ files: [], items: [ { kind: "string", getAsFile: () => null } ] })), [])
})

test("normalizeFile preserves named files and gives unnamed pasted images a filename", () => {
  const named = new File([ "hi" ], "notes.txt", { type: "text/plain" })
  assert.equal(normalizeFile(named), named)

  const unnamedPng = new File([ "png" ], "", { type: "image/png" })
  const normalizedPng = normalizeFile(unnamedPng)
  assert.equal(normalizedPng.name, "pasted-image.png")
  assert.equal(normalizedPng.type, "image/png")

  const unnamedOther = new File([ "bin" ], "", { type: "application/pdf" })
  assert.equal(normalizeFile(unnamedOther).name, "pasted-file")
})

test("mergeFiles appends new picks without dropping earlier files", () => {
  const first = new File([ "a" ], "one.txt", { type: "text/plain", lastModified: 1000 })
  const second = new File([ "b" ], "", { type: "image/webp", lastModified: 2000 })

  const merged = mergeFiles([ first ], [ second ])
  assert.equal(merged.length, 2)
  assert.equal(merged[0].name, "one.txt")
  assert.equal(merged[1].name, "pasted-image.webp")
})

test("mergeFiles skips files matching name, size, and lastModified of an already selected file", () => {
  const first = new File([ "same" ], "report.pdf", { type: "application/pdf", lastModified: 1000 })
  const sameAgain = new File([ "same" ], "report.pdf", { type: "application/pdf", lastModified: 1000 })
  const differentTime = new File([ "same" ], "report.pdf", { type: "application/pdf", lastModified: 2000 })
  const differentSize = new File([ "longer" ], "report.pdf", { type: "application/pdf", lastModified: 1000 })
  const differentName = new File([ "same" ], "other.pdf", { type: "application/pdf", lastModified: 1000 })

  const merged = mergeFiles([ first ], [ sameAgain, differentTime, differentTime, differentSize, differentName ])
  assert.deepEqual(
    merged.map((file) => [ file.name, file.size, file.lastModified ]),
    [
      [ "report.pdf", 4, 1000 ],
      [ "report.pdf", 4, 2000 ],
      [ "report.pdf", 6, 1000 ],
      [ "other.pdf", 4, 1000 ]
    ]
  )
})

test("droppedFiles skips directory entries and empty untyped files", () => {
  const folderAsFile = new File([ "dir" ], "Documents", { type: "" })
  const emptyUntyped = new File([], "EmptyFolder", { type: "" })
  const emptyTyped = new File([], "empty.txt", { type: "text/plain" })
  const extensionless = new File([ "all:" ], "Makefile", { type: "" })
  const photo = new File([ "png" ], "photo.png", { type: "image/png" })

  const withEntries = {
    files: [ folderAsFile, photo ],
    items: [
      { kind: "file", webkitGetAsEntry: () => ({ isDirectory: true }), getAsFile: () => folderAsFile },
      { kind: "file", webkitGetAsEntry: () => ({ isDirectory: false }), getAsFile: () => photo }
    ]
  }
  assert.deepEqual(droppedFiles(/** @type {any} */ (withEntries)), [ photo ])

  const onlyDirectory = {
    files: [ folderAsFile ],
    items: [
      { kind: "file", webkitGetAsEntry: () => ({ isDirectory: true }), getAsFile: () => folderAsFile }
    ]
  }
  assert.deepEqual(droppedFiles(/** @type {any} */ (onlyDirectory)), [])

  const fallbackFiles = {
    files: [ emptyUntyped, emptyTyped, extensionless, photo ],
    items: []
  }
  assert.deepEqual(droppedFiles(/** @type {any} */ (fallbackFiles)), [ emptyTyped, extensionless, photo ])
})

test("isExternalFileDrag matches desktop file drags and ignores Dobase or in-document drags", () => {
  assert.equal(isExternalFileDrag(/** @type {any} */ ({ types: [ "Files" ] })), true)
  assert.equal(isExternalFileDrag(/** @type {any} */ ({ types: [ "Files" ] }), { internal: true }), false)
  assert.equal(isExternalFileDrag(/** @type {any} */ ({ types: [ "Files", "application/x-dobase" ] })), false)
  assert.equal(isExternalFileDrag(/** @type {any} */ ({ types: [ "text/plain" ] })), false)
  assert.equal(isExternalFileDrag(null), false)
})
