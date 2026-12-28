import { test } from "node:test"
import assert from "node:assert/strict"
import { catchUpSteps, everythingFrom } from "services/chat_catch_up"

/**
 * "day a b*": the star is another version of the same part
 * @param {string} text
 */
const parts = (text) => text.split(" ").filter(Boolean).map((part) => ({ key: part.replaceAll("*", ""), version: part.includes("*") ? "new" : "old" }))

/**
 * What the page shows once the steps are done
 * @param {string} before
 * @param {string} now
 */
function caughtUp(before, now) {
  const steps = catchUpSteps(parts(before), parts(now))
  const list = parts(before).map(({ key }) => key).filter((key) => !steps.remove.includes(key))
  steps.insert.forEach(({ key, before: next }) => {
    const at = next === null ? list.length : list.indexOf(next)
    assert.notEqual(at, -1, `${key} goes before ${next}, which isn't there`)
    list.splice(at, 0, key)
  })
  return list.join(" ")
}

test("a chat that missed nothing is left alone", () => {
  assert.deepEqual(catchUpSteps(parts("day a b"), parts("day a b")), { remove: [], replace: [], insert: [] })
})

test("what was missed goes in after what is there, in order, with the day it opens", () => {
  assert.equal(caughtUp("day a", "day a b day2 c d"), "day a b day2 c d")
  assert.equal(caughtUp("", "day a b"), "day a b")
})

test("what was missed goes in before a message that arrived once the line was back", () => {
  assert.equal(caughtUp("day a d", "day a b c d"), "day a b c d")
})

test("a changed message is drawn again, and only that one", () => {
  assert.deepEqual(catchUpSteps(parts("day a b c"), parts("day a b* c")), { remove: [], replace: [ "b" ], insert: [] })
})

test("what is gone goes, a day without messages too", () => {
  assert.deepEqual(catchUpSteps(parts("day a day2 b"), parts("day a")), { remove: [ "day2", "b" ], replace: [], insert: [] })
  assert.deepEqual(catchUpSteps(parts("day a"), []).remove, [ "day", "a" ])
})

test("messages that arrived in the wrong order are put in the right one", () => {
  assert.equal(caughtUp("day a c b d", "day a b c d"), "day a b c d")
  assert.equal(caughtUp("day d a b", "day a b c d"), "day a b c d")
})

test("a page that ends before the newest message gets nothing added, but what it shows is right", () => {
  const steps = catchUpSteps(parts("day a b c"), parts("day a b* d e"), { insert: false })

  assert.deepEqual(steps, { remove: [ "c" ], replace: [ "b" ], insert: [] })
})

test("pages are asked for until the last, and what two of them share counts once, as drawn first", async () => {
  /** @type {Record<string, { parts: string[][], next: string | null }>} */
  const pages = {
    1: { parts: [ [ "day", "p1" ], [ "a", "p1" ], [ "b", "p1" ] ], next: "2" },
    2: { parts: [ [ "day", "p2" ], [ "b", "p2" ], [ "c", "p2" ] ], next: null }
  }
  const everything = await everythingFrom(async (from) => pages[from], "1", { key: ([ key ]) => key })

  assert.deepEqual([ ...everything.values() ], [ [ "day", "p1" ], [ "a", "p1" ], [ "b", "p1" ], [ "c", "p2" ] ])
})

test("no page is asked for that isn't needed, nor the same one for ever", async () => {
  /** @type {string[]} */
  const asked = []
  const ask = async (/** @type {string} */ from) => {
    asked.push(from)
    return { parts: [ from ], next: String(Number(from) + 1) }
  }
  await everythingFrom(ask, "1", { key: String, enough: (next) => next > "3" })
  assert.deepEqual(asked, [ "1", "2", "3" ])

  let times = 0
  await everythingFrom(async () => { times += 1; return { parts: [ "a" ], next: "1" } }, "1", { key: String })
  assert.equal(times, 2)
})
