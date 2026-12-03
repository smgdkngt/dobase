import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["email", "passwordField", "password"]
  static values = { original: String }

  connect() {
    this.toggle()
  }

  toggle() {
    if (!this.hasPasswordFieldTarget) return

    const current = this.emailTarget.value.trim().toLowerCase()
    const changed = current !== this.originalValue.trim().toLowerCase()
    this.passwordFieldTarget.classList.toggle("hidden", !changed)
    if (this.hasPasswordTarget) {
      this.passwordTarget.required = changed
      if (!changed) this.passwordTarget.value = ""
    }
  }
}
