import { Controller } from "@hotwired/stimulus"
import { tileOf } from "services/tile"
import { typing } from "services/typing"

const unsentNotes = new Map()

function forgetNotesNotOnThePage() {
  for (const id of [...unsentNotes.keys()]) {
    if (!document.getElementById(id)) unsentNotes.delete(id)
  }
}

export default class extends Controller {
  static targets = ["composer", "input", "trigger", "form", "submit"]

  connect() {
    this._tile = tileOf(this.element)
    this._scope = document
    this._onDocumentKeydown = this._handleDocumentKeydown.bind(this)
    this._scope.addEventListener("keydown", this._onDocumentKeydown, true)
    this._onBeforeDrawing = () => this.remember()
    this._onDrawn = () => this._restore()
    for (const name of ["turbo:submit-start", "turbo:before-render", "turbo:before-frame-render"]) {
      document.addEventListener(name, this._onBeforeDrawing)
    }
    for (const name of ["turbo:render", "turbo:morph", "turbo:frame-render"]) {
      document.addEventListener(name, this._onDrawn)
    }
    forgetNotesNotOnThePage()
  }

  disconnect() {
    this._scope?.removeEventListener("keydown", this._onDocumentKeydown, true)
    this._scope = null
    for (const name of ["turbo:submit-start", "turbo:before-render", "turbo:before-frame-render"]) {
      document.removeEventListener(name, this._onBeforeDrawing)
    }
    for (const name of ["turbo:render", "turbo:morph", "turbo:frame-render"]) {
      document.removeEventListener(name, this._onDrawn)
    }
  }

  composerTargetConnected() {
    this._restore()
  }

  remember() {
    if (!this.hasComposerTarget || !this.hasInputTarget || !this.composerTarget.id) return
    if (this.composerTarget.hidden) return

    const input = this.inputTarget
    unsentNotes.set(this.composerTarget.id, { text: input.value, start: input.selectionStart, end: input.selectionEnd })
  }

  _forget() {
    if (this.hasComposerTarget) unsentNotes.delete(this.composerTarget.id)
  }

  _restore() {
    forgetNotesNotOnThePage()
    if (!this.hasComposerTarget || !this.hasInputTarget) return

    const note = unsentNotes.get(this.composerTarget.id)
    if (!note) return

    this.composerTarget.hidden = false
    this.composerTarget.setAttribute("data-live-busy", "")
    if (this.hasTriggerTarget) this.triggerTarget.setAttribute("aria-expanded", "true")
    const input = this.inputTarget
    if (input.value !== note.text) input.value = note.text
    const focused = document.activeElement
    if (!focused || focused === document.body || focused === input) {
      input.focus({ preventScroll: true })
      input.setSelectionRange(note.start, note.end)
    }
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
    this._forget()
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

    this._forget()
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
