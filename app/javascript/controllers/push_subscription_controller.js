import { Controller } from "@hotwired/stimulus"
import { browserPushCapability, currentSubscription, subscribeToPush, unsubscribeFromPush } from "services/web_push"
import { showFlash } from "services/flash"
import { _ } from "services/i18n"

export default class extends Controller {
  static targets = ["subscribe", "unsubscribe", "blocked", "iosHint", "unsupported"]
  static values = { refreshUrl: String }

  connect() {
    this.sync()
  }

  async sync() {
    const capability = browserPushCapability()
    this.hideAll()

    if (capability === "ios_needs_home_screen") {
      if (this.hasIosHintTarget) this.iosHintTarget.hidden = false
      return
    }
    if (capability === "unsupported" || capability === "disabled") {
      if (this.hasUnsupportedTarget) this.unsupportedTarget.hidden = false
      return
    }
    if (capability === "denied") {
      if (this.hasBlockedTarget) this.blockedTarget.hidden = false
      return
    }

    const existing = await currentSubscription()
    if (existing) {
      if (this.hasUnsubscribeTarget) this.unsubscribeTarget.hidden = false
    } else if (this.hasSubscribeTarget) {
      this.subscribeTarget.hidden = false
    }
  }

  async enable(event) {
    const button = event?.currentTarget
    if (button) button.disabled = true
    const result = await subscribeToPush()
    if (button) button.disabled = false

    if (result.ok) {
      this.refresh()
    } else if (result.status === "denied") {
      this.sync()
    } else {
      showFlash(_("Couldn't turn on push notifications. Try again."), "alert")
    }
  }

  async disable(event) {
    const button = event?.currentTarget
    if (button) button.disabled = true
    const result = await unsubscribeFromPush()
    if (button) button.disabled = false

    if (result.ok) {
      this.refresh()
    } else {
      showFlash(_("Couldn't turn off push notifications. Try again."), "alert")
    }
  }

  hideAll() {
    for (const target of ["subscribe", "unsubscribe", "blocked", "iosHint", "unsupported"]) {
      const hasProp = `has${target.charAt(0).toUpperCase()}${target.slice(1)}Target`
      if (this[hasProp]) this[`${target}Target`].hidden = true
    }
  }

  refresh() {
    const frame = this.element.closest("turbo-frame")
    if (frame && this.hasRefreshUrlValue) {
      frame.src = this.refreshUrlValue
    } else {
      this.sync()
    }
  }
}
