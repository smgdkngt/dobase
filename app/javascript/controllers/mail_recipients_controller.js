import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["more", "overflow"]
  static values = { expanded: Boolean }

  connect() {
    this._afterMorph = this._afterMorph.bind(this)
    this._keepThroughRefresh = this._keepThroughRefresh.bind(this)
    this.element.addEventListener("turbo:morph-element", this._afterMorph)
    this.element.addEventListener("turbo:before-morph-attribute", this._keepThroughRefresh)
  }

  disconnect() {
    this.element.removeEventListener("turbo:morph-element", this._afterMorph)
    this.element.removeEventListener("turbo:before-morph-attribute", this._keepThroughRefresh)
  }

  expand(event) {
    this.expandedValue = true
    this._expanded = true
    if (this.hasMoreTarget) this.moreTarget.setAttribute("aria-expanded", "true")
    if (event.detail === 0) {
      this.overflowTargets.find(element => element.querySelector("a[href]"))?.querySelector("a[href]")?.focus()
    }
  }

  follow(event) {
    const selection = window.getSelection()
    if (selection && !selection.isCollapsed && selection.toString().length > 0 && selection.containsNode(event.currentTarget, true)) {
      event.preventDefault()
    }
  }

  _afterMorph(event) {
    if (event.target !== this.element) return

    if (this._expanded) {
      this.expandedValue = true
      if (this.hasMoreTarget) this.moreTarget.setAttribute("aria-expanded", "true")
    }
  }

  _keepThroughRefresh(event) {
    if (!this._expanded) return

    const { target, detail } = event
    if (target === this.element && detail.attributeName === `data-${this.identifier}-expanded-value`) {
      event.preventDefault()
    }
    if (this.hasMoreTarget && target === this.moreTarget && detail.attributeName === "aria-expanded") {
      event.preventDefault()
    }
  }
}
