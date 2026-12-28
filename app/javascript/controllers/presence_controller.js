import { Controller } from "@hotwired/stimulus"
import consumer from "channels/consumer"
import { audienceAriaLabel, facepileLayout, parseUserIds, recentlyReportedContext } from "services/presence"
import { wearLook } from "services/avatar"
import { _, digits } from "services/i18n"

// Who else is in this tool right now, and what they have open.
//
// Everyone announces themselves on arrival and every half minute after that.
// Anyone who hasn't been heard from in a minute and a half is dropped, so a
// browser that was closed without warning fades out instead of lingering. What
// someone has open is drawn twice: as a line under their face in the topbar,
// and as a ring around the card, item or file itself.
const HEARTBEAT_MS = 30000
const FORGET_AFTER_MS = 90000
// "Anna is typing" lasts this long after the last keystroke anyone heard
const TYPING_SHOWS_FOR_MS = 4000
// And a page says it at most this often while someone keeps typing
const TYPING_SAYS_EVERY_MS = 2000

export default class extends Controller {
  static targets = ["audience", "facepile", "privateLabel", "watchers", "typing"]
  static values = {
    toolId: Number,
    userId: Number,
    context: String,
    drawn: String
  }

  connect() {
    this.people = new Map()
    this.typists = new Map() // context -> Map(user id -> { name, until })
    // A page that opened straight onto a card said so before this controller
    // was here to hear it
    this.contextValue = this.contextValue || recentlyReportedContext()
    this.subscribe()
    this.heartbeat = setInterval(() => this.beat(), HEARTBEAT_MS)
    this._onContext = (event) => this.setContext(event.detail?.context)
    window.addEventListener("presence:context", this._onContext)
    // A morph refresh or a frame swap draws the page from the server again,
    // which takes the rings and faces with it
    this._onRedraw = () => this.render()
    this._keepThroughRefresh = this._keepThroughRefresh.bind(this)
    document.addEventListener("turbo:morph", this._onRedraw)
    document.addEventListener("turbo:frame-render", this._onRedraw)
    this.element.addEventListener("turbo:before-morph-attribute", this._keepThroughRefresh)
  }

  disconnect() {
    clearInterval(this.heartbeat)
    clearTimeout(this.typingSweep)
    window.removeEventListener("presence:context", this._onContext)
    document.removeEventListener("turbo:morph", this._onRedraw)
    document.removeEventListener("turbo:frame-render", this._onRedraw)
    this.element.removeEventListener("turbo:before-morph-attribute", this._keepThroughRefresh)
    this.channel?.unsubscribe()
    this.channel = null
  }

  subscribe() {
    this.lineWasDown = false
    this.channel = consumer.subscriptions.create(
      { channel: "PresenceChannel", tool_id: this.toolIdValue },
      {
        received: (data) => this.receive(data),
        connected: () => {
          this.listening = this.channel.confirmed = true
          // The first time, what changed since the page was drawn was said to nobody
          // here either: the server answers "changed" when something did
          this.announce({ hello: true, drawn: this.hasDrawnValue && !this.lineWasDown ? this.drawnValue : undefined })
          // Back after the line was down (a laptop that slept): what changed in the
          // meantime was said to nobody here. Kept here and not taken from Action Cable's
          // "reconnected": of all the subscriptions on the line it tells only the first.
          if (this.lineWasDown) this.dispatch("changed")
          this.lineWasDown = false
        },
        disconnected: () => {
          this.listening = this.channel.confirmed = false
          this.lineWasDown = true
        }
      }
    )
    this._joinConfirmedLine()
  }

  // The same tool in a second tile: the server has this subscription already and doesn't
  // confirm it again, so Action Cable would never say "connected", and go on asking
  _joinConfirmedLine() {
    const { identifier } = this.channel
    const others = consumer.subscriptions.findAll(identifier).filter((channel) => channel !== this.channel)
    if (!others.some((channel) => channel.confirmed)) return

    consumer.subscriptions.confirmSubscription(identifier)
    this.channel.connected()
  }

  // What this page is looking at, as a type and an id: "card:12", "board".
  // Pages say so by dispatching presence:context on the window.
  setContext(context) {
    const next = context || ""
    if (next === this.contextValue) return

    this.contextValue = next
    this.announce()
  }

  announce(options = {}) {
    this.channel?.perform("announce", { context: this.contextValue, hello: options.hello ? "1" : "", at: Date.now(), drawn: options.drawn })
  }

  beat() {
    this.announce()
    this.forgetTheQuiet()
  }

  receive(data) {
    // A sidebar somewhere asks who is on this tool; say so, as to a hello
    if (data.type === "roll_call") {
      this.answer()
      return
    }

    // Something in the tool changed (Tool#announce_change), which is for whoever
    // draws the page: live_controller.js
    if (data.type === "changed") {
      this.dispatch("changed", { detail: { by: data.by } })
      return
    }

    if (data.type === "room_participants") {
      window.dispatchEvent(new CustomEvent("presence:room-participants", {
        detail: { toolId: data.tool_id, participants: data.participants || [] }
      }))
      return
    }

    // Our own arrival tells us nothing we don't know
    if (!data.user || data.user.id === this.userIdValue) return

    switch (data.type) {
      case "here":
        // An older word from a page they have since left says nothing new, and
        // an undated one can't say it's newer than what we have
        if (this.people.get(data.user.id)?.at > (data.at || 0)) return
        this.people.set(data.user.id, { ...data.user, context: data.context, at: data.at, seenAt: Date.now() })
        if (data.hello) this.answer()
        break
      case "gone":
        this.people.delete(data.user.id)
        this.typists.forEach((people) => people.delete(data.user.id))
        break
      case "typing":
        this.heardTyping(data)
        return
      default:
        return
    }

    this.render()
  }

  answer() {
    this.channel?.perform("answer", { context: this.contextValue, at: Date.now() })
  }

  forgetTheQuiet() {
    const cutoff = Date.now() - FORGET_AFTER_MS
    let dropped = false

    this.people.forEach((person, id) => {
      if (person.seenAt < cutoff) {
        this.people.delete(id)
        dropped = true
      }
    })

    if (dropped) this.render()
  }

  render() {
    this.renderFacepile()
    this.renderItems()
    this.watchersTargets.forEach((slot) => this.renderWatchers(slot))
  }

  // Keystrokes in a comment box: data-action="keydown->presence#typing" with
  // data-presence-context-param="card:12" on the element around it
  typing(event) {
    const context = event.params.context
    const now = Date.now()
    if (!context || (this.lastTypingSent?.context === context && now - this.lastTypingSent.at < TYPING_SAYS_EVERY_MS)) return

    this.lastTypingSent = { context, at: now }
    this.channel?.perform("typing", { context })
  }

  heardTyping(data) {
    if (!data.context) return

    if (!this.typists.has(data.context)) this.typists.set(data.context, new Map())
    this.typists.get(data.context).set(data.user.id, { name: data.user.name, until: Date.now() + TYPING_SHOWS_FOR_MS })
    this.typingTargets.forEach((slot) => this.renderTyping(slot))

    clearTimeout(this.typingSweep)
    this.typingSweep = setTimeout(() => this.typingTargets.forEach((slot) => this.renderTyping(slot)), TYPING_SHOWS_FOR_MS + 100)
  }

  renderTyping(slot) {
    const now = Date.now()
    const people = this.typists.get(slot.dataset.presenceFor) || new Map()
    people.forEach((typist, id) => { if (typist.until < now) people.delete(id) })

    const names = Array.from(people.values()).map((typist) => typist.name)
    slot.textContent = names.length === 0 ? ""
      : names.length === 1 ? `${names[0]} is writing a comment…`
      : `${names.length} people are writing comments…`
    slot.hidden = names.length === 0
  }

  typingTargetConnected(slot) {
    if (this.typists) this.renderTyping(slot)
  }

  // A card or todo dialog arrives after the page does, fetched when it opens
  watchersTargetConnected(slot) {
    if (this.people) this.renderWatchers(slot)
  }

  // Inside an open card, todo or document: the others who have it open too
  renderWatchers(slot) {
    const people = Array.from(this.people.values())
      .filter((person) => person.context === slot.dataset.presenceFor)
      .sort((a, b) => a.name.localeCompare(b.name))

    slot.replaceChildren(...people.map((person) => this.faceFor(person)))
    if (people.length > 0) {
      const label = document.createElement("span")
      label.className = "presence-watchers-label"
      label.textContent = people.length === 1 ? `${people[0].name} is here too` : `${people.length} others are here too`
      slot.appendChild(label)
    }
    slot.hidden = people.length === 0
  }

  // A morph refresh puts back the server-rendered attributes (dimmed static
  // faces without presence-face, and the base audience label) before
  // turbo:morph re-runs render(). Keep those across the morph so lit faces
  // don't flicker dimmed.
  _keepThroughRefresh(event) {
    const { target, detail } = event
    if (this.hasAudienceTarget && target === this.audienceTarget && detail.attributeName === "aria-label" && this.people.size > 0) {
      event.preventDefault()
      return
    }
    if (!this.hasFacepileTarget || !this.facepileTarget.contains(target)) return
    if (detail.attributeName === "class" && target.dataset?.presenceUserId) {
      event.preventDefault()
    }
  }

  renderFacepile() {
    if (!this.hasFacepileTarget) return

    const pile = this.facepileTarget
    pile.querySelectorAll("[data-presence-dynamic]").forEach((el) => el.remove())

    const staticFaces = Array.from(pile.querySelectorAll("[data-presence-user-id]"))
    const staticIds = staticFaces.map((face) => Number(face.dataset.presenceUserId))
    const overflow = pile.querySelector("[data-presence-overflow]")
    const overflowIds = parseUserIds(overflow?.dataset.presenceUserIds)

    const { extraPeople, overflowRemaining, presentIds, presentNames, hasAny } = facepileLayout({
      staticIds,
      overflowIds,
      people: this.people.values()
    })

    staticFaces.forEach((face) => {
      const id = Number(face.dataset.presenceUserId)
      const present = presentIds.has(id)
      const name = face.dataset.presenceUserName || ""
      const label = present ? _("%{name} is here", { name }) : name
      face.classList.toggle("presence-face", present)
      face.title = label
      face.setAttribute("aria-label", label)
    })

    extraPeople.forEach((person) => {
      const face = this.faceFor(person)
      face.dataset.presenceDynamic = "true"
      overflow ? pile.insertBefore(face, overflow) : pile.appendChild(face)
    })

    if (overflow) {
      overflow.classList.toggle("hidden", overflowRemaining === 0)
      if (overflowRemaining > 0) overflow.textContent = `+${digits(overflowRemaining)}`
    }

    pile.classList.toggle("hidden", !hasAny)
    if (this.hasPrivateLabelTarget) {
      this.privateLabelTarget.classList.toggle("hidden", extraPeople.length > 0)
    }

    if (this.hasAudienceTarget) {
      const baseLabel = this.audienceTarget.dataset.presenceBaseLabel || ""
      const hereLabel = this.audienceTarget.dataset.presenceHereLabel || "Others here now"
      this.audienceTarget.setAttribute("aria-label", audienceAriaLabel({
        baseLabel,
        hereLabel,
        presentNames,
        separator: _(", ")
      }))
    }
  }

  faceFor(person) {
    const face = document.createElement("span")
    face.className = "presence-face avatar avatar-sm"
    const label = _("%{name} is here", { name: person.name })
    face.title = label
    face.setAttribute("aria-label", label)

    if (person.avatar_url) {
      const image = document.createElement("img")
      image.src = person.avatar_url
      image.alt = ""
      image.className = "w-full h-full object-cover"
      face.appendChild(image)
    } else {
      const initials = document.createElement("span")
      initials.textContent = person.initials
      face.appendChild(initials)
      wearLook(face, person.avatar_look)
    }

    return face
  }

  // A ring on the card, item or file someone else has open, with their initials
  // in the corner. Items say what they are with data-presence-item="card:12".
  renderItems() {
    const here = new Map()
    this.people.forEach((person) => {
      if (!person.context) return
      const at = here.get(person.context) || []
      at.push(person)
      here.set(person.context, at)
    })

    this.element.querySelectorAll("[data-presence-item]").forEach((item) => {
      const people = here.get(item.dataset.presenceItem)
      item.classList.toggle("presence-here", Boolean(people))
      const existing = item.querySelector("[data-presence-badge]")
      existing?.remove()
      if (!people) return

      const badge = document.createElement("span")
      badge.dataset.presenceBadge = ""
      badge.className = "presence-badge"
      badge.textContent = people.map((person) => person.initials).join(" ")
      badge.title = `${people.map((person) => person.name).join(", ")} ${people.length === 1 ? "is" : "are"} looking at this`
      item.appendChild(badge)
    })
  }
}
