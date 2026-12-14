// Pure rules for the narrow-layout internal notes sheet (mail_notes_sheet_controller.js).
// On wide screens the same <aside popover="auto"> is rendered inline as a side panel
// (or collapsible top drawer in a wide board panel); only in the narrow layout does it
// open in the top layer as a bottom sheet.

/** Cap the sheet at 85% of the visible viewport height */
export const SHEET_MAX_HEIGHT_RATIO = 0.85

/** Floor so a very small viewport above a keyboard still leaves room for the input */
export const SHEET_MIN_MAX_HEIGHT = 200

/**
 * Whether the notes aside is acting as a bottom sheet (narrow viewport or narrow tile)
 * rather than an inline wide panel/drawer, read from the element's computed CSS `position`
 * so `@variant narrow` in CSS stays the single source of truth.
 *
 * @param {string | null | undefined} position computed `position` of the notes aside
 * @returns {boolean}
 */
export function isSheetMode(position) {
  return position === "fixed"
}

/**
 * Whether the sheet should open programmatically (e.g. after a `?notes=open` redirect).
 *
 * @param {object} state
 * @param {boolean} state.wantsOpen server rendered `notes=open`
 * @param {boolean} state.sheetMode currently in narrow sheet mode
 * @param {boolean} state.isPopoverOpen already `:popover-open`
 * @param {boolean} [state.dismissed] user closed it manually on this page
 * @returns {boolean}
 */
export function shouldAutoOpen({ wantsOpen, sheetMode, isPopoverOpen, dismissed = false }) {
  return Boolean(wantsOpen && sheetMode && !isPopoverOpen && !dismissed)
}

/**
 * Whether an open popover sheet must be closed because the viewport or tile widened
 * back into the wide layout.
 *
 * @param {object} state
 * @param {boolean} state.sheetMode
 * @param {boolean} state.isPopoverOpen
 * @returns {boolean}
 */
export function shouldCloseOnResize({ sheetMode, isPopoverOpen }) {
  return Boolean(!sheetMode && isPopoverOpen)
}

/**
 * Computes bottom offset and max-height for the fixed sheet when a mobile virtual
 * keyboard shrinks `visualViewport` without shrinking the layout viewport (iOS Safari).
 *
 * @param {object} metrics
 * @param {number} metrics.layoutHeight `window.innerHeight`
 * @param {number} metrics.viewportHeight `visualViewport.height`
 * @param {number} [metrics.viewportOffsetTop] `visualViewport.offsetTop`
 * @param {number} [metrics.maxRatio]
 * @returns {{ bottom: number, maxHeight: number | null }}
 */
export function sheetViewportMetrics({
  layoutHeight,
  viewportHeight,
  viewportOffsetTop = 0,
  maxRatio = SHEET_MAX_HEIGHT_RATIO
}) {
  if (!(layoutHeight > 0) || !(viewportHeight > 0)) return { bottom: 0, maxHeight: null }

  const keyboard = Math.max(0, Math.round(layoutHeight - (viewportHeight + viewportOffsetTop)))
  if (keyboard <= 0) return { bottom: 0, maxHeight: null }

  const maxHeight = Math.max(SHEET_MIN_MAX_HEIGHT, Math.floor(viewportHeight * maxRatio))
  return { bottom: keyboard, maxHeight }
}

/**
 * Whether closing the sheet should move focus back to the toolbar button that opens it.
 *
 * @param {object} state
 * @param {boolean} state.wasFocusedInside focus was inside the sheet just before closing
 * @param {boolean} state.activeIsBodyOrNone focus fell back to body/nothing after closing
 * @param {boolean} [state.closingForResize] closed automatically while widening to desktop
 * @param {boolean} [state.closingForModal] closed automatically because a modal dialog opened
 * @returns {boolean}
 */
export function shouldRestoreFocus({
  wasFocusedInside,
  activeIsBodyOrNone,
  closingForResize = false,
  closingForModal = false
}) {
  if (closingForResize || closingForModal) return false
  return Boolean(wasFocusedInside || activeIsBodyOrNone)
}
