import { Controller } from "@hotwired/stimulus"
import { visitPage, openPage, tileOf } from "services/tile"
import { showFlash } from "services/flash"
import { disabledFolderIds, moveItems } from "services/file_move"
import { n_ } from "services/i18n"

// Main coordinator for file manager - delegates to focused controllers
export default class extends Controller {
  static targets = [
    "shareDialog", "folderDialog", "folderNameInput", "renameDialog", "renameInput",
    "moveDialog", "moveSubtitle", "moveOption", "moveSubmit"
  ]
  static values = { toolId: String, currentFolderId: String }

  // Escape shortcut handled via data-hotkey in the view

  // ── Open item (double-click) ──

  // Tiles open on double-click with a mouse; Enter does it from the keyboard.
  // On a file or a folder: Enter opens it, the space bar picks it (or lets it go)
  // beside whatever else is picked, the way a click with Command or Control does
  openItemKey(event) {
    if (event.target !== event.currentTarget || (event.key !== "Enter" && event.key !== " ")) return
    event.preventDefault()
    if (event.key === "Enter") return this.openItem(event)

    event.currentTarget.dispatchEvent(new MouseEvent("click", { bubbles: true, ctrlKey: true }))
  }

  openItem(event) {
    const item = event.currentTarget.closest("[data-item-url]")
    if (item?.dataset.itemUrl) {
      openPage(this.element, item.dataset.itemUrl)
    }
  }

  // ── Context menu action handlers ──

  renameItem(event) {
    const item = this.#itemFromEvent(event)
    if (item) this.#showRenameDialog(item)
  }

  shareItem(event) {
    const item = this.#itemFromEvent(event)
    if (item) this.#showShareDialog(item)
  }

  openMoveDialog(event) {
    const selection = this.#itemsToMove(event)
    const total = selection.files.length + selection.folders.length
    if (total === 0) return

    this.pendingMove = selection
    if (total === 1) {
      const type = selection.folders.length === 1 ? "folder" : "file"
      const id = type === "folder" ? selection.folders[0] : selection.files[0]
      const item = this.#findItem(type, id)
      this.moveSubtitleTarget.textContent = item?.querySelector("[data-item-name]")?.textContent?.trim() || ""
    } else {
      this.moveSubtitleTarget.textContent = n_("%{count} selected", "%{count} selected", total)
    }

    const destinations = this.moveOptionTargets.map((option) => ({
      id: option.dataset.folderId || "",
      pathIds: option.dataset.pathIds ? option.dataset.pathIds.split(",") : []
    }))
    const disabled = disabledFolderIds({
      movingFolderIds: selection.folders,
      currentFolderId: this.currentFolderIdValue || "",
      destinations
    })

    this.moveOptionTargets.forEach((option) => {
      const input = option.querySelector("input[type='radio']")
      if (!input) return
      input.checked = false
      input.disabled = disabled.has(option.dataset.folderId || "")
    })

    this.moveSubmitTarget.disabled = true
    this.moveDialogTarget.showModal()
  }

  moveDestinationChanged() {
    this.moveSubmitTarget.disabled = !this.moveDialogTarget.querySelector("input[name='target_folder_id']:checked")
  }

  async submitMove(event) {
    event.preventDefault()
    const checked = this.moveDialogTarget.querySelector("input[name='target_folder_id']:checked")
    if (!checked || !this.pendingMove) return

    const { files, folders } = this.pendingMove
    this.pendingMove = null
    this.moveSubmitTarget.disabled = true
    this.moveDialogTarget.close()

    const { refusal } = await moveItems({
      toolId: this.toolIdValue,
      files,
      folders,
      targetFolderId: checked.value,
      csrfToken: this.#csrfToken
    })

    if (refusal) {
      if (tileOf(this.element)) showFlash(refusal)
      else document.addEventListener("turbo:load", () => showFlash(refusal), { once: true })
    }

    this.#selectionController?.clear()
    visitPage(this.element)
  }

  closeMoveDialog() {
    this.pendingMove = null
    this.moveDialogTarget.close()
  }

  // ── Dialogs ──

  newFolder() {
    this.folderDialogTarget.showModal()
    this.folderNameInputTarget.value = ""
    this.folderNameInputTarget.focus()
  }

  closeFolderDialog() {
    this.folderDialogTarget.close()
  }

  closeShareDialog() {
    this.shareDialogTarget.close()
  }

  onShareSubmitted(event) {
    if (event.detail.success) this.shareChanged = true
  }

  onShareDialogClose() {
    const frame = this.shareDialogTarget.querySelector("turbo-frame")
    if (frame) {
      frame.id = `share-content-${this.toolIdValue}`
      frame.removeAttribute("src")
      frame.innerHTML = ""
    }
    if (!this.shareChanged) return
    this.shareChanged = false
    visitPage(this.element)
  }

  submitRename(event) {
    event.preventDefault()
    const type = this.renameDialogTarget.dataset.itemType
    const id = this.renameDialogTarget.dataset.itemId
    const name = this.renameInputTarget.value.trim()
    if (!name) return

    const url = type === "folder"
      ? `/tools/${this.toolIdValue}/files/folders/${id}`
      : `/tools/${this.toolIdValue}/files/items/${id}`
    const body = type === "folder"
      ? JSON.stringify({ folder: { name } })
      : JSON.stringify({ file: { name } })

    // (through Turbo: the page knows the change for its own, live_controller.js)
    Turbo.fetch(url, {
      method: "PATCH",
      headers: { "Content-Type": "application/json", "X-CSRF-Token": this.#csrfToken, "Accept": "application/json" },
      body
    }).then(r => r.ok && visitPage(this.element))

    this.renameDialogTarget.close()
  }

  closeRenameDialog() {
    this.renameDialogTarget.close()
  }

  // ── Private ──

  get #selectionController() {
    return this.application.getControllerForElementAndIdentifier(this.element, "file-selection")
  }

  #findItem(type, id) {
    return this.element.querySelector(`[data-item-type='${type}'][data-item-id='${id}']`)
  }

  #itemFromEvent(event) {
    const { itemType, itemId } = event.currentTarget.dataset
    if (!itemType || !itemId) return null
    return this.#findItem(itemType, itemId)
  }

  #itemsToMove(event) {
    const selection = this.#selectionController?.getSelected() || { files: [], folders: [] }
    const { itemType, itemId } = event.currentTarget.dataset
    if (!itemType || !itemId) return selection

    const inSelection = itemType === "folder"
      ? selection.folders.includes(String(itemId))
      : selection.files.includes(String(itemId))

    if (inSelection) return selection
    return itemType === "folder" ? { files: [], folders: [ String(itemId) ] } : { files: [ String(itemId) ], folders: [] }
  }

  #showRenameDialog(item) {
    const nameEl = item.querySelector("[data-item-name]")
    this.renameInputTarget.value = nameEl?.textContent?.trim() || ""
    this.renameDialogTarget.dataset.itemType = item.dataset.itemType
    this.renameDialogTarget.dataset.itemId = item.dataset.itemId
    this.renameDialogTarget.showModal()
    this.renameInputTarget.select()
  }

  #showShareDialog(item) {
    const type = item.dataset.itemType
    const id = item.dataset.itemId
    const url = type === "folder"
      ? `/tools/${this.toolIdValue}/files/folders/${id}/share`
      : `/tools/${this.toolIdValue}/files/items/${id}/share`
    this.shareChanged = false
    const frame = this.shareDialogTarget.querySelector("turbo-frame")
    if (frame) {
      frame.id = `share-content-${type}-${id}`
      frame.innerHTML = ""
      frame.src = url
    }
    this.shareDialogTarget.showModal()
  }

  get #csrfToken() {
    return document.querySelector("meta[name='csrf-token']")?.content
  }
}
