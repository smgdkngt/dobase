import { Controller } from "@hotwired/stimulus"

const ITEM = "[data-file-selection-target='item']"
const SETTLE_MS = 250

export default class extends Controller {
  static targets = ["frame"]

  connect() {
    this.shown = null
    this.soon = null
    if (!this.hasFrameTarget) return

    const key = this.frameTarget.dataset.paneKey
    if (key && this.itemFor(key)) {
      this.shown = key
    } else if (key) {
      this.empty()
    }
  }

  disconnect() {
    clearTimeout(this.soon)
  }

  selectionChanged(event) {
    const selected = event.detail?.selected
    if (!selected || selected.size !== 1) return

    const [ key ] = selected
    this.show(this.itemFor(key))
  }

  focused(event) {
    const item = event.target.closest?.(ITEM)
    if (!item || !this.element.contains(item)) return

    clearTimeout(this.soon)
    this.soon = setTimeout(() => this.show(item), SETTLE_MS)
  }

  redraw(event) {
    if (!this.shown || !this.hasFrameTarget || event?.target === this.frameTarget) return

    const item = this.itemFor(this.shown)
    if (!item) return this.empty()
    if (item.dataset.paneVersion === this.frameTarget.dataset.paneVersion) return

    this.load(item)
  }

  show(item) {
    clearTimeout(this.soon)
    if (!item || !item.isConnected || !this.hasFrameTarget || !this.frameTarget.offsetParent) return

    const key = `${item.dataset.itemType}-${item.dataset.itemId}`
    if (key === this.shown || !item.dataset.paneUrl) return

    this.shown = key
    this.load(item)
  }

  load(item) {
    this.frameTarget.dataset.paneKey = this.shown
    this.frameTarget.dataset.paneVersion = item.dataset.paneVersion || ""
    const url = new URL(item.dataset.paneUrl, window.location.origin).toString()
    if (this.frameTarget.src === url) {
      this.frameTarget.reload()
    } else {
      this.frameTarget.src = url
    }
  }

  empty() {
    clearTimeout(this.soon)
    this.shown = null
    delete this.frameTarget.dataset.paneKey
    delete this.frameTarget.dataset.paneVersion
    this.frameTarget.removeAttribute("src")
    const note = document.createElement("p")
    note.className = "files-pane-empty"
    note.textContent = this.frameTarget.dataset.emptyText || ""
    this.frameTarget.replaceChildren(note)
  }

  itemFor(key) {
    const [ type, id ] = key.split("-")
    return this.element.querySelector(`${ITEM}[data-item-type="${type}"][data-item-id="${id}"]`)
  }
}
