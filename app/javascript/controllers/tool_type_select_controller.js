import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["name"]

  select(event) {
    if (!this.hasNameTarget) return
    const defaultName = event.target.dataset.defaultName
    if (defaultName) this.nameTarget.placeholder = defaultName
  }
}
