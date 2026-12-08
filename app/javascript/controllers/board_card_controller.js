import { Controller } from "@hotwired/stimulus"
import { api } from "services/api"

let changedProp = null

// Controls a card's details, loaded into the sheet beside the board (card-detail-modal-<tool id>).
// Registered as "board-card" so it scopes cleanly to each loaded card.
export default class extends Controller {
  static values = { cardId: String, toolId: String }
  static targets = [
    "titleDisplay", "titleInput",
    "descriptionDisplay", "descriptionEdit",
  ]

  // ── Title editing ──

  editTitle() {
    this.titleDisplayTarget.classList.add("hidden")
    this.titleInputTarget.classList.remove("hidden")
    this.titleInputTarget.focus()
    this.titleInputTarget.select()
  }

  saveTitle() {
    const value = this.titleInputTarget.value.trim()
    if (value && value !== this.titleDisplayTarget.textContent.trim()) {
      this.titleDisplayTarget.textContent = value
      this._save({ title: value })
    }
    this.titleInputTarget.classList.add("hidden")
    this.titleDisplayTarget.classList.remove("hidden")
  }

  titleKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault()
      this.titleInputTarget.blur()
    }
    if (event.key === "Escape") {
      this.titleInputTarget.value = this.titleDisplayTarget.textContent.trim()
      this.titleInputTarget.blur()
    }
  }

  // ── Description ──

  editDescription() {
    if (this.hasDescriptionDisplayTarget && this.hasDescriptionEditTarget) {
      this.descriptionDisplayTarget.classList.add("hidden")
      this.descriptionEditTarget.classList.remove("hidden")
    }
  }

  cancelDescription() {
    if (this.hasDescriptionDisplayTarget && this.hasDescriptionEditTarget) {
      this.descriptionEditTarget.classList.add("hidden")
      this.descriptionDisplayTarget.classList.remove("hidden")
    }
  }

  connect() {
    this._remember = (event) => {
      const prop = event.target.closest?.("[data-card-prop]")?.dataset.cardProp
      if (prop) changedProp = prop
    }
    this.element.addEventListener("turbo:submit-start", this._remember)

    if (!changedProp) return
    const control = this.element.querySelector(`button[data-card-prop="${changedProp}"]`)
    changedProp = null
    control?.focus({ preventScroll: true })
  }

  disconnect() {
    this.element.removeEventListener("turbo:submit-start", this._remember)
  }

  setDueDate(event) {
    if (event.target.value) event.target.form.requestSubmit()
  }

  // ── Attachment upload ──

  submitAttachment(event) {
    event.target.form.requestSubmit()
    event.target.value = ""
  }

  // ── Private ──

  async _save(data) {
    await api(`/tools/${this.toolIdValue}/board/cards/${this.cardIdValue}`, "PATCH", { card: data })
    this.dispatch("saved")
  }
}
