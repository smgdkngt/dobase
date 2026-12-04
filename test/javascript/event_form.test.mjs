import test from "node:test"
import assert from "node:assert/strict"
import {
  clockOf,
  durationDays,
  durationMinutes,
  nextHourRange,
  parseDate,
  parseDateTime,
  shiftEndDate,
  shiftEndTime,
  toAllDayValues,
  toTimedValues,
  todayInTimeZone
} from "services/event_form"

test("durationMinutes and shiftEndTime keep the event length when start moves", () => {
  assert.equal(durationMinutes("2030-01-08T10:00", "2030-01-08T11:30"), 90)
  assert.equal(durationMinutes("2030-01-08T11:00", "2030-01-08T10:00"), null)
  assert.equal(shiftEndTime("2030-01-08T14:00", 90), "2030-01-08T15:30")
  assert.equal(shiftEndTime("2030-01-31T23:30", 60), "2030-02-01T00:30")
  assert.equal(shiftEndTime("2030-01-08T14:00", null), "2030-01-08T15:00")
})

test("durationDays and shiftEndDate keep multi-day span when start moves", () => {
  assert.equal(durationDays("2030-01-08", "2030-01-08"), 0)
  assert.equal(durationDays("2030-01-08", "2030-01-10"), 2)
  assert.equal(durationDays("2030-01-10", "2030-01-08"), null)
  assert.equal(shiftEndDate("2030-01-30", 2), "2030-02-01")
  assert.equal(shiftEndDate("2030-01-15", 0), "2030-01-15")
})

test("toAllDayValues and toTimedValues convert cleanly and preserve clock times", () => {
  const allDay = toAllDayValues("2030-01-08T14:30", "2030-01-09T16:00")
  assert.deepEqual(allDay, {
    start: "2030-01-08",
    end: "2030-01-09",
    startClock: "14:30",
    endClock: "16:00"
  })

  assert.deepEqual(
    toAllDayValues("2030-01-10T14:00", "2030-01-08T15:00"),
    { start: "2030-01-10", end: "2030-01-10", startClock: "14:00", endClock: "15:00" }
  )

  assert.deepEqual(
    toTimedValues("2030-01-08", "2030-01-09", "14:30", "16:00"),
    { start: "2030-01-08T14:30", end: "2030-01-09T16:00" }
  )

  assert.deepEqual(
    toTimedValues("2030-01-08", "2030-01-08", "16:00", "14:00"),
    { start: "2030-01-08T16:00", end: "2030-01-08T17:00" }
  )
})

test("parseDate, parseDateTime, and clockOf reject invalid inputs", () => {
  assert.equal(parseDate("2030-02-30"), null)
  assert.equal(parseDateTime("not-a-date"), null)
  assert.equal(clockOf("2030-01-08T09:15:00"), "09:15")
  assert.equal(clockOf("2030-01-08"), null)
})

test("todayInTimeZone and nextHourRange follow the given time zone and roll over midnight", () => {
  const utcLate = new Date("2030-01-09T02:20:00Z")
  assert.equal(todayInTimeZone(utcLate, "America/New_York"), "2030-01-08")
  assert.equal(todayInTimeZone(utcLate, "Europe/Amsterdam"), "2030-01-09")

  assert.deepEqual(
    nextHourRange(new Date("2030-01-08T13:45:00Z"), "Europe/Amsterdam"),
    { start: "2030-01-08T15:00", end: "2030-01-08T16:00" }
  )

  assert.deepEqual(
    nextHourRange(new Date("2030-01-31T22:15:00Z"), "Europe/Amsterdam"),
    { start: "2030-02-01T00:00", end: "2030-02-01T01:00" }
  )
})
