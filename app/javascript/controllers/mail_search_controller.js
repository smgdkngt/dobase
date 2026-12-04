import { Controller } from "@hotwired/stimulus"
import { hasOperator, insertOperator, toggleOperator } from "services/mail_search"

export default class extends Controller {
  static targets = ["form", "input", "panel", "chip"]

  connect() {
    this.sync()
  }

  disconnect() {
    this.close()
  }

  open() {
    this.sync()
    if (!this.hasPanelTarget || typeof this.panelTarget.showPopover !== "function") return
    if (!this.panelTarget.matches(":popover-open")) this.panelTarget.showPopover()
  }

  close() {
    if (!this.hasPanelTarget || typeof this.panelTarget.hidePopover !== "function") return
    if (this.panelTarget.matches(":popover-open")) this.panelTarget.hidePopover()
  }

  maybeClose(event) {
    if (event.relatedTarget && this.element.contains(event.relatedTarget)) return
    this.close()
  }

  keyed(event) {
    if (event.key !== "Escape") return
    if (!this.hasPanelTarget || !this.panelTarget.matches(":popover-open")) return

    this.close()
    if (this.panelTarget.contains(event.target)) {
      event.preventDefault()
      this.inputTarget.focus()
    }
  }

  keepFocus(event) {
    event.preventDefault()
  }

  pick(event) {
    const button = event.currentTarget
    const operator = button.dataset.operator
    const mode = button.dataset.mode
    const edit = mode === "toggle"
      ? toggleOperator(this.inputTarget.value, operator)
      : insertOperator(this.inputTarget.value, operator)

    this.inputTarget.value = edit.value
    this.sync()

    if (edit.submit) {
      this.close()
      this.formTarget.requestSubmit()
    } else {
      this.inputTarget.focus()
      this.inputTarget.setSelectionRange(edit.caret, edit.caret)
    }
  }

  sync() {
    if (!this.hasInputTarget) return
    const query = this.inputTarget.value
    for (const chip of this.chipTargets) {
      chip.setAttribute("aria-pressed", String(hasOperator(query, chip.dataset.operator || "")))
    }
  }
}
