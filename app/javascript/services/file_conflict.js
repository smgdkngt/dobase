/**
 * @param {string[]} incomingNames
 * @param {string[]} existingNames
 * @returns {string[]}
 */
export function findDuplicateNames(incomingNames, existingNames) {
  const existing = new Set(existingNames)
  /** @type {Set<string>} */
  const seen = new Set()
  /** @type {string[]} */
  const duplicates = []

  for (const name of incomingNames) {
    if (existing.has(name) && !seen.has(name)) {
      seen.add(name)
      duplicates.push(name)
    }
  }

  return duplicates
}

/**
 * @param {string[]} names
 * @param {number} [maxShown]
 * @returns {string}
 */
export function formatDuplicateNames(names, maxShown = 3) {
  if (names.length <= maxShown) return names.join(", ")

  return `${names.slice(0, maxShown).join(", ")} (+${names.length - maxShown})`
}
