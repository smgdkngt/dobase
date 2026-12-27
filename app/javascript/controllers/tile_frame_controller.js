import { Controller } from "@hotwired/stimulus"
import { eventToHotkeyString, normalizeHotkey } from "@github/hotkey"
import { typing } from "services/typing"
import { showFlash } from "services/flash"
import { opensAsTile } from "services/tool_frame"

// On a tool's page that is a tile in the workspace's own page (layouts/tile_frame,
// workspace_controller.js#inThisPage). What tile_page_controller.js does for a tile
// that is a document of its own, as far as a part of a page needs it: it says where
// the page is and what it is called, that the keyboard or a click got here, and
// when Escape has nothing left to let go of.
//
// What a document has to itself, a tile shares with the others on the page:
// - the page's shortcuts (data-hotkey) only work while the keyboard is in this tile;
// - its entries for the shortcuts dialog and the launcher are put there while it is
//   the tile you are in;
// - a link that would put its address in the window's (data-turbo-action) doesn't;
// - a frame inside the page whose address is the page's (a mailbox's open
//   conversation: data-turbo-action on the frame) makes it the tile's address
//   instead, so the tile comes back with that conversation and is drawn again with it.
export default class extends Controller {
  static targets = [ "shortcuts", "actions", "flash" ]
  static values = { title: String }

  connect() {
    this.frame = this.element.closest(".tile-frame")
    this.listening = new AbortController()
    const options = { signal: this.listening.signal }
    this.element.addEventListener("focusin", () => this.arrived(false), options)
    this.element.addEventListener("pointerdown", () => this.arrived(true), { ...options, capture: true })
    // (on the document: a key pressed while the keyboard was nowhere is this tile's
    // too, once the workspace has put the keyboard back in it)
    document.addEventListener("keydown", (event) => this.keyed(event), options)
    window.addEventListener("keydown", (event) => this.escaped(event), options)
    this.element.addEventListener("click", (event) => this.clicked(event), { ...options, capture: true })
    this.element.addEventListener("turbo:frame-load", (event) => this.wentOn(event), options)
    // The page took something out of its address (services/tile.js#forgetInAddress)
    this.frame.addEventListener("tile:address", () => this.report(), options)
    this.frame.addEventListener("turbo:frame-render", () => this.keepAddressesHere(), options)
    this.keepAddressesHere()
    // The keyboard was put in this tile before its page was there
    if (document.activeElement === this.frame) this.element.focus({ preventScroll: true })
    this.report()
    if (this.frame.closest("[data-focused]")) this.offer()
  }

  clicked(event) {
    event.target.closest?.("[data-turbo-action]")?.removeAttribute("data-turbo-action")
    // Alt and a click on a link to a page of a tool: that page in a tile of its own
    if (!event.altKey || event.metaKey || event.ctrlKey || event.shiftKey || event.button !== 0) return

    const link = event.target.closest?.("a[href]")
    if (!link || !opensAsTile(link)) return

    event.preventDefault()
    event.stopPropagation()
    this.say("open", { url: link.href })
  }

  // Frames in the page that would write their address into the window's
  keepAddressesHere() {
    for (const inner of this.element.querySelectorAll("turbo-frame[data-turbo-action]")) {
      inner.removeAttribute("data-turbo-action")
      inner.dataset.tileAddress = ""
    }
  }

  // One of those went somewhere: that is where the tile is now. The tile's frame
  // takes the address without loading it, so drawing the tile again draws this.
  wentOn(event) {
    const inner = event.target
    if (inner === this.frame || !("tileAddress" in (inner.dataset || {})) || !inner.src) return

    const delegate = this.frame.delegate
    if (delegate && "sourceURL" in delegate) delegate.sourceURL = inner.src
    this.report()
  }

  disconnect() {
    this.listening.abort()
    this.withdraw()
  }

  titleValueChanged() {
    if (this.frame) this.report()
  }

  // What the page has to tell after a form (a notice, what went wrong) is shown the
  // way the page around the tiles shows its own
  flashTargetConnected(message) {
    // Its Undo button undoes in this tile, which the answer is drawn in. (Asked for here:
    // of a page that is new in the tile, this is called before connect)
    const undo = message.content.querySelector("[data-flash-undo]")
    if (undo instanceof HTMLFormElement) {
      undo.remove()
      undo.dataset.turboFrame = this.element.closest(".tile-frame").id
    }
    showFlash(message.content.textContent.trim(), message.dataset.kind === "notice" ? "notice" : "alert", { undo })
    message.remove()
  }

  report() {
    this.say("location", { url: this.frame.getAttribute("src"), title: this.titleValue })
  }

  arrived(pointer) {
    this.say("focus", { pointer })
    this.offer()
  }

  // This tile's entries in the shortcuts dialog and the launcher of the page around
  // it, in place of those of the tile that was there before
  offer() {
    for (const [ holder, entries ] of this.holders) {
      if (holder.dataset.tile === this.frame.id || !entries) continue

      holder.replaceChildren(entries.content.cloneNode(true))
      holder.dataset.tile = this.frame.id
    }
  }

  withdraw() {
    for (const [ holder ] of this.holders) {
      if (holder.dataset.tile !== this.frame.id) continue

      holder.replaceChildren()
      delete holder.dataset.tile
    }
  }

  get holders() {
    return [
      [ document.querySelector("[data-tile-shortcuts]"), this.hasShortcutsTarget && this.shortcutsTarget ],
      [ document.querySelector("[data-tile-actions]"), this.hasActionsTarget && this.actionsTarget ]
    ].filter(([ holder ]) => holder)
  }

  // Escape lets go of one thing at a time. A dialog or a menu closes by itself, and
  // a view that had something to let go of took the key before it got here. Then
  // the keyboard leaves what it is on, and with nothing left it leaves the tool:
  // it is on the tile then (workspace_controller.js)
  escaped(event) {
    if (event.key !== "Escape" || !this.element.contains(document.activeElement)) return
    if (event.defaultPrevented || typing(event)) return
    if (document.querySelector("dialog[open]:not([data-docked]), :popover-open")) return

    event.preventDefault()
    document.activeElement === this.element ? this.say("escape") : this.element.focus({ preventScroll: true })
  }

  keyed(event) {
    if (!this.element.contains(document.activeElement)) return
    if (event.defaultPrevented || typing(event) || event.key === "Escape") return

    const pressed = eventToHotkeyString(event)
    const shortcut = Array.from(this.element.querySelectorAll("[data-hotkey]")).find((element) => element.dataset.hotkey.split(/(?<!\+),/).some((key) => normalizeHotkey(key) === pressed))
    if (!shortcut) return

    event.preventDefault()
    shortcut.matches("input, textarea, [contenteditable]") ? shortcut.focus() : shortcut.click()
  }

  say(what, details = {}) {
    this.element.dispatchEvent(new CustomEvent("tile:message", { bubbles: true, detail: { tile: what, ...details } }))
  }
}
