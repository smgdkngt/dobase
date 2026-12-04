import { Controller } from "@hotwired/stimulus"
import { visitPage } from "services/tile"
import { _, n_ } from "services/i18n"
import { findDuplicateNames, formatDuplicateNames } from "services/file_conflict"

// Handles file uploads via form and drag-drop
export default class extends Controller {
  static targets = [
    "dropzone", "form", "input", "folderId", "button", "label",
    "conflictDialog", "conflictMessage", "skipButton"
  ]

  // The page refreshes with a morph after the upload, which keeps this input and the
  // file picked in it: picking the same file again would change nothing, and nothing
  // would happen.
  upload(event) {
    const files = Array.from(event.target.files)
    event.target.value = ""
    if (files.length > 0) this.#handleFiles(files)
  }

  // Drag and drop for external files
  dragOver(event) {
    if (!this.#isExternalDrag(event)) return
    event.preventDefault()
    event.dataTransfer.dropEffect = "copy"
  }

  dragEnter(event) {
    if (!this.#isExternalDrag(event)) return
    event.preventDefault()
    this.dropzoneTarget.classList.add("drag-active")
  }

  dragLeave(event) {
    if (!this.dropzoneTarget.contains(event.relatedTarget)) {
      this.dropzoneTarget.classList.remove("drag-active")
    }
  }

  async drop(event) {
    if (!this.#isExternalDrag(event)) return
    event.preventDefault()
    this.dropzoneTarget.classList.remove("drag-active")

    const files = Array.from(event.dataTransfer.files)
    if (files.length === 0) return

    await this.#handleFiles(files)
  }

  resolveConflict(event) {
    const onConflict = event.currentTarget.dataset.onConflict
    const files = this.pendingFiles
    this.pendingFiles = null
    if (this.hasConflictDialogTarget) this.conflictDialogTarget.close()
    if (!files || !onConflict) return

    this.#uploadFiles(files, { onConflict })
  }

  cancelConflict() {
    this.pendingFiles = null
    if (this.hasConflictDialogTarget) this.conflictDialogTarget.close()
    this.#uploaded()
  }

  // Private

  #isExternalDrag(event) {
    return event.dataTransfer.types.includes("Files") &&
           !event.dataTransfer.types.includes("application/json")
  }

  async #handleFiles(files) {
    if (this.hasConflictDialogTarget && !this.element.hasAttribute("data-files-searching")) {
      const duplicates = findDuplicateNames(files.map(file => file.name), this.#existingFileNames())
      if (duplicates.length > 0) {
        this.#askConflict(files, duplicates)
        return
      }
    }

    await this.#uploadFiles(files)
  }

  #existingFileNames() {
    return Array.from(this.element.querySelectorAll("[data-item-type='file'] [data-item-name]"))
      .map(el => el.textContent.trim())
      .filter(Boolean)
  }

  #askConflict(files, duplicateNames) {
    this.pendingFiles = files
    if (this.hasConflictMessageTarget) {
      this.conflictMessageTarget.textContent = duplicateNames.length === 1
        ? _("%{name} already exists in this folder. What would you like to do?", { name: duplicateNames[0] })
        : n_(
          "%{count} file already exists in this folder: %{names}. What would you like to do?",
          "%{count} files already exist in this folder: %{names}. What would you like to do?",
          duplicateNames.length,
          { names: formatDuplicateNames(duplicateNames) }
        )
    }
    if (this.hasSkipButtonTarget) {
      this.skipButtonTarget.hidden = files.length <= duplicateNames.length
    }
    this.conflictDialogTarget.showModal()
  }

  async #uploadFiles(files, { onConflict } = {}) {
    const formData = new FormData()
    const folderId = this.hasFolderIdTarget ? this.folderIdTarget.value : ""

    if (folderId) formData.append("folder_id", folderId)
    const conflict = onConflict || (this.hasConflictDialogTarget ? "ask" : null)
    if (conflict) formData.append("on_conflict", conflict)
    this.#uploading(files.length)
    for (const file of files) formData.append("files[]", file)

    try {
      // (through Turbo: the page knows the change for its own, live_controller.js)
      const response = await Turbo.fetch(this.formTarget.action, {
        method: "POST",
        body: formData,
        headers: {
          "X-CSRF-Token": this.#csrfToken,
          "Accept": "application/json"
        }
      })

      if (response.ok) {
        visitPage(this.element)
      } else if (response.status === 409 && !onConflict && this.hasConflictDialogTarget) {
        this.#uploaded()
        const data = await response.json()
        const names = (data.conflicts || []).map(item => item.name).filter(Boolean)
        this.#askConflict(files, names.length > 0 ? names : [files[0].name])
      } else {
        this.#uploaded()
        const data = await response.json()
        alert(data.errors?.join(", ") || data.error || _("Upload failed"))
      }
    } catch (error) {
      this.#uploaded()
      console.error("Upload error:", error)
      alert(_("Upload failed"))
    }
  }

  // On a phone's network an upload takes a while: the button says it is under way
  // until the page is drawn again with the files in it (which puts the button back)
  #uploading(count) {
    if (!this.hasLabelTarget) return
    this.labelTarget.textContent = count > 1 ? _("Uploading %{count} files…", { count }) : _("Uploading…")
    this.buttonTarget.setAttribute("aria-busy", "true")
  }

  #uploaded() {
    if (!this.hasLabelTarget) return
    this.labelTarget.textContent = _("Upload")
    this.buttonTarget.removeAttribute("aria-busy")
  }

  get #csrfToken() {
    return document.querySelector("meta[name='csrf-token']")?.content
  }
}
