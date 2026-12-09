import { locale, intlLocale } from "services/i18n"

/** @typedef {{ clock?: string, date_order?: string }} Formats */

/** @type {Record<string, Record<string, string>>} */
const ORDER_LOCALES = {
  en: { day_month: "en-GB", month_day: "en-US" }
}

/** @returns {Formats} */
export function pageFormats() {
  const meta = typeof document === "undefined" ? null : document.querySelector('meta[name="date-time-format"]')
  try {
    return meta ? JSON.parse(meta.getAttribute("content") || "{}") : {}
  } catch {
    return {}
  }
}

/** @param {string | undefined} language */
export function rememberBrowserLocale(language = typeof navigator === "undefined" ? undefined : navigator.language) {
  if (!language || typeof document === "undefined") return
  const value = encodeURIComponent(language)
  if (document.cookie.match(/(?:^|; )browser_locale=([^;]*)/)?.[1] === value) return
  document.cookie = `browser_locale=${value}; path=/; max-age=31536000; samesite=lax`
}

/**
 * @param {Formats} formats
 * @returns {Intl.DateTimeFormatOptions}
 */
export function hourCycle(formats) {
  if (formats.clock === "24") return { hourCycle: "h23" }
  if (formats.clock === "12") return { hourCycle: "h12" }
  return {}
}

/**
 * @param {string} locales
 * @param {Intl.DateTimeFormatOptions} options
 * @param {string | undefined} timeZone
 */
function formatter(locales, options, timeZone) {
  try {
    return new Intl.DateTimeFormat(locales, timeZone ? { ...options, timeZone } : options)
  } catch {
    return new Intl.DateTimeFormat(locales, options)
  }
}

/**
 * "19:46" or "7:46 PM", by the clock the page says
 * @param {Date} date
 * @param {{ timeZone?: string, period?: boolean, formats?: Formats, locales?: string }} [options]
 * @returns {string}
 */
export function formatTime(date, { timeZone, period = true, formats = pageFormats(), locales = intlLocale() } = {}) {
  const parts = formatter(locales, { hour: "numeric", minute: "2-digit", ...hourCycle(formats) }, timeZone).formatToParts(date)
  return parts
    .filter(part => period || !["dayPeriod", "literal"].includes(part.type) || part.value === ":")
    .map(part => part.value)
    .join("")
    .trim()
    .replace(/\s/g, " ")
}

/**
 * "8 Dec" or "Dec 8", with the year when asked: by the order the page says
 * @param {Date} date
 * @param {{ timeZone?: string, year?: boolean, formats?: Formats, locales?: string, language?: string }} [options]
 * @returns {string}
 */
export function formatDay(date, { timeZone, year = false, formats = pageFormats(), locales = intlLocale(), language = locale() } = {}) {
  /** @type {Intl.DateTimeFormatOptions} */
  const options = { month: "short", day: "numeric", ...(year ? { year: "numeric" } : {}) }
  const ordered = formats.date_order ? ORDER_LOCALES[language]?.[formats.date_order] : undefined
  if (!ordered) return formatter(locales, options, timeZone).format(date)

  const month = formatter(locales, { month: "short" }, timeZone).format(date)
  return formatter(ordered, options, timeZone).formatToParts(date)
    .map(part => part.type === "month" ? month : part.value)
    .join("")
}
