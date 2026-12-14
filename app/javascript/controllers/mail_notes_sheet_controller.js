import { Controller } from "@hotwired/stimulus"
import {
  isSheetMode,
  shouldAutoOpen,
  shouldCloseOnResize,
  sheetViewportMetrics,
  shouldRestoreFocus
} from "services/mail_notes_sheet"
import { tileOf } from "services/tile"

// Manages <aside class="mail-notes-aside" popover="auto"> when it acts as a bottom sheet
// in the narrow layout (phone or narrow workspace tile):
// - Auto-opens on ?notes=open redirects (only in narrow mode, never promoting on wide)
// - Keeps the sheet above a mobile virtual keyboard via visualViewport
// - Moves focus into the sheet on open and returns it to the toolbar button on close
// - Closes cleanly if the window or tile widens back to desktop
export default class extends Controller {
  static targets = ["close"]
  static values = {
    open: Boolean,
    triggerId: String
  }

  connect() {
    this._tile = tileOf(this.element)
    this._dismissed = false
    this._closingForResize = false
    this._wasFocusedInside = false

    this._onBeforeToggle = this._handleBeforeToggle.bind(this)
    this._onToggle = this._handleToggle.bind(this)
    this._onMorph = this._handleMorph.bind(this)
    this._onResize = this._syncMode.bind(this)
    this._onViewportChange = this._syncViewport.bind(this)

    this.element.addEventListener("beforetoggle", this._onBeforeToggle)
    this.element.addEventListener("toggle", this._onToggle)
    document.addEventListener("turbo:morph", this._onMorph)
    window.addEventListener("resize", this._onResize)
    window.visualViewport?.addEventListener("resize", this._onViewportChange)
    window.visualViewport?.addEventListener("scroll", this._onViewportChange)

    if (this._tile) {
      this._tileObserver = new ResizeObserver(this._onResize)
      this._tileObserver.observe(this._tile)
    }

    this._maybeAutoOpen()
    this._syncExpanded(this._isOpen())
  }

  disconnect() {
    this.element.removeEventListener("beforetoggle", this._onBeforeToggle)
    this.element.removeEventListener("toggle", this._onToggle)
    document.removeEventListener("turbo:morph", this._onMorph)
    window.removeEventListener("resize", this._onResize)
    window.visualViewport?.removeEventListener("resize", this._onViewportChange)
    window.visualViewport?.removeEventListener("scroll", this._onViewportChange)
    this._tileObserver?.disconnect()
    this._tileObserver = null
    this._clearViewport()
  }

  openValueChanged(value, previousValue) {
    if (value && previousValue === false) {
      this._dismissed = false
      this._maybeAutoOpen()
    }
  }

  _handleBeforeToggle(event) {
    if (event.newState === "open" && !this._isSheetMode()) {
      event.preventDefault()
      return
    }
    if (event.newState === "closed") {
      this._wasFocusedInside = this.element.contains(document.activeElement)
    }
  }

  _handleToggle(event) {
    if (event.newState === "open") {
      this._dismissed = false
      this._syncExpanded(true)
      this._syncViewport()
      if (!this.element.contains(document.activeElement)) {
        this._focusSheet()
      }
      return
    }

    this._syncExpanded(false)
    this._clearViewport()

    const closingForResize = this._closingForResize
    this._closingForResize = false
    if (!closingForResize) this._dismissed = true

    const active = document.activeElement
    const activeIsBodyOrNone = !active || active === document.body || active === document.documentElement
    if (shouldRestoreFocus({ wasFocusedInside: this._wasFocusedInside, activeIsBodyOrNone, closingForResize })) {
      this._trigger?.focus({ preventScroll: true })
    }
    this._wasFocusedInside = false
  }

  _handleMorph() {
    if (this._isOpen()) {
      this._syncExpanded(true)
      this._syncViewport()
    } else {
      this._maybeAutoOpen()
    }
  }

  _maybeAutoOpen() {
    if (!shouldAutoOpen({
      wantsOpen: this.openValue,
      sheetMode: this._isSheetMode(),
      isPopoverOpen: this._isOpen(),
      dismissed: this._dismissed
    })) return

    try {
      this.element.showPopover()
    } catch {
      // Element may not yet be connected or popover unsupported
    }
  }

  _syncMode() {
    if (shouldCloseOnResize({ sheetMode: this._isSheetMode(), isPopoverOpen: this._isOpen() })) {
      this._closingForResize = true
      try {
        this.element.hidePopover()
      } catch {
        this._closingForResize = false
      }
      return
    }

    if (this._isOpen()) this._syncViewport()
  }

  _syncViewport() {
    if (!this._isOpen()) return
    const vv = window.visualViewport
    if (!vv) return

    const { bottom, maxHeight } = sheetViewportMetrics({
      layoutHeight: window.innerHeight,
      viewportHeight: vv.height,
      viewportOffsetTop: vv.offsetTop
    })

    if (bottom > 0) {
      this.element.style.bottom = `${bottom}px`
      this.element.style.maxHeight = maxHeight ? `${maxHeight}px` : ""
    } else {
      this._clearViewport()
    }
  }

  _clearViewport() {
    this.element.style.bottom = ""
    this.element.style.maxHeight = ""
  }

  _focusSheet() {
    if (this.hasCloseTarget && this.closeTarget.getClientRects().length > 0) {
      this.closeTarget.focus({ preventScroll: true })
      return
    }
    const first = this.element.querySelector("button:not([disabled]), textarea, input:not([type='hidden']), a[href]")
    if (first instanceof HTMLElement) first.focus({ preventScroll: true })
  }

  _syncExpanded(expanded) {
    this._trigger?.setAttribute("aria-expanded", String(expanded))
  }

  _isSheetMode() {
    return isSheetMode({
      tileWidth: this._tile?.clientWidth ?? null,
      viewportWidth: window.innerWidth
    })
  }

  _isOpen() {
    try {
      return this.element.matches(":popover-open")
    } catch {
      return false
    }
  }

  get _trigger() {
    return this.triggerIdValue ? document.getElementById(this.triggerIdValue) : null
  }
}
