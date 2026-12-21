import { Controller } from "@hotwired/stimulus"
import { tileOf } from "services/tile"
import { typing } from "services/typing"

export default class extends Controller {
  static targets = ["composer", "input", "trigger", "form", "submit"]

  connect() {
    this._tile = tileOf(this.element)
    this._scope = document
    this._onDocumentKeydown = this._handleDocumentKeydown.bind(this)
    this._scope.addEventListener("keydown", this._onDocumentKeydown, true)
  }

  disconnect() {
    this._scope?.removeEventListener("keydown", this._onDocumentKeydown, true)
    this._scope = null
  }

  composerTargetConnected(composer) {
    if (composer.hidden) return

    if (this.hasTriggerTarget) this.triggerTarget.setAttribute("aria-expanded", "true")
    const focused = document.activeElement
    if (this.hasInputTarget && (!focused || focused === document.body)) this.inputTarget.focus({ preventScroll: true })
  }

  triggerTargetConnected(trigger) {
    if (this.hasComposerTarget && !this.composerTarget.hidden) trigger.setAttribute("aria-expanded", "true")
  }

  keepExpanded(event) {
    if (event.detail?.attributeName !== "aria-expanded") return
    if (this.hasComposerTarget && !this.composerTarget.hidden) event.preventDefault()
  }

  toggle() {
    if (!this.hasComposerTarget) return

    if (this.composerTarget.hidden) {
      this.open()
    } else {
      this.close()
    }
  }

  open() {
    if (!this.hasComposerTarget) return

    this.composerTarget.hidden = false
    this.composerTarget.setAttribute("data-live-busy", "")
    if (this.hasTriggerTarget) this.triggerTarget.setAttribute("aria-expanded", "true")
    const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches
    this.composerTarget.scrollIntoView({ block: "nearest", behavior: reduceMotion ? "auto" : "smooth" })
    if (this.hasInputTarget) this.inputTarget.focus({ preventScroll: true })
  }

  close() {
    if (!this.hasComposerTarget) return

    const focusedInside = this.composerTarget.contains(document.activeElement)
    if (this.hasInputTarget) this.inputTarget.value = ""
    this.composerTarget.hidden = true
    this.composerTarget.removeAttribute("data-live-busy")
    if (this.hasTriggerTarget) {
      this.triggerTarget.setAttribute("aria-expanded", "false")
      if (focusedInside) this.triggerTarget.focus({ preventScroll: true })
    }
  }

  keyed(event) {
    if (event.key === "Escape") {
      event.preventDefault()
      event.stopPropagation()
      this.close()
      return
    }

    if (event.key === "Enter" && (event.metaKey || event.ctrlKey) && !event.altKey && !event.shiftKey && !event.isComposing) {
      event.preventDefault()
      event.stopPropagation()
      if (this.hasFormTarget && this.hasInputTarget && this.inputTarget.value.trim().length > 0) {
        this.formTarget.requestSubmit(this.hasSubmitTarget ? this.submitTarget : undefined)
      }
    }
  }

  // A note of nothing but spaces isn't sent: the server would refuse it and the field be emptied
  checkBlank(event) {
    if (this.hasInputTarget && this.inputTarget.value.trim().length === 0) {
      event.preventDefault()
      this.inputTarget.focus()
    }
  }

  submitted(event) {
    if (!event.detail?.success) return

    if (this.hasInputTarget) this.inputTarget.value = ""
    if (this.hasComposerTarget) {
      this.composerTarget.hidden = true
      this.composerTarget.removeAttribute("data-live-busy")
      }
    if (this.hasTriggerTarget) this.triggerTarget.setAttribute("aria-expanded", "false")
  }

  _handleDocumentKeydown(event) {
    if (event.key !== "Escape" || event.defaultPrevented || !this.hasComposerTarget || this.composerTarget.hidden) return
    if (this.composerTarget.contains(event.target)) return
    if (typing(event)) return
    if (document.querySelector("dialog[open]:not([data-docked]), :popover-open")) return
    if (this._tile && !this._tile.contains(document.activeElement)) return

    event.preventDefault()
    event.stopPropagation()
    this.close()
  }
}
