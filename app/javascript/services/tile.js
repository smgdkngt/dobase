// The page a view is on is a document of its own, or a tile in the workspace's own
// page: a <turbo-frame> (services/tool_frame.js#pageFrame). A view
// that draws its page again, or reads its address, asks here, and gets the tile's
// when it is in one.

/**
 * @param {Element} element
 * @returns {HTMLElement | null}
 */
export function tileOf(element) {
  return element.closest("turbo-frame.tile-frame")
}

/**
 * @param {Element} element
 * @returns {URL}
 */
export function pageAddress(element) {
  return new URL(tileOf(element)?.getAttribute("src") || window.location.href, window.location.origin)
}

/**
 * Goes on to another page of the same tool (a folder, a file): in the tile when the
 * view is one, as a visit of the window otherwise
 * @param {Element} element
 * @param {string} url
 */
export function openPage(element, url) {
  const tile = tileOf(element)
  if (!tile) return void Turbo.visit(url)

  const to = new URL(url, window.location.origin)
  tile.setAttribute("src", to.pathname + to.search)
}

/**
 * Takes a parameter out of the page's address without loading anything: something
 * that was for the first drawing only (a chat's ?message=, which opened it at that
 * message), and that would otherwise come back with every opening of the tile, in
 * every browser (the tile's address is kept: WorkspaceLayout)
 * @param {Element} element
 * @param {string} name
 */
export function forgetInAddress(element, name) {
  const address = pageAddress(element)
  if (!address.searchParams.has(name)) return

  address.searchParams.delete(name)
  const path = address.pathname + address.search + address.hash
  const tile = tileOf(element)
  if (tile) {
    // As Turbo does for a frame that went on (tile_frame_controller.js#wentOn): the
    // address changes, nothing is loaded
    const delegate = /** @type {any} */ (tile).delegate
    if (delegate && "sourceURL" in delegate) delegate.sourceURL = path
    tile.dispatchEvent(new CustomEvent("tile:address", { bubbles: true }))
  } else {
    history.replaceState(history.state, "", path)
  }
}

/**
 * How much smaller an element is drawn than it is laid out: a tile in the
 * workspace's page is drawn at seven eighths (workspace.css, --tile-zoom). Where an
 * element is on the screen (getBoundingClientRect) is measured as drawn, how far it
 * is scrolled as laid out, so the one is divided by this before it becomes the other.
 * @param {Element} element
 * @returns {number}
 */
export function zoomOf(element) {
  return /** @type {any} */ (element).currentCSSZoom || 1
}

/**
 * How much smaller than laid out an element is drawn at this moment: its zoom, and
 * whatever it is scaled by on top of that. A tile comes in a little smaller than it
 * ends up (workspace.css, workspace-tile-in), and a page that is there quickly
 * measures while it does: by the zoom alone it would scroll a pixel or two short.
 * @param {Element} element a block, which has a width of its own
 * @returns {number}
 */
export function drawnScale(element) {
  const laidOut = parseFloat(getComputedStyle(element).width)
  return laidOut ? element.getBoundingClientRect().width / laidOut : zoomOf(element)
}

/**
 * A distance to scroll by, brought to a whole pixel of the screen. In a tile nine
 * hours of a week are 472 and a half of them, and the browser draws that on the
 * pixel before or the one after by what was left over in the arithmetic.
 * @param {number} distance as laid out
 * @param {Element} element what is scrolled
 * @returns {number}
 */
export function onWholePixel(distance, element) {
  const zoom = zoomOf(element)
  // (to a sixty-fourth first, which is what a page is laid out in: the rest is noise)
  return Math.floor((Math.round(distance * 64) / 64) * zoom) / zoom
}

/**
 * Loads the page again from nothing: for a page that can't be laid over itself (an
 * editor that has to start again)
 * @param {Element} element
 */
export function reloadPage(element) {
  const tile = /** @type {any} */ (tileOf(element))
  if (!tile) return void Turbo.visit(window.location.href, { action: "replace" })

  tile.replaceChildren()
  tile.reload()
}

/**
 * Goes to another address on the same page (without ?item=12, say), or draws the
 * page again when it is there already
 * @param {Element} element
 * @param {URL | string} [url]
 */
export function visitPage(element, url = pageAddress(element)) {
  const tile = tileOf(element)
  if (!tile) {
    const again = sameAddress(url, window.location)
    if (again) holdStill()
    return void Turbo.visit(url.toString(), again ? { action: "replace", shouldCacheSnapshot: false } : { action: "replace" })
  }

  const to = new URL(url, window.location.origin)
  const path = to.pathname + to.search
  const here = pageAddress(element)
  // (the same address again loads nothing by itself; the frame has it as a path or
  // in full, and a reload is what lays the new page over the old one)
  here.pathname + here.search === path ? /** @type {any} */ (tile).reload() : tile.setAttribute("src", path)
}

/**
 * @param {URL | Location | string} one
 * @param {URL | Location | string} other
 * @returns {boolean}
 */
function sameAddress(one, other) {
  const a = new URL(one.toString(), window.location.origin)
  const b = new URL(other.toString(), window.location.origin)
  return a.pathname + a.search === b.pathname + b.search
}

// A page drawn again where it is (a morph) goes without the view transition a visit
// has: nothing moves, and while a transition runs every tap lands on the transition
// instead of the page (a mail tapped just after another was swiped away was lost).
// Turbo asks the page's head whether it wants one; the page it draws puts the tag back.
function holdStill() {
  const tag = document.head.querySelector('meta[name="view-transition"]')
  if (!tag) return
  tag.remove()
  const putBack = () => { if (!document.head.querySelector('meta[name="view-transition"]')) document.head.append(tag) }
  document.addEventListener("turbo:load", putBack, { once: true })
  document.addEventListener("turbo:fetch-request-error", putBack, { once: true })
}
