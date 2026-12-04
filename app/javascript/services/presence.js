// Tells the tool's presence controller what this page has open, so everyone
// else in the same tool sees a ring on it. A context is a type and an id, like
// "card:12"; nothing, or null, means "just here, nothing open".
//
// The last one is kept here as well: a page that opens straight onto a card
// (a notification link, ?card=12) says so while the presence controller may
// still be connecting, and the controller reads it as it comes up.
let lastReported = { context: "", at: 0 }

/** @param {string | null | undefined} context */
export function reportPresence(context) {
  lastReported = { context: context || "", at: Date.now() }
  window.dispatchEvent(new CustomEvent("presence:context", { detail: { context: lastReported.context } }))
}

// What this page said it had open, if it said so just now. Older than that and
// it belongs to a page that has since been left.
/** @param {number} [withinMs] */
export function recentlyReportedContext(withinMs = 5000) {
  return Date.now() - lastReported.at < withinMs ? lastReported.context : ""
}

/**
 * Parses a comma-separated list of user ids from data-presence-user-ids.
 * @param {string | null | undefined} value
 * @returns {number[]}
 */
export function parseUserIds(value) {
  if (!value) return []
  return value
    .split(",")
    .map((part) => Number(part.trim()))
    .filter((id) => Number.isFinite(id) && id > 0)
}

/**
 * Computes which present users need dynamic faces and how many absent members
 * remain in the "+N" overflow chip, so a present overflow member is never
 * counted both as a dynamic face and inside "+N".
 *
 * @template {{ id: number, name: string }} T
 * @param {{ staticIds: Iterable<number>, overflowIds: Iterable<number>, people: Iterable<T> }} options
 * @returns {{ extraPeople: T[], overflowRemaining: number, presentIds: Set<number>, presentNames: string[], hasAny: boolean }}
 */
export function facepileLayout({ staticIds, overflowIds, people }) {
  const staticSet = new Set(staticIds)
  /** @type {Map<number, T>} */
  const byId = new Map()
  for (const person of people) {
    byId.set(person.id, person)
  }

  const presentList = Array.from(byId.values()).sort((a, b) => a.name.localeCompare(b.name))
  const presentIds = new Set(presentList.map((person) => person.id))
  const extraPeople = presentList.filter((person) => !staticSet.has(person.id))
  const overflowRemaining = Array.from(overflowIds).filter((id) => !presentIds.has(id)).length
  const presentNames = presentList.map((person) => person.name)
  const hasAny = staticSet.size > 0 || extraPeople.length > 0 || overflowRemaining > 0

  return { extraPeople, overflowRemaining, presentIds, presentNames, hasAny }
}

/**
 * Builds the accessible label for the topbar audience button, combining its
 * static audience summary with whoever is currently present in the tool.
 *
 * @param {{ baseLabel?: string, hereLabel?: string, presentNames: string[], separator?: string }} options
 * @returns {string}
 */
export function audienceAriaLabel({ baseLabel = "", hereLabel = "Others here now", presentNames, separator = ", " }) {
  if (presentNames.length === 0) return baseLabel

  const here = `${hereLabel}: ${presentNames.join(separator)}`
  return baseLabel ? `${baseLabel}. ${here}` : here
}
