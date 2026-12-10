import { Controller } from "@hotwired/stimulus"
import { apiPost } from "services/api"
import { showFlash } from "services/flash"
import { pageAddress, visitPage } from "services/tile"

// Mail board: handles cross-column moves (drag-and-drop and Shift+arrows via sortable),
// opening cards, narrow-layout column tabs, and keeping drag/tab state safe across live morphs.
export default class extends Controller {
  static targets = ["tabs", "tab", "column", "columnList"]
  static values = {
    toolId: String,
    activeColumn: { type: String, default: "new" },
    moveError: { type: String, default: "Could not move conversation" }
  }

  connect() {
    this._restoreTab()
    this._applyActiveColumn()
    this._syncDraggable()

    this._onMorph = () => {
      this._applyActiveColumn()
      this._syncDraggable()
    }
    document.addEventListener("turbo:morph", this._onMorph)
    document.addEventListener("turbo:frame-render", this._onMorph)

    this._observer = new ResizeObserver(() => this._syncDraggable())
    this._observer.observe(this.element)
  }

  disconnect() {
    document.removeEventListener("turbo:morph", this._onMorph)
    document.removeEventListener("turbo:frame-render", this._onMorph)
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

    this.activeColumnValue = column
    this._rememberTab(column)
    this._applyActiveColumn()
  }

  openCard(event) {
    if (event.target.closest("button, a, [role='menu']")) return

    const link = event.currentTarget.querySelector("[data-mail-board-card-link]")
    if (link) link.click()
  }

  moved(event) {
    const { itemId, fromId, toId, waitUntil } = event.detail || {}
    if (!itemId || !toId || fromId === toId) return

    const card = this.element.querySelector(`[data-sort-id="${CSS.escape(String(itemId))}"]`)
    const url = card?.dataset.moveUrl
    if (!url) return

    const promise = this._commitMove(url, toId)
    if (typeof waitUntil === "function") waitUntil(promise)
  }

  async _commitMove(url, column) {
    this.element.setAttribute("data-live-busy", "")
    let result = null
    try {
      result = await apiPost(url, { column })
    } finally {
      this.element.removeAttribute("data-live-busy")
    }

    if (!result) showFlash("alert", this.moveErrorValue)
    visitPage(this.element)
  }

  _syncDraggable() {
    const narrow = this.hasTabsTarget && this.tabsTarget.getClientRects().length > 0
    const enabled = narrow ? "false" : "true"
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

  get _tabStorageKey() {
    return `dobase:mail-board-tab:${this.toolIdValue}`
  }
}
