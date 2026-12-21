import { Controller } from "@hotwired/stimulus"
import { tileOf } from "services/tile"
import { typing } from "services/typing"

const COMPOSER = "[data-mail-note-composer-target~='composer']"
const INPUT = "[data-mail-note-composer-target~='input']"
const unsentNotes = new WeakMap()
const closedByHand = new WeakSet()

function openComposersIn(scope) {
  return [...scope.querySelectorAll(COMPOSER)].filter((composer) => composer.id && !composer.hidden)
}

function rememberUnsentNotes(scope) {
  const notes = openComposersIn(scope).map((composer) => {
    closedByHand.delete(composer)
    const input = composer.querySelector(INPUT)
    return {
      id: composer.id,
      composer,
      text: input?.value ?? "",
      start: input?.selectionStart ?? 0,
      end: input?.selectionEnd ?? 0,
      focused: composer.contains(document.activeElement)
    }
  })
  if (notes.length > 0) unsentNotes.set(scope, notes)
}

function showComposer(scope, composer, open) {
  composer.hidden = !open
  composer.toggleAttribute("data-live-busy", open)
  scope.querySelector(`[aria-controls="${composer.id}"]`)?.setAttribute("aria-expanded", String(open))
}

// The server never sends a note open: one that is comes from Turbo's cache, as it was left
function closeCachedNotes(drawn) {
  if (!drawn) return

  for (const composer of openComposersIn(drawn)) {
    showComposer(drawn, composer, false)
    const input = composer.querySelector(INPUT)
    if (input) input.value = ""
  }
}

function keyboardIsFree(scope) {
  const focused = document.activeElement
  if (!focused || focused === document.body) return true
  return scope.contains(focused) && !focused.matches("input, textarea, select, [contenteditable]")
}

function putBackUnsentNotes(scope) {
  const notes = unsentNotes.get(scope)
  unsentNotes.delete(scope)
  if (!notes) return

  for (const note of notes) {
    const composer = scope.querySelector(`#${CSS.escape(note.id)}`)
    const input = composer?.querySelector(INPUT)
    if (!composer || !input) continue
    if (composer === note.composer && (!composer.hidden || closedByHand.has(composer))) continue

    showComposer(scope, composer, true)
    input.value = note.text
    input.setSelectionRange(note.start, note.end)
    if (note.focused && keyboardIsFree(scope)) input.focus({ preventScroll: true })
  }
}

document.addEventListener("turbo:before-render", (event) => {
  rememberUnsentNotes(document)
  closeCachedNotes(event.detail?.newBody)
})
document.addEventListener("turbo:render", () => putBackUnsentNotes(document))
document.addEventListener("turbo:before-frame-render", (event) => {
  rememberUnsentNotes(event.target)
  closeCachedNotes(event.detail?.newFrame)
})
document.addEventListener("turbo:frame-render", (event) => putBackUnsentNotes(event.target))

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
    closedByHand.add(this.composerTarget)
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
      closedByHand.add(this.composerTarget)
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
