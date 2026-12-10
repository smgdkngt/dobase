// Pure helpers for the frameless Find child window: positioning, count text,
// and sender verification. Kept separate from main.js so Node tests can check it.

const FIND_BAR_WIDTH = 340
const FIND_BAR_HEIGHT = 46
const FIND_BAR_MARGIN = 12

// findBarBounds places the Find bar at the top-right of the parent window's
// content area, below the titlebar strip when present.
function findBarBounds(parentBounds, options = {}) {
  const strip = Boolean(options.strip)
  const stripHeight = Number.isFinite(options.stripHeight) ? options.stripHeight : 36
  const margin = Number.isFinite(options.margin) ? options.margin : FIND_BAR_MARGIN
  const targetWidth = Number.isFinite(options.width) ? options.width : FIND_BAR_WIDTH
  const height = Number.isFinite(options.height) ? options.height : FIND_BAR_HEIGHT

  const available = Math.max(0, (parentBounds.width || 0) - margin * 2)
  const width = Math.min(targetWidth, Math.max(200, available))
  const x = (parentBounds.x || 0) + Math.max(margin, (parentBounds.width || 0) - width - margin)
  const y = (parentBounds.y || 0) + (strip ? stripHeight + 8 : 8)

  return {
    x: Math.round(x),
    y: Math.round(y),
    width: Math.round(width),
    height: Math.round(height),
  }
}

// formatFindCount formats Electron's found-in-page match ordinals for display.
function formatFindCount(text, result) {
  if (!text) return ""
  const active = Number(result?.active) || 0
  const matches = Number(result?.matches) || 0
  return `${active} / ${matches}`
}

// sameFileURL says whether candidate is the exact local file URL expected
// (ignoring query or fragment). Used to verify IPC from shell windows.
function sameFileURL(candidate, expected) {
  if (typeof candidate !== "string" || typeof expected !== "string") return false
  try {
    const a = new URL(candidate)
    const b = new URL(expected)
    return a.protocol === "file:" && b.protocol === "file:" && a.origin === b.origin && a.pathname === b.pathname
  } catch {
    return false
  }
}

module.exports = {
  FIND_BAR_WIDTH,
  FIND_BAR_HEIGHT,
  FIND_BAR_MARGIN,
  findBarBounds,
  formatFindCount,
  sameFileURL,
}
