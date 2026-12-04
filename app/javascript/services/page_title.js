const COUNT_PREFIX = /^\(\d+\+?\)\s+/

/** @type {number} */
let currentCount = 0

/**
 * @param {string} title
 * @param {number} count
 * @returns {string}
 */
export function formatTitleWithCount(title, count) {
  const base = String(title || "").replace(COUNT_PREFIX, "")
  const n = Number.isFinite(count) ? Math.max(0, Math.floor(count)) : 0
  if (n <= 0) return base

  const label = n > 99 ? "99+" : String(n)
  return base ? `(${label}) ${base}` : `(${label})`
}

/**
 * @param {number} count
 */
export function setTitleCount(count) {
  currentCount = Number.isFinite(count) ? Math.max(0, Math.floor(count)) : 0
  if (typeof document !== "undefined") {
    document.title = formatTitleWithCount(document.title, currentCount)
  }
}

/**
 * @param {string} baseTitle
 */
export function setPageTitle(baseTitle) {
  if (typeof document !== "undefined") {
    document.title = formatTitleWithCount(baseTitle, currentCount)
  }
}

export function resetTitleCount() {
  currentCount = 0
}
