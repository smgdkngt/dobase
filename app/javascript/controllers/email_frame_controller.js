import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["frame", "banner", "card"]
  static values = { imagesUrl: String }

  connect() {
    this._keepThroughRefresh = this._keepThroughRefresh.bind(this)
    this.element.addEventListener("turbo:before-morph-attribute", this._keepThroughRefresh)
  }

  disconnect() {
    this.element.removeEventListener("turbo:before-morph-attribute", this._keepThroughRefresh)
  }

  frameTargetConnected(iframe) {
    this.loadHandler = () => this.resize(iframe)
    iframe.addEventListener("load", this.loadHandler)
    this._waitForDocument(iframe)
  }

  frameTargetDisconnected(iframe) {
    this._stopWaiting()
    if (this.loadHandler) {
      iframe.removeEventListener("load", this.loadHandler)
    }
    if (this.observer) {
      this.observer.disconnect()
      this.observer = null
    }
  }

  // The banner is hidden rather than removed: a morph refresh matches elements by their
  // place, and with one gone it would take the frame for the banner and build a new frame
  async showImages() {
    const url = this.imagesUrlValue
    if (!url || this._loading || this.showingImages) return

    this._loading = true
    try {
      const response = await fetch(url, { headers: { Accept: "application/json" } })
      if (!response.ok) return

      const { srcdoc } = await response.json()
      if (!srcdoc || !this.element.isConnected || this.imagesUrlValue !== url || !this.hasFrameTarget) return

      const previousDoc = this.frameTarget.contentDocument
      this.frameTarget.srcdoc = srcdoc
      this._shown = url
      this._waitForDocument(this.frameTarget, previousDoc)

      if (this.hasBannerTarget) this.bannerTarget.hidden = true
    } catch {
      return
    } finally {
      this._loading = false
    }
  }

  _waitForDocument(iframe, previousDoc = null) {
    this._stopWaiting()
    this._previousDoc = previousDoc
    const check = () => {
      const doc = iframe.contentDocument
      if (doc && doc !== this._previousDoc && doc.URL === "about:srcdoc" && doc.readyState !== "loading" && doc.body) {
        this.resize(iframe)
        return
      }
      this._pollId = requestAnimationFrame(check)
    }
    check()
  }

  _stopWaiting() {
    if (this._pollId != null) {
      cancelAnimationFrame(this._pollId)
      this._pollId = null
    }
    this._previousDoc = null
  }

  // Only for the same email: after a refresh this frame can hold another message of the
  // conversation
  get showingImages() {
    return Boolean(this._shown) && this._shown === this.imagesUrlValue
  }

  // A morph refresh (the mail page's own every minute, or after starring) puts back what
  // the server drew: a frame without a height on a white card, without the images the
  // reader asked for and with the banner. The height and the card's colour stay as they
  // are: a frame that has no height for a moment scrolls a long mail back to its top.
  _keepThroughRefresh(event) {
    const target = event.target.dataset.emailFrameTarget
    const attribute = event.detail.attributeName

    if (attribute === "style" && (target === "frame" || target === "card")) return event.preventDefault()

    const kept = { frame: "srcdoc", banner: "hidden" }[target]
    if (kept && kept === attribute && this.showingImages) event.preventDefault()
  }

  // In dark mode and in a theme the email sits on a white card with a margin. An email
  // that paints its own page (a newsletter on grey, a mail in a dark theme) would show
  // that card as a white rim around it, so the card takes the email's page colour.
  _wearPageColor(doc) {
    if (!this.hasCardTarget) return

    const color = this._pageColor(doc)
    this.cardTarget.style.backgroundColor = color && color !== "rgb(255, 255, 255)" ? color : ""
  }

  // The colour an email reaches its edges in: its body's, or that of the wrapper around
  // everything in it, which is where most emails put it (a table as wide as the page)
  _pageColor(doc) {
    const painted = (element) => {
      const color = doc.defaultView.getComputedStyle(element).backgroundColor
      return /^rgba?\(.*, 0\)$|^transparent$/.test(color) ? null : color
    }

    let color = painted(doc.documentElement)
    let element = doc.body
    for (let depth = 0; element && depth < 5; depth++) {
      color = painted(element) || color
      const shown = Array.from(element.children).filter(child => child.offsetHeight > 0)
      if (shown.length !== 1 || shown[0].offsetWidth < doc.body.clientWidth * 0.95) break
      element = shown[0]
    }
    return color
  }

  resize(iframe) {
    try {
      const doc = iframe.contentDocument
      if (!doc || !doc.body) return
      if (doc !== this._previousDoc) this._stopWaiting()

      // The frame is as high as its mail, so the mail never scrolls down in it: the page
      // around it does. Left to itself the frame would get a scrollbar down its side now
      // and then, which takes width, which wraps the mail anew, which changes its height.
      doc.documentElement.style.overflowY = "hidden"

      // A mail wider than the frame gets a scrollbar under it, which lies over the mail's
      // last lines unless the frame is that much higher (nothing where scrollbars float
      // over the page). Without it a mail that wraps a line more when it is a scrollbar
      // narrower went on changing between two heights for as long as it was open.
      const update = () => {
        const scrollbar = doc.defaultView.innerHeight - doc.documentElement.clientHeight
        const height = doc.documentElement.scrollHeight + Math.max(scrollbar, 0)
        if (height > 0) {
          iframe.style.height = `${height}px`
        }
      }

      update()
      this._wearPageColor(doc)

      if (this.observer) this.observer.disconnect()
      this.observer = new ResizeObserver(update)
      this.observer.observe(doc.body)
    } catch (e) {
      this._stopWaiting()
      iframe.style.height = "400px"
    }
  }
}
