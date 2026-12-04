/**
 * @typedef {{ raw: string, start: number, end: number, quoted: boolean }} Token
 * @typedef {{ value: string, caret: number, submit: boolean }} OperatorEdit
 */

/**
 * @param {string} query
 * @returns {Token[]}
 */
function tokenize(query) {
  /** @type {Token[]} */
  const tokens = []
  const pattern = /([a-zA-Z]+:(?:"[^"]*"|\S*)|"[^"]*"|\S+)/g
  let match
  while ((match = pattern.exec(query)) !== null) {
    const raw = match[0]
    tokens.push({
      raw,
      start: match.index,
      end: match.index + raw.length,
      quoted: raw.startsWith('"')
    })
  }
  return tokens
}

/**
 * @param {string} query
 * @param {string} operator
 * @returns {boolean}
 */
export function hasOperator(query, operator) {
  const lower = operator.toLowerCase()
  const tokens = tokenize(query)
  if (lower.endsWith(":")) {
    return tokens.some((token) => !token.quoted && token.raw.toLowerCase().startsWith(lower) && token.raw.length > lower.length)
  }
  return tokens.some((token) => !token.quoted && token.raw.toLowerCase() === lower)
}

/**
 * @param {string} query
 * @param {string} operator
 * @returns {OperatorEdit}
 */
export function toggleOperator(query, operator) {
  const lower = operator.toLowerCase()
  const tokens = tokenize(query)
  const remaining = tokens.filter((token) => token.quoted || token.raw.toLowerCase() !== lower)

  if (remaining.length !== tokens.length) {
    const value = remaining.map((token) => token.raw).join(" ")
    return { value, caret: value.length, submit: true }
  }

  const trimmed = query.trim()
  const value = trimmed ? `${trimmed} ${operator}` : operator
  return { value, caret: value.length, submit: true }
}

/**
 * @param {string} query
 * @param {string} prefix
 * @returns {OperatorEdit}
 */
export function insertOperator(query, prefix) {
  const lower = prefix.toLowerCase()
  const bare = tokenize(query).find((token) => !token.quoted && token.raw.toLowerCase() === lower)
  if (bare) {
    return { value: query, caret: bare.end, submit: false }
  }

  const needsSpace = query.length > 0 && !/\s$/.test(query)
  const value = `${query}${needsSpace ? " " : ""}${prefix}`
  return { value, caret: value.length, submit: false }
}
