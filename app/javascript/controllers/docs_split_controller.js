import { Controller } from "@hotwired/stimulus"

const STEP = 80
const PAGE = 0.85
const PRESSABLE = "a[href], button:not([disabled]), summary, [tabindex]:not([tabindex='-1'])"

export default class extends Controller {
  static targets = ["list", "reader", "current"]

  connect() {
    if (this.hasCurrentTarget && this.besideEachOther) this.currentTarget.scrollIntoView({ block: "nearest" })
  }

  pastTheEdge(event) {
    if (event.detail?.side !== "left" || event.defaultPrevented || !this.besideEachOther) return
    if (!event.target.contains?.(this.element) || this.listTarget.contains(document.activeElement)) return

    event.preventDefault()
    this.backToTheList()
  }

  fromTheList(event) {
    if (event.key !== "ArrowRight" || this.modified(event) || !this.besideEachOther) return
    if (!event.target.matches?.("[data-arrow-keys-target~='item']")) return

    event.preventDefault()
    this.readerTarget.focus({ preventScroll: true })
  }

  inTheReader(event) {
    if (event.target !== this.readerTarget || this.modified(event)) return

    const reader = this.readerTarget
    const scroll = {
      ArrowDown: () => reader.scrollBy({ top: STEP }),
      ArrowUp: () => reader.scrollBy({ top: -STEP }),
      PageDown: () => reader.scrollBy({ top: reader.clientHeight * PAGE }),
      PageUp: () => reader.scrollBy({ top: -reader.clientHeight * PAGE }),
      " ": () => reader.scrollBy({ top: (event.shiftKey ? -1 : 1) * reader.clientHeight * PAGE }),
      Home: () => reader.scrollTo({ top: 0 }),
      End: () => reader.scrollTo({ top: reader.scrollHeight }),
      ArrowLeft: () => this.backToTheList(),
      ArrowRight: () => this.intoTheText()
    }[event.key]
    if (!scroll || (event.shiftKey && event.key !== " ")) return

    event.preventDefault()
    scroll()
  }

  backToTheList() {
    if (!this.besideEachOther) return

    const row = this.hasCurrentTarget ? this.currentTarget : this.listTarget.querySelector("[data-arrow-keys-target~='item']")
    row?.focus({ preventScroll: true })
    row?.scrollIntoView({ block: "nearest" })
  }

  intoTheText() {
    const reader = this.readerTarget
    const bounds = reader.getBoundingClientRect()
    const inSight = Array.from(reader.querySelectorAll(PRESSABLE)).find((element) => {
      const box = element.getBoundingClientRect()
      return box.width > 4 && box.height > 4 && box.bottom > bounds.top && box.top < bounds.bottom
    })
    inSight?.focus()
  }

  modified(event) {
    return event.altKey || event.ctrlKey || event.metaKey || event.defaultPrevented
  }

  get besideEachOther() {
    return this.hasListTarget && this.hasReaderTarget && this.listTarget.getClientRects().length > 0 && this.readerTarget.getClientRects().length > 0
  }
}
