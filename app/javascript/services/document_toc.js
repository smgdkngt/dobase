/**
 * @typedef {{ level: number, text: string }} HeadingInput
 * @typedef {{ index: number, level: number, depth: number, text: string, id: string }} TocEntry
 */

export const MIN_HEADINGS = 2

/**
 * @param {string} text
 * @returns {string}
 */
export function slugifyHeading(text) {
  return String(text || "")
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, "-")
    .replace(/^-+|-+$/g, "")
}

/**
 * @param {HeadingInput[]} headings
 * @returns {TocEntry[]}
 */
export function buildToc(headings) {
  /** @type {Array<{ index: number, level: number, text: string }>} */
  const cleaned = []
  headings.forEach((heading, index) => {
    const text = String(heading.text || "").replace(/\s+/g, " ").trim()
    const level = Number(heading.level)
    if (!text || !(level >= 1 && level <= 6)) return
    cleaned.push({ index, level, text })
  })

  if (cleaned.length < MIN_HEADINGS) return []

  const minLevel = Math.min(...cleaned.map((entry) => entry.level))
  /** @type {Map<string, number>} */
  const counts = new Map()

  return cleaned.map((entry, position) => {
    const base = slugifyHeading(entry.text) || `section-${position + 1}`
    const seen = counts.get(base) || 0
    counts.set(base, seen + 1)
    const id = seen === 0 ? base : `${base}-${seen + 1}`
    const depth = Math.min(entry.level - minLevel, 3)

    return {
      index: entry.index,
      level: entry.level,
      depth,
      text: entry.text,
      id
    }
  })
}

/**
 * @param {number[]} offsets
 * @param {number} [threshold]
 * @returns {number}
 */
export function activeHeadingIndex(offsets, threshold = 96) {
  if (offsets.length === 0) return -1

  let active = 0
  for (let i = 0; i < offsets.length; i++) {
    if (offsets[i] <= threshold) {
      active = i
    } else {
      break
    }
  }
  return active
}
