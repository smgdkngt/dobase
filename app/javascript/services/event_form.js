const DEFAULT_TIMED_MINUTES = 60
const DEFAULT_START_CLOCK = "09:00"
const DEFAULT_END_CLOCK = "10:00"

/**
 * @param {string} value
 * @returns {Date | null}
 */
export function parseDate(value) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value || "").trim())
  if (!match) return null

  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  const date = new Date(year, month - 1, day, 0, 0, 0, 0)
  if (date.getFullYear() !== year || date.getMonth() !== month - 1 || date.getDate() !== day) return null
  return date
}

/**
 * @param {string} value
 * @returns {Date | null}
 */
export function parseDateTime(value) {
  const match = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(String(value || "").trim())
  if (!match) return null

  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  const hour = Number(match[4])
  const minute = Number(match[5])
  const date = new Date(year, month - 1, day, hour, minute, 0, 0)
  if (date.getFullYear() !== year || date.getMonth() !== month - 1 || date.getDate() !== day) return null
  return date
}

/**
 * @param {Date} date
 * @returns {string}
 */
export function formatDate(date) {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, "0")
  const day = String(date.getDate()).padStart(2, "0")
  return `${year}-${month}-${day}`
}

/**
 * @param {Date} date
 * @returns {string}
 */
export function formatDateTime(date) {
  const hours = String(date.getHours()).padStart(2, "0")
  const minutes = String(date.getMinutes()).padStart(2, "0")
  return `${formatDate(date)}T${hours}:${minutes}`
}

/**
 * @param {string} startValue
 * @param {string} endValue
 * @returns {number | null}
 */
export function durationMinutes(startValue, endValue) {
  const start = parseDateTime(startValue)
  const end = parseDateTime(endValue)
  if (!start || !end) return null

  const minutes = Math.round((end.getTime() - start.getTime()) / 60_000)
  return minutes >= 0 ? minutes : null
}

/**
 * @param {string} startValue
 * @param {string} endValue
 * @returns {number | null}
 */
export function durationDays(startValue, endValue) {
  const start = parseDate(startValue)
  const end = parseDate(endValue)
  if (!start || !end) return null

  const utcStart = Date.UTC(start.getFullYear(), start.getMonth(), start.getDate())
  const utcEnd = Date.UTC(end.getFullYear(), end.getMonth(), end.getDate())
  const days = Math.round((utcEnd - utcStart) / 86_400_000)
  return days >= 0 ? days : null
}

/**
 * @param {string} newStartValue
 * @param {number | null} minutes
 * @returns {string | null}
 */
export function shiftEndTime(newStartValue, minutes) {
  const start = parseDateTime(newStartValue)
  if (!start) return null

  const span = typeof minutes === "number" && minutes >= 0 ? minutes : DEFAULT_TIMED_MINUTES
  return formatDateTime(new Date(start.getTime() + span * 60_000))
}

/**
 * @param {string} newStartValue
 * @param {number | null} days
 * @returns {string | null}
 */
export function shiftEndDate(newStartValue, days) {
  const start = parseDate(newStartValue)
  if (!start) return null

  const span = typeof days === "number" && days >= 0 ? days : 0
  const end = new Date(start.getFullYear(), start.getMonth(), start.getDate() + span)
  return formatDate(end)
}

/**
 * @param {string} value
 * @returns {string | null}
 */
export function clockOf(value) {
  const match = /T(\d{2}:\d{2})/.exec(String(value || ""))
  return match ? match[1] : null
}

/**
 * @param {string} startValue
 * @param {string} endValue
 * @returns {{ start: string, end: string, startClock: string, endClock: string }}
 */
export function toAllDayValues(startValue, endValue) {
  const startDate = String(startValue || "").split("T")[0]
  const rawEndDate = String(endValue || "").split("T")[0]
  const endDate = rawEndDate && rawEndDate >= startDate ? rawEndDate : startDate

  return {
    start: startDate,
    end: endDate,
    startClock: clockOf(startValue) || DEFAULT_START_CLOCK,
    endClock: clockOf(endValue) || DEFAULT_END_CLOCK
  }
}

/**
 * @param {string} startDate
 * @param {string} endDate
 * @param {string} [startClock]
 * @param {string} [endClock]
 * @returns {{ start: string, end: string }}
 */
export function toTimedValues(startDate, endDate, startClock = DEFAULT_START_CLOCK, endClock = DEFAULT_END_CLOCK) {
  const safeStartDate = String(startDate || "").split("T")[0]
  const safeEndDate = String(endDate || "").split("T")[0] || safeStartDate
  const start = `${safeStartDate}T${startClock || DEFAULT_START_CLOCK}`
  let end = `${safeEndDate}T${endClock || DEFAULT_END_CLOCK}`

  const startParsed = parseDateTime(start)
  const endParsed = parseDateTime(end)
  if (startParsed && (!endParsed || endParsed <= startParsed)) {
    end = formatDateTime(new Date(startParsed.getTime() + DEFAULT_TIMED_MINUTES * 60_000))
  }

  return { start, end }
}

/**
 * @param {Date} now
 * @param {string | undefined} timeZone
 * @returns {{ year: number, month: number, day: number, hour: number, minute: number }}
 */
function zonedParts(now, timeZone) {
  let format
  const options = /** @type {Intl.DateTimeFormatOptions} */ ({
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23"
  })
  try {
    format = new Intl.DateTimeFormat("en-GB", timeZone ? { ...options, timeZone } : options)
  } catch {
    format = new Intl.DateTimeFormat("en-GB", options)
  }

  const parts = Object.fromEntries(format.formatToParts(now).map(part => [part.type, part.value]))
  return {
    year: Number(parts.year),
    month: Number(parts.month),
    day: Number(parts.day),
    hour: Number(parts.hour) % 24,
    minute: Number(parts.minute)
  }
}

/**
 * @param {Date} now
 * @param {string | undefined} timeZone
 * @returns {string}
 */
export function todayInTimeZone(now, timeZone) {
  const { year, month, day } = zonedParts(now, timeZone)
  return `${String(year).padStart(4, "0")}-${String(month).padStart(2, "0")}-${String(day).padStart(2, "0")}`
}

/**
 * @param {Date} now
 * @param {string | undefined} timeZone
 * @returns {{ start: string, end: string }}
 */
export function nextHourRange(now, timeZone) {
  const { year, month, day, hour } = zonedParts(now, timeZone)
  const start = new Date(year, month - 1, day, hour + 1, 0, 0, 0)
  const end = new Date(year, month - 1, day, hour + 2, 0, 0, 0)
  return { start: formatDateTime(start), end: formatDateTime(end) }
}
