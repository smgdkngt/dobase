import { Controller } from "@hotwired/stimulus"
import { openPage } from "services/tile"
import { _, n_ } from "services/i18n"

const LONG_PRESS_MS = 450
const MOVE_TOLERANCE = 10

// Handles file/folder selection (single, multi, shift-select)
export default class extends Controller {
  static targets = ["item", "bulkToolbar", "bulkCount", "downloadForm", "deleteForm"]

  connect() {
    this.selectedItems = new Set()
    this.lastSelectedIndex = null
    this.lastClickTime = 0
    this._press = null
    this._pointerType = null
    this._suppressNextClick = false
    this._suppressContextMenuUntil = 0
    this._pendingDelete = null
    this._listening = new AbortController()
    const options = { signal: this._listening.signal }

    this.element.addEventListener("pointerdown", (event) => this.#pressStart(event), options)
    this.element.addEventListener("pointermove", (event) => this.#pressMove(event), options)
    this.element.addEventListener("pointerup", () => this.#cancelPress(), options)
    this.element.addEventListener("pointercancel", () => this.#cancelPress(), options)
    this.element.addEventListener("contextmenu", (event) => this.#suppressTouchContextMenu(event), { ...options, capture: true })
  }

  disconnect() {
    this.#cancelPress()
    this._pendingDelete = null
    this._listening?.abort()
  }

  select(event) {
    event.stopPropagation()

    if (this._suppressNextClick) {
      this._suppressNextClick = false
      this._pointerType = null
      return
    }

    if (event.target.closest("button, a")) return

    const item = event.currentTarget.closest("[data-file-selection-target='item']")
    if (!item) return

    const isTouch = this._pointerType === "touch"
    this._pointerType = null

    this.lastClickTime = Date.now()
    const index = this.itemTargets.indexOf(item)
    const itemId = this.#getItemId(item)

    if (isTouch && !event.shiftKey && !event.metaKey && !event.ctrlKey) {
      if (this.selectedItems.size === 0) {
        if (item.dataset.itemUrl) openPage(this.element, item.dataset.itemUrl)
        return
      }
      this.#toggleSelect(item, itemId)
    } else if (event.shiftKey && this.lastSelectedIndex !== null) {
      this.#rangeSelect(index, event)
    } else if (event.metaKey || event.ctrlKey) {
      this.#toggleSelect(item, itemId)
    } else {
      this.#singleSelect(item, itemId)
    }

    this.lastSelectedIndex = index
    this.#updateToolbar()
    this.dispatch("changed", { detail: { selected: this.selectedItems } })
  }

  // Escape lets go of what is picked, and is only taken when something is: with
  // nothing to let go of it is somebody else's key (in the workspace it closes the tile)
  escape(event) {
    if (event.defaultPrevented || this.selectedItems.size === 0 || document.querySelector("dialog[open]:not([data-docked])")) return

    event.preventDefault()
    this.clear()
  }

  clear() {
    this.selectedItems.clear()
    this.itemTargets.forEach(item => this.#deselect(item))
    this.#updateToolbar()
    this.dispatch("changed", { detail: { selected: this.selectedItems } })
  }

  selectAll(event) {
    event?.preventDefault()
    this.itemTargets.forEach(item => {
      this.selectedItems.add(this.#getItemId(item))
      this.#highlight(item)
    })
    this.#updateToolbar()
    this.dispatch("changed", { detail: { selected: this.selectedItems } })
  }

  deselectOutside(event) {
    if (!event.target.closest("[data-file-selection-target='item']")) {
      this.clear()
    }
  }

  getSelected() {
    const files = [], folders = []
    this.selectedItems.forEach(id => {
      const [type, itemId] = id.split("-")
      if (type === "file") files.push(itemId)
      else if (type === "folder") folders.push(itemId)
    })
    return { files, folders }
  }

  // Downloads the whole selection with one request: browsers block or ask about
  // several downloads started by a single click
  download() {
    if (this.selectedItems.size > 0) this.downloadFormTarget.requestSubmit()
  }

  // Opening the menu of an item outside the selection selects just that item,
  // so the menu acts on what's highlighted
  selectForMenu(event) {
    const item = event.currentTarget.closest("[data-file-selection-target='item']")
    if (!item) return
    const isTouch = this._pointerType === "touch"
    this._pointerType = null
    if (isTouch && this.selectedItems.size === 0) return

    this.#singleSelect(item, this.#getItemId(item))
    this.lastSelectedIndex = this.itemTargets.indexOf(item)
    this.#updateToolbar()
    this.dispatch("changed", { detail: { selected: this.selectedItems } })
  }

  delete(event) {
    const targetType = event?.currentTarget?.dataset?.itemType
    const targetId = event?.currentTarget?.dataset?.itemId
    let items

    if (targetType && targetId && !this.selectedItems.has(`${targetType}-${targetId}`)) {
      const single = this.itemTargets.find(item => item.dataset.itemType === targetType && item.dataset.itemId === targetId)
      if (!single) return
      items = [ single ]
      this._pendingDelete = targetType === "folder" ? { files: [], folders: [ targetId ] } : { files: [ targetId ], folders: [] }
    } else {
      items = this.itemTargets.filter(item => this.selectedItems.has(this.#getItemId(item)))
      this._pendingDelete = null
    }

    if (items.length === 0) return

    this.deleteFormTarget.dataset.turboConfirm = this._deleteConfirmation(items)
    if (this._pendingDelete) {
      const dialog = document.getElementById("turbo-confirm-dialog")
      dialog?.addEventListener("close", () => {
        if (dialog.returnValue !== "confirm") this._pendingDelete = null
      }, { once: true, signal: this._listening.signal })
    }
    this.deleteFormTarget.requestSubmit()
  }

  appendSelection(event) {
    const isDelete = event.target === this.deleteFormTarget
    const { files, folders } = (isDelete && this._pendingDelete) || this.getSelected()
    if (isDelete) this._pendingDelete = null
    files.forEach(id => event.formData.append("file_ids[]", id))
    folders.forEach(id => event.formData.append("folder_ids[]", id))
  }

  // Private

  _deleteConfirmation(items) {
    const withFolders = items.some(item => item.dataset.itemType === "folder")

    if (items.length === 1) {
      const name = items[0].querySelector("[data-item-name]").textContent.trim()
      return withFolders ? _("Delete %{name} and everything in it?", { name }) : _("Delete %{name}?", { name })
    }
    return withFolders ? _("Delete %{count} items and everything in them?", { count: items.length }) : _("Delete %{count} files?", { count: items.length })
  }

  #pressStart(event) {
    this._pointerType = event.pointerType
    this._suppressNextClick = false
    if (event.pointerType !== "touch") {
      this._suppressContextMenuUntil = 0
      return
    }
    if (event.button !== 0 || event.target.closest("button, a")) return

    const item = event.target.closest("[data-file-selection-target='item']")
    if (!item) return

    this.#cancelPress()
    this._press = {
      item,
      x: event.clientX,
      y: event.clientY,
      timer: setTimeout(() => this.#longPress(item), LONG_PRESS_MS)
    }
  }

  #pressMove(event) {
    if (!this._press) return
    if (Math.hypot(event.clientX - this._press.x, event.clientY - this._press.y) > MOVE_TOLERANCE) {
      this.#cancelPress()
    }
  }

  #cancelPress() {
    if (!this._press) return
    clearTimeout(this._press.timer)
    this._press = null
  }

  #longPress(item) {
    this._press = null
    this._suppressNextClick = true
    this._suppressContextMenuUntil = Date.now() + 800

    const itemId = this.#getItemId(item)
    this.#toggleSelect(item, itemId)
    this.lastSelectedIndex = this.itemTargets.indexOf(item)
    this.#updateToolbar()
    this.dispatch("changed", { detail: { selected: this.selectedItems } })
  }

  #suppressTouchContextMenu(event) {
    if (this._press) {
      event.preventDefault()
      event.stopPropagation()
      const item = this._press.item
      this.#cancelPress()
      this.#longPress(item)
    } else if (Date.now() < this._suppressContextMenuUntil) {
      event.preventDefault()
      event.stopPropagation()
    }
  }

  #rangeSelect(index, event) {
    event.preventDefault()
    const start = Math.min(this.lastSelectedIndex, index)
    const end = Math.max(this.lastSelectedIndex, index)

    if (!event.metaKey && !event.ctrlKey) this.clear()

    for (let i = start; i <= end; i++) {
      const id = this.#getItemId(this.itemTargets[i])
      this.selectedItems.add(id)
      this.#highlight(this.itemTargets[i])
    }
  }

  #toggleSelect(item, itemId) {
    if (this.selectedItems.has(itemId)) {
      this.selectedItems.delete(itemId)
      this.#deselect(item)
    } else {
      this.selectedItems.add(itemId)
      this.#highlight(item)
    }
  }

  #singleSelect(item, itemId) {
    if (!this.selectedItems.has(itemId)) {
      this.clear()
      this.selectedItems.add(itemId)
      this.#highlight(item)
    }
  }

  #highlight(item) {
    item.classList.add("!bg-accent-light", "ring-2", "ring-accent")
  }

  #deselect(item) {
    item.classList.remove("!bg-accent-light", "ring-2", "ring-accent")
  }

  #getItemId(item) {
    return `${item.dataset.itemType}-${item.dataset.itemId}`
  }

  #updateToolbar() {
    if (!this.hasBulkToolbarTarget) return

    // What is picked is only known here, and gone when the page is drawn again: it
    // waits with that while something is (live_controller.js)
    this.bulkToolbarTarget.toggleAttribute("data-live-busy", this.selectedItems.size > 0)

    if (this.selectedItems.size > 0) {
      this.bulkToolbarTarget.classList.remove("hidden")
      this.bulkToolbarTarget.classList.add("flex")
      this.bulkCountTarget.textContent = n_("%{count} selected", "%{count} selected", this.selectedItems.size)
    } else {
      this.bulkToolbarTarget.classList.add("hidden")
      this.bulkToolbarTarget.classList.remove("flex")
    }
  }
}
