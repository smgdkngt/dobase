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
  static targets = ["close", "input"]
  static values = {
    open: Boolean,
    triggerId: String
  }

  connect() {
    this._tile = tileOf(this.element)
    this._dismissed = false
    this._closingForResize = false
    this._wasFocusedInside = false
    this._modalCloseController = null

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
    this._syncDialogRole(this._isOpen())
    this._syncBusy()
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
    this._clearModalListener()
    this._clearViewport()
    this._syncDialogRole(false)
    this.element.removeAttribute("data-live-busy")
  }

  syncBusy() {
    this._syncBusy()
  }

  submitted(event) {
    if (event.detail?.success) this.element.removeAttribute("data-live-busy")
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
      this._clearModalListener()
      this._dismissed = false
      this._syncExpanded(true)
      this._syncDialogRole(true)
      this._syncViewport()
      if (!this.element.contains(document.activeElement)) {
        this._focusSheet()
      }
      return
    }

    this._syncExpanded(false)
    this._syncDialogRole(false)
    this._clearViewport()

    const modal = document.querySelector("dialog:modal")
    const closingForModal = Boolean(modal)
    const closingForResize = this._closingForResize
    this._closingForResize = false
    if (!closingForResize && !closingForModal) this._dismissed = true

    if (modal) this._reopenAfterModal(modal)

    const active = document.activeElement
    const activeIsBodyOrNone = !active || active === document.body || active === document.documentElement
    if (shouldRestoreFocus({
      wasFocusedInside: this._wasFocusedInside,
      activeIsBodyOrNone,
      closingForResize,
      closingForModal
    })) {
      this._trigger?.focus({ preventScroll: true })
    }
    this._wasFocusedInside = false
  }

  _handleMorph() {
    this._syncBusy()
    if (this._isOpen()) {
      this._syncExpanded(true)
      this._syncDialogRole(true)
      this._syncViewport()
    } else {
      this._syncDialogRole(false)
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
      this.element.setAttribute("data-keyboard", "")
    } else {
      this._clearViewport()
    }
  }

  _clearViewport() {
    this.element.style.bottom = ""
    this.element.style.maxHeight = ""
    this.element.removeAttribute("data-keyboard")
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

  _syncDialogRole(open) {
    if (open && this._isSheetMode()) {
      this.element.setAttribute("role", "dialog")
      this.element.setAttribute("aria-modal", "true")
    } else {
      this.element.removeAttribute("role")
      this.element.removeAttribute("aria-modal")
    }
  }

  _syncBusy() {
    const hasText = this.hasInputTarget && this.inputTarget.value.trim().length > 0
    this.element.toggleAttribute("data-live-busy", hasText)
  }

  _reopenAfterModal(modal) {
    this._clearModalListener()
    this._modalCloseController = new AbortController()
    modal.addEventListener("close", () => {
      this._modalCloseController = null
      if (!this.element.isConnected || !this._isSheetMode() || this._isOpen() || this._dismissed) return
      try {
        this.element.showPopover()
      } catch {
        // Element may not yet be connected or popover unsupported
      }
    }, { once: true, signal: this._modalCloseController.signal })
  }

  _clearModalListener() {
    this._modalCloseController?.abort()
    this._modalCloseController = null
  }

  _isSheetMode() {
    return isSheetMode(getComputedStyle(this.element).position)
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
