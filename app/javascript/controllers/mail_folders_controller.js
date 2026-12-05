import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["renameDialog", "folderInput", "nameInput"]

  openRename(event) {
    event.currentTarget.closest("[popover]:popover-open")?.hidePopover()
    const { folder, folderName } = event.currentTarget.dataset
    if (!folder) return

    this.folderInputTarget.value = folder
    this.nameInputTarget.value = folderName || ""
    this.renameDialogTarget.showModal()
    this.nameInputTarget.focus()
    this.nameInputTarget.select()
  }
}
