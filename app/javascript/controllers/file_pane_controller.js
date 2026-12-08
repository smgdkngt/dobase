import { Controller } from "@hotwired/stimulus"

const ITEM = "[data-file-selection-target='item']"

export default class extends Controller {
  static targets = ["frame"]

  connect() {
    this.shown = null
  }

  selectionChanged(event) {
    const selected = event.detail?.selected
    if (!selected || selected.size !== 1) {
      if (selected?.size === 0 && !this.element.contains(document.activeElement?.closest(ITEM))) this.show(null)
      return
    }
    const [ key ] = selected
    this.show(this.itemFor(key))
  }

  focused(event) {
    const item = event.target.closest?.(ITEM)
    if (item && this.element.contains(item)) this.show(item)
  }

  redraw() {
    if (!this.hasFrameTarget || !this.shown) return

    const item = this.itemFor(this.shown)
    this.shown = null
    if (item) this.show(item)
  }

  show(item) {
    if (!this.hasFrameTarget || !this.frameTarget.offsetParent) return

    const key = item ? `${item.dataset.itemType}-${item.dataset.itemId}` : null
    if (key === this.shown) return
    this.shown = key

    if (item?.dataset.paneUrl) {
      this.frameTarget.src = item.dataset.paneUrl
    } else {
      this.frameTarget.removeAttribute("src")
      this.frameTarget.replaceChildren(this.emptyNote())
    }
  }

  itemFor(key) {
    const [ type, id ] = key.split("-")
    return this.element.querySelector(`${ITEM}[data-item-type="${type}"][data-item-id="${id}"]`)
  }

  emptyNote() {
    const note = document.createElement("p")
    note.className = "files-pane-empty"
    note.textContent = this.frameTarget.dataset.emptyText || ""
    return note
  }
}
