import test from "node:test"
import assert from "node:assert/strict"
import { findDuplicateNames, formatDuplicateNames } from "services/file_conflict"

test("findDuplicateNames returns matching names in order without repeats", () => {
  const existing = ["notes.md", "report.pdf", "photo.png"]
  const incoming = ["fresh.txt", "report.pdf", "notes.md", "report.pdf"]

  assert.deepEqual(findDuplicateNames(incoming, existing), ["report.pdf", "notes.md"])
})

test("findDuplicateNames returns empty array when nothing collides", () => {
  assert.deepEqual(findDuplicateNames(["a.txt", "b.txt"], ["c.txt"]), [])
})

test("formatDuplicateNames lists up to maxShown names and summarizes the rest", () => {
  assert.equal(formatDuplicateNames(["a.txt", "b.txt"]), "a.txt, b.txt")
  assert.equal(formatDuplicateNames(["a.txt", "b.txt", "c.txt", "d.txt", "e.txt"], 3), "a.txt, b.txt, c.txt (+2)")
})
