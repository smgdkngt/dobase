import test from "node:test"
import assert from "node:assert/strict"
import { activeHeadingIndex, buildToc, slugifyHeading } from "services/document_toc"

test("slugifyHeading normalizes accents, punctuation, and unicode letters", () => {
  assert.equal(slugifyHeading("Hello, World!"), "hello-world")
  assert.equal(slugifyHeading("Überblick & Résumé"), "uberblick-resume")
  assert.equal(slugifyHeading("بخش اول"), "بخش-اول")
  assert.equal(slugifyHeading("   ---   "), "")
})

test("buildToc returns empty when fewer than two non-empty headings exist", () => {
  assert.deepEqual(buildToc([]), [])
  assert.deepEqual(buildToc([ { level: 1, text: "Only one" } ]), [])
  assert.deepEqual(buildToc([ { level: 1, text: "Only one" }, { level: 2, text: "   " } ]), [])
})

test("buildToc computes relative depth, caps indentation, and deduplicates slugs", () => {
  const entries = buildToc([
    { level: 2, text: "Overview" },
    { level: 3, text: "Details" },
    { level: 4, text: "Deep" },
    { level: 6, text: "Very deep" },
    { level: 2, text: "Overview" },
    { level: 2, text: "!!!" }
  ])

  assert.deepEqual(entries, [
    { index: 0, level: 2, depth: 0, text: "Overview", id: "overview" },
    { index: 1, level: 3, depth: 1, text: "Details", id: "details" },
    { index: 2, level: 4, depth: 2, text: "Deep", id: "deep" },
    { index: 3, level: 6, depth: 3, text: "Very deep", id: "very-deep" },
    { index: 4, level: 2, depth: 0, text: "Overview", id: "overview-2" },
    { index: 5, level: 2, depth: 0, text: "!!!", id: "section-6" }
  ])
})

test("activeHeadingIndex picks the last heading at or above the threshold", () => {
  assert.equal(activeHeadingIndex([]), -1)
  assert.equal(activeHeadingIndex([ 120, 400, 800 ]), 0)
  assert.equal(activeHeadingIndex([ -200, 40, 350 ]), 1)
  assert.equal(activeHeadingIndex([ -500, -100, 96 ]), 2)
  assert.equal(activeHeadingIndex([ -500, -100, 97 ]), 1)
})
