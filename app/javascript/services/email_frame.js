// Pure height calculation for sandboxed HTML email iframes (email_frame_controller.js).
//
// `documentElement.scrollHeight` is clamped to at least the iframe's own viewport height,
// so using it creates a one-way ratchet: an iframe that was ever tall (narrow initial
// layout, expanded quote later collapsed, widened window/tile) can never shrink back.
// Measuring the document's content boxes while `html` and `body` use `height: auto;
// min-height: 0` lets the iframe both grow and shrink to match the email's real content.

/**
 * Computes the pixel height an email iframe needs for its content plus any non-overlay
 * horizontal scrollbar.
 *
 * @param {object} metrics
 * @param {number} metrics.rootHeight `documentElement.getBoundingClientRect().height`
 * @param {number} metrics.bodyRectHeight `body.getBoundingClientRect().height`
 * @param {number} metrics.bodyScrollHeight `body.scrollHeight`
 * @param {number} [metrics.bodyMarginTop]
 * @param {number} [metrics.bodyMarginBottom]
 * @param {number} [metrics.bodyBorderTop]
 * @param {number} [metrics.bodyBorderBottom]
 * @param {number} [metrics.innerHeight] `defaultView.innerHeight`
 * @param {number} [metrics.clientHeight] `documentElement.clientHeight`
 * @returns {number}
 */
export function frameContentHeight({
  rootHeight,
  bodyRectHeight,
  bodyScrollHeight,
  bodyMarginTop = 0,
  bodyMarginBottom = 0,
  bodyBorderTop = 0,
  bodyBorderBottom = 0,
  innerHeight = 0,
  clientHeight = 0
}) {
  const safeRoot = Number.isFinite(rootHeight) ? Math.max(0, rootHeight) : 0
  const safeBodyRect = Number.isFinite(bodyRectHeight) ? Math.max(0, bodyRectHeight) : 0
  const safeBodyScroll = Number.isFinite(bodyScrollHeight) ? Math.max(0, bodyScrollHeight) : 0
  const margins = Math.max(0, bodyMarginTop || 0) + Math.max(0, bodyMarginBottom || 0)
  const borders = Math.max(0, bodyBorderTop || 0) + Math.max(0, bodyBorderBottom || 0)

  const bodyBox = Math.max(safeBodyRect, safeBodyScroll + borders)
  const content = Math.max(safeRoot, bodyBox + margins)
  if (!(content > 0)) return 0

  const horizontalScrollbar = Math.max(0, (innerHeight || 0) - (clientHeight || 0))
  return Math.ceil(content + horizontalScrollbar)
}

/**
 * Returns the next height to apply, or `null` when the iframe already has that height
 * (or the measurement is empty) so ResizeObserver callbacks never oscillate.
 *
 * @param {number | null} currentHeight
 * @param {number} measuredHeight
 * @returns {number | null}
 */
export function nextFrameHeight(currentHeight, measuredHeight) {
  if (!(measuredHeight > 0)) return null
  if (currentHeight === measuredHeight) return null
  return measuredHeight
}
