import { test } from "node:test"
import assert from "node:assert/strict"
import { formatTitleWithCount, setTitleCount, setPageTitle, resetTitleCount } from "services/page_title"

test("formatTitleWithCount prepends unread count and strips existing prefix", () => {
  assert.equal(formatTitleWithCount("Board - Dobase", 3), "(3) Board - Dobase")
  assert.equal(formatTitleWithCount("(2) Board - Dobase", 5), "(5) Board - Dobase")
  assert.equal(formatTitleWithCount("(99+) Board - Dobase", 1), "(1) Board - Dobase")
  assert.equal(formatTitleWithCount("Board - Dobase", 120), "(99+) Board - Dobase")
  assert.equal(formatTitleWithCount("(3) Board - Dobase", 0), "Board - Dobase")
  assert.equal(formatTitleWithCount("(3) Board - Dobase", -4), "Board - Dobase")
})

test("setTitleCount and setPageTitle keep the unread prefix when the page title changes", () => {
  const prevDocument = globalThis.document
  globalThis.document = /** @type {any} */ ({ title: "Dobase" })
  try {
    resetTitleCount()
    setTitleCount(3)
    assert.equal(document.title, "(3) Dobase")

    setPageTitle("Team Chat - Dobase")
    assert.equal(document.title, "(3) Team Chat - Dobase")

    setTitleCount(0)
    assert.equal(document.title, "Team Chat - Dobase")
  } finally {
    resetTitleCount()
    globalThis.document = prevDocument
  }
})
