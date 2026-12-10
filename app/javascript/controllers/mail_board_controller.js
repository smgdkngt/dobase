import { Controller } from "@hotwired/stimulus"
import { csrfToken } from "services/api"
import { showFlash } from "services/flash"
import { pageAddress, tileOf, visitPage } from "services/tile"
import { typing } from "services/typing"

// Mail board: handles cross-column moves (drag-and-drop and Shift+arrows via sortable),
// opening/closing the conversation side panel (or full-screen sheet on narrow screens),
// narrow-layout column tabs + scroll restoration, and keeping UI state safe across morphs.
export default class extends Controller {
  static targets = ["tabs", "tab", "column", "columnList", "columns", "card", "panel"]
  static values = {
    toolId: String,
    boardUrl: String,
    activeColumn: { type: String, default: "new" },
    moveError: { type: String, default: "Could not move conversation" },
    notInInboxError: { type: String, default: "Only conversations from the inbox or archive can be moved to New." }
  }

  connect() {
    this._openCardId = null
    this._lastCardId = null
    this._returningFocus = false

    this._restoreTab()
    this._applyActiveColumn()
    this._syncDraggable()
    this._syncOpenState()
    if (!this._isPanelOpen()) this._restoreActiveScroll()

    this._onMorph = () => {
      this._applyActiveColumn()
      this._syncDraggable()
      this._syncOpenState()
    }
    this._onPanelLoad = (event) => this._handlePanelLoad(event)
    this._onEscape = (event) => this._handleEscape(event)
    this._onScroll = (event) => this._handleColumnScroll(event)

    document.addEventListener("turbo:morph", this._onMorph)
    document.addEventListener("turbo:frame-render", this._onMorph)
    if (this.hasPanelTarget) {
      this.panelTarget.addEventListener("turbo:frame-load", this._onPanelLoad)
    }
    if (this.hasColumnsTarget) {
      this.columnsTarget.addEventListener("scroll", this._onScroll, { capture: true, passive: true })
    }

    this._escapeScope = tileOf(this.element) || document
    this._escapeScope.addEventListener("keydown", this._onEscape)

    this._observer = new ResizeObserver(() => {
      this._syncDraggable()
      this._syncInert()
    })
    this._observer.observe(this.element)
  }

  disconnect() {
    document.removeEventListener("turbo:morph", this._onMorph)
    document.removeEventListener("turbo:frame-render", this._onMorph)
    if (this.hasPanelTarget) {
      this.panelTarget.removeEventListener("turbo:frame-load", this._onPanelLoad)
    }
    if (this.hasColumnsTarget) {
      this.columnsTarget.removeEventListener("scroll", this._onScroll, { capture: true })
    }
    this._escapeScope?.removeEventListener("keydown", this._onEscape)
    this._escapeScope = null
    this._observer?.disconnect()
    this._observer = null
  }

  // Keep the user's selected narrow tab across live morphs
  keepState(event) {
    if (event.target === this.element && event.detail.attributeName === "data-mail-board-active-column-value") {
      event.preventDefault()
    }
  }

  selectColumn(event) {
    const column = event.currentTarget.dataset.column
    if (!column) return

    this._saveActiveScroll()
    this.activeColumnValue = column
    this._rememberTab(column)
    this._applyActiveColumn()
    this._restoreActiveScroll()
  }

  openCard(event) {
    if (event.target.closest("button, a, [role='menu']")) return

    const link = event.currentTarget.querySelector("[data-mail-board-card-link]")
    if (link) link.click()
  }

  selectCard(event) {
    if (event.defaultPrevented) return

    const cardId = String(event.params.cardId || event.currentTarget.closest("[data-card-id]")?.dataset.cardId || "")
    if (!cardId) return

    if (this._isPanelOpen() && !this._isComposing() && this._openCardId === cardId) {
      event.preventDefault()
      return
    }

    this._saveActiveScroll()
    this._openCardId = cardId
    this._lastCardId = cardId
    this._markSelectedCard(cardId)

    const card = this._findCard(cardId)
    if (card) this._markCardRead(card)
  }

  beforeClose() {
    this._returningFocus = true
  }

  moved(event) {
    const { itemId, fromId, toId, revert, waitUntil } = event.detail || {}
    if (!itemId || !toId || fromId === toId) return

    const card = this.element.querySelector(`[data-sort-id="${CSS.escape(String(itemId))}"]`)
    const url = card?.dataset.moveUrl
    if (!url) return

    const promise = this._commitMove(url, toId, revert)
    if (typeof waitUntil === "function") waitUntil(promise)
  }

  async _commitMove(url, column, revert) {
    this.element.setAttribute("data-live-busy", "")
    let ok = false
    let data = null
    try {
      const res = await Turbo.fetch(url, {
        method: "POST",
        headers: {
          "Accept": "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": csrfToken()
        },
        body: JSON.stringify({ column })
      })
      ok = res.ok
      const text = await res.text()
      if (text) {
        try { data = JSON.parse(text) } catch { data = null }
      }
    } catch (e) {
      console.error("Mail board move error:", e)
    } finally {
      this.element.removeAttribute("data-live-busy")
    }

    if (!ok) {
      if (typeof revert === "function") revert()
      const message = data?.error_code === "not_in_inbox"
        ? this.notInInboxErrorValue
        : (data?.errors?.[0] || this.moveErrorValue)
      showFlash(message, "alert")
      return
    }

    visitPage(this.element)
  }

  _handleEscape(event) {
    if (event.key !== "Escape" || event.defaultPrevented || !this._isPanelOpen()) return

    const tile = tileOf(this.element)
    if (tile && !tile.contains(document.activeElement)) return
    if (document.querySelector("dialog[open]:not([data-docked]), :popover-open")) return
    if (typing(event)) return

    if (this.hasPanelTarget) {
      const closing = new CustomEvent("mail-board:closing", { cancelable: true })
      if (!this.panelTarget.dispatchEvent(closing)) {
        event.preventDefault()
        return
      }
    }

    event.preventDefault()
    this._returningFocus = true
    const closeLinks = this.hasPanelTarget ? Array.from(this.panelTarget.querySelectorAll("[data-mail-board-close]")) : []
    const closeLink = closeLinks.find((link) => link.getClientRects().length > 0) || closeLinks[0]
    if (closeLink) {
      closeLink.click()
    } else if (this.hasPanelTarget && this.boardUrlValue) {
      this.panelTarget.setAttribute("src", this.boardUrlValue)
    }
  }

  _handlePanelLoad(event) {
    if (event.target !== this.panelTarget) return

    this._syncOpenState()

    if (this._isPanelOpen()) {
      if (this._isNarrow() && this.hasColumnsTarget && this.columnsTarget.contains(document.activeElement)) {
        document.activeElement.blur()
      }
      return
    }

    this._restoreActiveScroll()

    if (this._returningFocus) {
      this._returningFocus = false
      const card = this._lastCardId && this._findCard(this._lastCardId)
      if (card) card.focus({ preventScroll: true })
    }
  }

  _syncOpenState() {
    const open = this._isPanelOpen()
    const headerId = this.hasPanelTarget
      ? this.panelTarget.querySelector("[data-open-message-id]")?.dataset.openMessageId
      : null
    const urlId = pageAddress(this.element).searchParams.get("open")
    const openId = open ? (headerId || urlId || this._openCardId) : null

    this._openCardId = openId ? String(openId) : null
    if (this._openCardId) this._lastCardId = this._openCardId

    this._markSelectedCard(this._openCardId)
    this._syncInert()
  }

  _syncInert() {
    const coverBoard = this._isNarrow() && this._isPanelOpen()
    if (this.hasColumnsTarget) this.columnsTarget.inert = coverBoard
    if (this.hasTabsTarget) this.tabsTarget.inert = coverBoard
  }

  _markSelectedCard(cardId) {
    const targetId = cardId ? String(cardId) : null
    this.cardTargets.forEach((card) => {
      const selected = Boolean(targetId) && card.dataset.cardId === targetId
      card.classList.toggle("selected", selected)
      if (selected) {
        card.setAttribute("aria-current", "true")
      } else {
        card.removeAttribute("aria-current")
      }
    })
  }

  _markCardRead(card) {
    card.classList.remove("unread")
    card.querySelector("[data-unread-dot]")?.remove()
  }

  _findCard(cardId) {
    const id = String(cardId)
    return this.cardTargets.find((card) => card.dataset.cardId === id) || null
  }

  _isPanelOpen() {
    if (!this.hasPanelTarget) return false
    return Boolean(this.panelTarget.querySelector("[data-open-message-id], [data-controller~='compose']"))
  }

  _isComposing() {
    if (!this.hasPanelTarget) return false
    return Boolean(this.panelTarget.querySelector("[data-controller~='compose']"))
  }

  _isNarrow() {
    const tile = tileOf(this.element)
    return tile ? tile.clientWidth <= 1023 : window.matchMedia("(max-width: 1023px)").matches
  }

  _syncDraggable() {
    const enabled = this._isNarrow() ? "false" : "true"
    this.columnListTargets.forEach((list) => {
      if (list.dataset.sortableEnabledValue !== enabled) {
        list.dataset.sortableEnabledValue = enabled
      }
    })
  }

  _applyActiveColumn() {
    const active = this.activeColumnValue
    this.tabTargets.forEach((tab) => {
      tab.setAttribute("aria-selected", String(tab.dataset.column === active))
    })
    this.columnTargets.forEach((col) => {
      col.dataset.active = String(col.dataset.column === active)
    })
  }

  _handleColumnScroll(event) {
    const list = event.target
    if (!(list instanceof HTMLElement) || !list.dataset.groupId) return
    this._rememberScroll(list.dataset.groupId, list.scrollTop)
  }

  _saveActiveScroll() {
    const activeList = this.columnListTargets.find((list) => list.dataset.groupId === this.activeColumnValue)
    if (activeList) this._rememberScroll(this.activeColumnValue, activeList.scrollTop)
  }

  _restoreActiveScroll() {
    const activeList = this.columnListTargets.find((list) => list.dataset.groupId === this.activeColumnValue)
    if (!activeList) return
    const saved = this._readScroll(this.activeColumnValue)
    if (saved > 0) activeList.scrollTop = saved
  }

  _restoreTab() {
    const fromUrl = pageAddress(this.element).searchParams.get("column")
    if (fromUrl) {
      this.activeColumnValue = fromUrl
      this._rememberTab(fromUrl)
      return
    }
    try {
      const saved = sessionStorage.getItem(this._tabStorageKey)
      if (saved && this.columnTargets.some((col) => col.dataset.column === saved)) {
        this.activeColumnValue = saved
      }
    } catch {
      // No storage
    }
  }

  _rememberTab(column) {
    try {
      sessionStorage.setItem(this._tabStorageKey, column)
    } catch {
      // No storage
    }
  }

  _rememberScroll(column, top) {
    try {
      sessionStorage.setItem(this._scrollStorageKey(column), String(top))
    } catch {
      // No storage
    }
  }

  _readScroll(column) {
    try {
      return Number(sessionStorage.getItem(this._scrollStorageKey(column)) || 0)
    } catch {
      return 0
    }
  }

  get _tabStorageKey() {
    return `dobase:mail-board-tab:${this.toolIdValue}`
  }

  _scrollStorageKey(column) {
    return `dobase:mail-board-scroll:${this.toolIdValue}:${column}`
  }
}
