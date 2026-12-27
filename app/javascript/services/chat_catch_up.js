// What a chat's page has to do to its messages to show them as they are now, after the
// line was down: messages came, changed and went, and that was said to nobody here.
// The page has what it shows, the server says what it would draw (messages, the days
// between them, the New line), and only what differs is touched: whatever someone has
// open in a message that is still the same stays.

/**
 * A part of the list. Two with the same key are the same message or day, and drawn the
 * same when their versions are.
 * @typedef {{ key: string, version: string }} Part
 */

/**
 * @typedef {object} Steps
 * @property {string[]} remove
 * @property {string[]} replace
 * @property {{ key: string, before: string | null }[]} insert to be done in this order:
 *   what one goes before is in the list by then. Null is the end of the list.
 */

/**
 * @param {Part[]} shown what is on the page, in its order
 * @param {Part[]} now what the server has, in its order
 * @param {{ insert?: boolean }} [options] insert: false for a page that ends before the
 *   newest message, where what is missing isn't the page's to show
 * @returns {Steps}
 */
export function catchUpSteps(shown, now, { insert = true } = {}) {
  const places = new Map(shown.map((part, index) => [ part.key, { index, version: part.version } ]))
  const current = new Set(now.map((part) => part.key))
  /** @type {Steps} */
  const steps = { remove: shown.filter((part) => !current.has(part.key)).map((part) => part.key), replace: [], insert: [] }
  const missing = new Set()

  let last = -1
  now.forEach(({ key, version }) => {
    const place = places.get(key)
    if (!place) {
      missing.add(key)
    } else if (insert && place.index < last) {
      // It arrived before one that was sent earlier: taken out, and put where it belongs
      steps.remove.push(key)
      missing.add(key)
    } else {
      last = place.index
      if (place.version !== version) steps.replace.push(key)
    }
  })

  if (insert) {
    for (let index = now.length - 1; index >= 0; index--) {
      if (missing.has(now[index].key)) steps.insert.push({ key: now[index].key, before: now[index + 1]?.key ?? null })
    }
  }
  return steps
}

/**
 * Everything from a moment on, asked for a page at a time. Every page opens with the
 * message the one before it ended with, drawn as the first of a page; the first drawing
 * of anything is the one that counts.
 * @template T
 * @param {(from: string) => Promise<{ parts: T[], next: string | null }>} ask next is
 *   where the page after this one starts, null when there is none
 * @param {string} from
 * @param {object} options
 * @param {(part: T) => string} options.key
 * @param {(next: string) => boolean} [options.enough] whether what starts there isn't needed
 * @returns {Promise<Map<string, T>>}
 */
export async function everythingFrom(ask, from, { key, enough = () => false }) {
  /** @type {Map<string, T>} */
  const parts = new Map()
  /** @type {string | null} */
  let next = from

  while (next !== null) {
    const page = await ask(next)
    const before = parts.size
    page.parts.forEach((part) => { if (!parts.has(key(part))) parts.set(key(part), part) })
    // (a page that brings nothing new would be asked for for ever)
    next = parts.size > before && page.next !== null && !enough(page.next) ? page.next : null
  }
  return parts
}
