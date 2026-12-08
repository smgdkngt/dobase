import { Controller } from "@hotwired/stimulus"
import { activeHeadingIndex, buildToc } from "services/document_toc"

export default class extends Controller {
  static targets = ["content", "scroller", "rail", "railList", "popover", "popoverList", "toggle"]

  connect() {
    this._headingElements = []
    this._lastSignature = null
    this._activeIndex = -1
    this._refreshFrame = null
    this._scrollFrame = null
    this._scrollElement = null

    this._scheduleRefresh = () => {
      if (this._refreshFrame) return
      this._refreshFrame = requestAnimationFrame(() => {
        this._refreshFrame = null
        this.refresh()
      })
    }

    this._onScroll = () => {
      if (this._scrollFrame) return
      this._scrollFrame = requestAnimationFrame(() => {
        this._scrollFrame = null
        this.updateActive()
      })
    }

    this._onEditorReady = () => {
      this._attachScroller()
      this.refresh()
    }

    if (this.hasContentTarget) {
      this._observer = new MutationObserver(this._scheduleRefresh)
      this._observer.observe(this.contentTarget, { childList: true, subtree: true, characterData: true })
      this.contentTarget.addEventListener("rhino-initialize", this._onEditorReady)
      this.contentTarget.addEventListener("rhino-change", this._scheduleRefresh)
    }

    this._keepElement = (event) => {
      if (this._drawnHere(event.target, [ "railList", "popoverList" ])) event.preventDefault()
    }
    this._keepAttribute = (event) => {
      const { attributeName } = event.detail
      if (event.target === this.element && attributeName === "data-has-toc") event.preventDefault()
      if (attributeName === "hidden" && this._drawnHere(event.target, [ "rail", "toggle" ])) event.preventDefault()
    }
    this.element.addEventListener("turbo:before-morph-element", this._keepElement)
    this.element.addEventListener("turbo:before-morph-attribute", this._keepAttribute)
    this.element.addEventListener("document-editor:synced", this._onEditorReady)
    this._attachScroller()
    this.refresh()
  }

  disconnect() {
    if (this._refreshFrame) cancelAnimationFrame(this._refreshFrame)
    if (this._scrollFrame) cancelAnimationFrame(this._scrollFrame)
    this._observer?.disconnect()
    this._scrollElement?.removeEventListener("scroll", this._onScroll)
    if (this.hasContentTarget) {
      this.contentTarget.removeEventListener("rhino-initialize", this._onEditorReady)
      this.contentTarget.removeEventListener("rhino-change", this._scheduleRefresh)
    }
    this.element.removeEventListener("document-editor:synced", this._onEditorReady)
    this.element.removeEventListener("turbo:before-morph-element", this._keepElement)
    this.element.removeEventListener("turbo:before-morph-attribute", this._keepAttribute)
  }

  _drawnHere(element, names) {
    return names.some((name) => this[`has${name[0].toUpperCase()}${name.slice(1)}Target`] && this[`${name}Target`] === element)
  }

  refresh() {
    if (!this.hasContentTarget) return

    const elements = Array.from(this.contentTarget.querySelectorAll("h1, h2, h3, h4"))
      .filter((element) => !element.hasAttribute("data-toc-ignore"))
    const entries = buildToc(elements.map((element) => ({
      level: Number(element.tagName.slice(1)),
      text: element.textContent || ""
    })))

    this._headingElements = entries.map((entry) => elements[entry.index])

    const signature = entries.map((entry) => `${entry.depth}:${entry.text}`).join("\n")
    if (signature !== this._lastSignature) {
      this._lastSignature = signature
      this._render(entries)
    }

    this.updateActive()
  }

  jump(event) {
    const index = Number(event.currentTarget.dataset.headingIndex)
    const heading = this._headingElements[index]
    if (!heading) return

    if (this.hasPopoverTarget && this.popoverTarget.matches(":popover-open")) {
      this.popoverTarget.hidePopover()
    }

    heading.scrollIntoView({ behavior: "smooth", block: "start" })
    this._setActive(index)
  }

  updateActive() {
    if (this._headingElements.length === 0) return

    this._attachScroller()
    const scrollerTop = this._scrollElement ? this._scrollElement.getBoundingClientRect().top : 0
    const offsets = this._headingElements.map((element) => element.getBoundingClientRect().top - scrollerTop)
    this._setActive(activeHeadingIndex(offsets))
  }

  _render(entries) {
    const visible = entries.length > 0
    if (this.hasRailTarget) this.railTarget.hidden = !visible
    if (this.hasToggleTarget) this.toggleTarget.hidden = !visible
    if (visible) this.element.setAttribute("data-has-toc", "")
    else this.element.removeAttribute("data-has-toc")

    const lists = [
      this.hasRailListTarget ? this.railListTarget : null,
      this.hasPopoverListTarget ? this.popoverListTarget : null
    ].filter(Boolean)

    lists.forEach((list) => {
      list.replaceChildren(...entries.map((entry, index) => this._buildItem(entry, index)))
    })
    this._activeIndex = -1
  }

  _buildItem(entry, index) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = "docs-toc-item"
    button.dataset.tocDepth = String(entry.depth)
    button.dataset.headingIndex = String(index)
    button.dataset.action = "click->document-toc#jump"
    button.textContent = entry.text
    return button
  }

  _setActive(index) {
    if (index === this._activeIndex) return
    this._activeIndex = index

    const lists = [
      this.hasRailListTarget ? this.railListTarget : null,
      this.hasPopoverListTarget ? this.popoverListTarget : null
    ].filter(Boolean)

    lists.forEach((list) => {
      list.querySelectorAll("[data-heading-index]").forEach((button) => {
        if (Number(button.dataset.headingIndex) === index) {
          button.setAttribute("aria-current", "location")
        } else {
          button.removeAttribute("aria-current")
        }
      })
    })
  }

  _attachScroller() {
    const scroller = this.hasScrollerTarget
      ? this.scrollerTarget
      : this.contentTarget?.shadowRoot?.querySelector("[part~='editor-wrapper']")
    if (!scroller || scroller === this._scrollElement) return

    this._scrollElement?.removeEventListener("scroll", this._onScroll)
    this._scrollElement = scroller
    this._scrollElement.addEventListener("scroll", this._onScroll, { passive: true })
  }
}
