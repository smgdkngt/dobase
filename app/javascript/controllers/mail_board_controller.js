import { Controller } from "@hotwired/stimulus"
import { csrfToken } from "services/api"
import { showFlash } from "services/flash"
import { pageAddress, visitPage } from "services/tile"

// Mail board: handles cross-column moves (drag-and-drop and Shift+arrows via sortable),
// opening cards, narrow-layout column tabs, and keeping drag/tab state safe across live morphs.
export default class extends Controller {
  static targets = ["tabs", "tab", "column", "columnList"]
  static values = {
    toolId: String,
    activeColumn: { type: String, default: "new" },
    moveError: { type: String, default: "Could not move conversation" },
    notInInboxError: { type: String, default: "Only conversations from the inbox or archive can be moved to New." }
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
