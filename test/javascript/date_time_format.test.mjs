import { test } from "node:test"
import assert from "node:assert/strict"
import { formatTime, formatDay, hourCycle } from "services/date_time_format"

const evening = new Date("2026-12-08T19:46:00Z")
const morning = new Date("2026-09-08T07:05:00Z")

test("the 24-hour clock writes 19:46 in an English page", () => {
  assert.equal(formatTime(evening, { timeZone: "UTC", locales: "en-US", formats: { clock: "24" } }), "19:46")
  assert.equal(formatTime(morning, { timeZone: "UTC", locales: "en-US", formats: { clock: "24" } }), "07:05")
})

test("the 12-hour clock writes 7:46 PM, with an ordinary space, and 7:46 without its period", () => {
  assert.equal(formatTime(evening, { timeZone: "UTC", locales: "en-US", formats: { clock: "12" } }), "7:46 PM")
  assert.equal(formatTime(evening, { timeZone: "UTC", locales: "en-US", formats: { clock: "12" }, period: false }), "7:46")
})

test("without a clock the language's own is kept", () => {
  assert.equal(formatTime(evening, { timeZone: "UTC", locales: "nl", formats: {} }), "19:46")
  assert.deepEqual(hourCycle({}), {})
})

test("a chosen clock holds in another language too", () => {
  assert.equal(formatTime(evening, { timeZone: "UTC", locales: "de", formats: { clock: "24" } }), "19:46")
  assert.match(formatTime(evening, { timeZone: "UTC", locales: "nl", formats: { clock: "12" } }), /^7:46 /)
})

test("an English day goes before or after its month, with the server's month names", () => {
  const english = { timeZone: "UTC", locales: "en-US", language: "en" }

  assert.equal(formatDay(evening, { ...english, formats: { date_order: "day_month" } }), "8 Dec")
  assert.equal(formatDay(evening, { ...english, formats: { date_order: "day_month" }, year: true }), "8 Dec 2026")
  assert.equal(formatDay(morning, { ...english, formats: { date_order: "day_month" }, year: true }), "8 Sep 2026")
  assert.equal(formatDay(evening, { ...english, formats: { date_order: "month_day" } }), "Dec 8")
  assert.equal(formatDay(evening, { ...english, formats: { date_order: "month_day" }, year: true }), "Dec 8, 2026")
})

test("another language keeps its own order", () => {
  assert.equal(formatDay(evening, { timeZone: "UTC", locales: "de", language: "de", formats: { date_order: "month_day" } }), "8. Dez.")
})
