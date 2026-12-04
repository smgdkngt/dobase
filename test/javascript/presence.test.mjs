import test from "node:test"
import assert from "node:assert/strict"
import { audienceAriaLabel, facepileLayout, parseUserIds } from "services/presence"

test("parseUserIds reads comma-separated numeric ids and ignores blanks", () => {
  assert.deepEqual(parseUserIds("5,6,7"), [ 5, 6, 7 ])
  assert.deepEqual(parseUserIds(" 12 , 34 "), [ 12, 34 ])
  assert.deepEqual(parseUserIds(""), [])
  assert.deepEqual(parseUserIds(null), [])
  assert.deepEqual(parseUserIds(undefined), [])
  assert.deepEqual(parseUserIds("0,-1,abc,9"), [ 9 ])
})

test("a present member from the overflow chip is shown dynamically and subtracted from +N", () => {
  const layout = facepileLayout({
    staticIds: [ 1, 2, 3, 4 ],
    overflowIds: [ 5, 6 ],
    people: [ { id: 5, name: "Eva" } ]
  })

  assert.deepEqual(layout.extraPeople.map((p) => p.id), [ 5 ])
  assert.equal(layout.overflowRemaining, 1)
  assert.deepEqual(layout.presentNames, [ "Eva" ])
  assert.equal(layout.hasAny, true)
})

test("when every overflow member is present, overflowRemaining drops to zero", () => {
  const layout = facepileLayout({
    staticIds: [ 1, 2, 3, 4 ],
    overflowIds: [ 5 ],
    people: [ { id: 5, name: "Eva" } ]
  })

  assert.deepEqual(layout.extraPeople.map((p) => p.id), [ 5 ])
  assert.equal(layout.overflowRemaining, 0)
  assert.equal(layout.hasAny, true)
})

test("present static members light up without becoming dynamic faces or changing overflow", () => {
  const layout = facepileLayout({
    staticIds: [ 1, 2, 3, 4 ],
    overflowIds: [ 5, 6 ],
    people: [
      { id: 2, name: "Ben" },
      { id: 5, name: "Eva" }
    ]
  })

  assert.equal(layout.presentIds.has(2), true)
  assert.equal(layout.presentIds.has(5), true)
  assert.deepEqual(layout.extraPeople.map((p) => p.id), [ 5 ])
  assert.equal(layout.overflowRemaining, 1)
  assert.deepEqual(layout.presentNames, [ "Ben", "Eva" ])
})

test("a newly added collaborator not in static or overflow appears without reducing overflow", () => {
  const layout = facepileLayout({
    staticIds: [ 1, 2, 3, 4 ],
    overflowIds: [ 5, 6 ],
    people: [ { id: 99, name: "Zara" } ]
  })

  assert.deepEqual(layout.extraPeople.map((p) => p.id), [ 99 ])
  assert.equal(layout.overflowRemaining, 2)
})

test("extraPeople and presentNames are sorted by name and deduplicated by id", () => {
  const layout = facepileLayout({
    staticIds: [ 1 ],
    overflowIds: [ 5, 6 ],
    people: [
      { id: 6, name: "Zoe" },
      { id: 5, name: "Anna" },
      { id: 5, name: "Anna" },
      { id: 1, name: "Clara" }
    ]
  })

  assert.deepEqual(layout.extraPeople.map((p) => p.name), [ "Anna", "Zoe" ])
  assert.deepEqual(layout.presentNames, [ "Anna", "Clara", "Zoe" ])
  assert.equal(layout.overflowRemaining, 0)
})

test("private tool with no static faces reports hasAny only when someone arrives", () => {
  const empty = facepileLayout({ staticIds: [], overflowIds: [], people: [] })
  assert.equal(empty.hasAny, false)
  assert.equal(empty.overflowRemaining, 0)

  const joined = facepileLayout({ staticIds: [], overflowIds: [], people: [ { id: 2, name: "Bob" } ] })
  assert.equal(joined.hasAny, true)
  assert.deepEqual(joined.extraPeople.map((p) => p.id), [ 2 ])
})

test("audienceAriaLabel returns the base label when nobody is here and appends who is here otherwise", () => {
  assert.equal(
    audienceAriaLabel({ baseLabel: "Shared with 2 others", presentNames: [] }),
    "Shared with 2 others"
  )
  assert.equal(
    audienceAriaLabel({ baseLabel: "Shared with 2 others", hereLabel: "Others here now", presentNames: [ "Alice" ] }),
    "Shared with 2 others. Others here now: Alice"
  )
  assert.equal(
    audienceAriaLabel({
      baseLabel: "Shared with 5 others",
      hereLabel: "Others here now",
      presentNames: [ "Alice", "Bob" ],
      separator: ", "
    }),
    "Shared with 5 others. Others here now: Alice, Bob"
  )
  assert.equal(
    audienceAriaLabel({
      baseLabel: "اشتراک‌گذاری‌شده با ۲ نفر دیگر",
      hereLabel: "دیگرانی که اکنون اینجا هستند",
      presentNames: [ "سارا", "علی" ],
      separator: "، "
    }),
    "اشتراک‌گذاری‌شده با ۲ نفر دیگر. دیگرانی که اکنون اینجا هستند: سارا، علی"
  )
  assert.equal(
    audienceAriaLabel({ baseLabel: "", hereLabel: "Others here now", presentNames: [ "Alice" ] }),
    "Others here now: Alice"
  )
})
