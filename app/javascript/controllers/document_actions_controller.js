import { Controller } from "@hotwired/stimulus"
import { showFlash } from "services/flash"
import { _ } from "services/i18n"

export default class extends Controller {
  static targets = ["menu"]
  static values = { markdownUrl: String }

  connect() {
    this._onBeforePrint = () => this.markForPrint()
    this._onAfterPrint = () => this.clearPrintMark()
    window.addEventListener("beforeprint", this._onBeforePrint)
    window.addEventListener("afterprint", this._onAfterPrint)
  }

  disconnect() {
    window.removeEventListener("beforeprint", this._onBeforePrint)
    window.removeEventListener("afterprint", this._onAfterPrint)
    this.clearPrintMark()
  }

  onMenuToggle(event) {
    if (event.newState === "open") {
      this._flushEditor()
    }
  }

  closeMenu() {
    if (this.hasMenuTarget && this.menuTarget.matches(":popover-open")) {
      this.menuTarget.hidePopover()
    }
  }

  async copyMarkdown() {
    this.closeMenu()

    try {
      await Promise.all(this._flushEditor())
      const response = await fetch(this.markdownUrlValue, {
        headers: { "Accept": "text/markdown" }
      })
      if (!response.ok) throw new Error("fetch failed")

      const markdown = await response.text()
      if (!navigator.clipboard) throw new Error("clipboard unavailable")

      await navigator.clipboard.writeText(markdown)
      showFlash(_("Copied"), "notice")
    } catch {
      showFlash(_("Couldn't copy"))
    }
  }

  async download(event) {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) {
      this.closeMenu()
      return
    }

    const href = event.currentTarget.href
    this.closeMenu()

    const promises = this._flushEditor()
    if (promises.length === 0) return

    event.preventDefault()
    await Promise.all(promises)

    const link = document.createElement("a")
    link.href = href
    link.download = ""
    link.dataset.turbo = "false"
    link.style.display = "none"
    document.body.appendChild(link)
    link.click()
    link.remove()
  }

  print() {
    this.closeMenu()
    this._explicitPrint = true
    this._printableRoot()?.setAttribute("data-printing", "")
    window.print()
  }

  markForPrint() {
    if (this._explicitPrint) return
    if (document.querySelector("[data-printing]")) return

    const root = this._printableRoot()
    if (!root) return

    const allPrintables = document.querySelectorAll("[data-document-printable]")
    if (allPrintables.length === 1 || root.contains(document.activeElement)) {
      root.setAttribute("data-printing", "")
    }
  }

  clearPrintMark() {
    this._explicitPrint = false
    this._printableRoot()?.removeAttribute("data-printing")
  }

  _printableRoot() {
    return this.element.closest("[data-document-printable]")
  }

  _flushEditor() {
    const promises = []
    this.element.dispatchEvent(new CustomEvent("document-actions:flush", {
      bubbles: true,
      detail: { promises }
    }))
    return promises
  }
}
