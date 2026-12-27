import { Controller } from "@hotwired/stimulus"
import { formatFileSize } from "services/file_size"
import { api } from "services/api"
import consumer from "channels/consumer"
import { play, unseen } from "services/sound"
import { drawnScale, forgetInAddress, openPage } from "services/tile"
import { _, n_ } from "services/i18n"
import { clipboardFiles, droppedFiles, isExternalFileDrag, mergeFiles } from "services/chat_files"
import { catchUpSteps, everythingFrom } from "services/chat_catch_up"
import { refresher } from "services/live"

// How long a page of missed messages may take to come, and how often and how soon it is
// asked for again when it didn't
const CATCH_UP_TIMEOUT_MS = 10000
const CATCH_UP_TRIES = 5
const CATCH_UP_AGAIN_MS = 5000

export default class extends Controller {
  static targets = ["line", "messages", "typingIndicator", "fileInput", "filePreview", "form", "replyPreview", "replyToId", "replyAuthor", "replyContent", "imagePreviewTemplate", "filePreviewTemplate", "olderMessages", "olderMessagesTrigger", "olderMessagesPlaceholder", "unreadDivider", "newMessagesPill", "newMessagesLabel"]
  static values = { chatId: Number, userId: Number, readUrl: String, canModerate: Boolean, found: Number, messagesUrl: String, endsEarly: Boolean }

  connect() {
    this.selectedFiles = []
    this.objectUrls = []
    this.typingUsers = new Map()
    this.typingTimeout = null
    this.isTyping = false
    this.markAsReadPending = false
    this.loadingOlder = false
    this.unseenNewCount = 0
    this.unreadAnchor = null
    this.internalDrag = false
    this.catchingUp = null
    this.missed = refresher({ draw: () => this.catchUp(), busy: () => Boolean(this.catchingUp) })

    this.boundTurboRender = this.handleTurboRender.bind(this)
    document.addEventListener("turbo:before-stream-render", this.boundTurboRender)
    // Keep the bound function: removeEventListener needs the same one, or
    // every connect would leave another window listener behind.
    this.boundMarkAsRead = () => this.markAsRead()
    window.addEventListener("focus", this.boundMarkAsRead)

    this.boundDragStart = () => { this.internalDrag = true }
    this.boundDragEnd = () => { this.internalDrag = false }
    document.addEventListener("dragstart", this.boundDragStart, true)
    document.addEventListener("dragend", this.boundDragEnd, true)
    document.addEventListener("drop", this.boundDragEnd)

    this.boundPaste = this.handlePaste.bind(this)
    this.boundDragOver = this.handleDragOver.bind(this)
    this.boundDragLeave = this.handleDragLeave.bind(this)
    this.boundDrop = this.handleDrop.bind(this)
    this.element.addEventListener("paste", this.boundPaste, true)
    this.element.addEventListener("dragover", this.boundDragOver, true)
    this.element.addEventListener("dragleave", this.boundDragLeave, true)
    this.element.addEventListener("drop", this.boundDrop, true)

    this.setupActionCable()
    this.scrollToBottom()
    this.stayAtNewestMessage()
    if (this.foundValue) this.showFound()
    else if (this.hasUnreadDividerTarget) this.showUnreadDivider()
    this.markAsRead()
  }

  disconnect() {
    document.removeEventListener("turbo:before-stream-render", this.boundTurboRender)
    window.removeEventListener("focus", this.boundMarkAsRead)
    document.removeEventListener("dragstart", this.boundDragStart, true)
    document.removeEventListener("dragend", this.boundDragEnd, true)
    document.removeEventListener("drop", this.boundDragEnd)
    this.internalDrag = false
    this.element.removeEventListener("paste", this.boundPaste, true)
    this.element.removeEventListener("dragover", this.boundDragOver, true)
    this.element.removeEventListener("dragleave", this.boundDragLeave, true)
    this.element.removeEventListener("drop", this.boundDrop, true)
    this.element.removeAttribute("data-file-drop-over")
    this.revokeObjectUrls()
    this.channel?.unsubscribe()
    this.topObserver?.disconnect()
    this.topObserver = null
    this.settling?.disconnect()
    clearTimeout(this.holdingFound)
    clearTimeout(this.holdingUnread)
    clearTimeout(this.catchingUpAgain)
    this.missed.stop()
    this.asking?.abort()
    if (this.hasMessagesTarget) this.messagesTarget.removeEventListener("scroll", this.boundScrolled)
    if (this.typingTimeout) clearTimeout(this.typingTimeout)
  }

  // Older messages
  //
  // Reaching the top asks for the page before the oldest message showing, by
  // clicking the same link a reader can click. The trigger is replaced by every
  // page that arrives, so it's watched through its target callbacks.
  olderMessagesTriggerTargetConnected(trigger) {
    if (!this.hasMessagesTarget) return

    this.topObserver ||= new IntersectionObserver(
      entries => entries.forEach(entry => { if (entry.isIntersecting) this.loadOlderMessages() }),
      { root: this.messagesTarget, rootMargin: "200px 0px 0px 0px" }
    )
    this.topObserver.observe(trigger)
  }

  olderMessagesTriggerTargetDisconnected(trigger) {
    this.topObserver?.unobserve(trigger)
  }

  loadOlderMessages() {
    if (this.loadingOlder || !this.hasOlderMessagesTriggerTarget) return
    this.olderMessagesTriggerTarget.click()
  }

  // Clicking the trigger (by hand or from the observer) swaps it for a
  // placeholder, so the wait reads as the messages that are on their way.
  loadingOlderMessages() {
    this.loadingOlder = true
    if (this.hasOlderMessagesTriggerTarget) this.olderMessagesTriggerTarget.hidden = true
    if (this.hasOlderMessagesPlaceholderTarget) this.olderMessagesPlaceholderTarget.hidden = false
  }

  // ActionCable
  setupActionCable() {
    this.channel = consumer.subscriptions.create(
      { channel: "ChatChannel", chat_id: this.chatIdValue },
      {
        received: (data) => this.handleChannelMessage(data),
        connected: () => setTimeout(() => this.channel.perform("request_presence"), 500),
        disconnected: () => {}
      }
    )
  }

  handleChannelMessage(data) {
    // Presence is counted per server process, so one of our own tabs closing on
    // another process can mark us offline while we're still here. Say hello
    // again rather than letting everyone else think we left.
    if (data.type === "presence" && data.status === "offline" && data.user_id === this.userIdValue) {
      this.channel?.perform("announce_presence")
    }

    if (data.user_id === this.userIdValue) return

    switch (data.type) {
      case "typing":
        this.typingUsers.set(data.user_id, data.user_name)
        this.updateTypingIndicator()
        setTimeout(() => {
          this.typingUsers.delete(data.user_id)
          this.updateTypingIndicator()
        }, 3000)
        break
      case "stop_typing":
        this.typingUsers.delete(data.user_id)
        this.updateTypingIndicator()
        break
      case "presence":
        // Answer a newcomer's hello, so they see who was already here
        if (data.status === "online" && data.hello) this.channel?.perform("announce_presence")
        if (data.status === "offline") {
          this.typingUsers.delete(data.user_id)
          this.updateTypingIndicator()
        }
        break
    }
  }

  updateTypingIndicator() {
    if (!this.hasTypingIndicatorTarget) return

    const names = Array.from(this.typingUsers.values())
    const follow = this.atNewestMessage
    this.typingIndicatorTarget.classList.toggle("hidden", names.length === 0)

    if (names.length > 0) {
      const text = names.length === 1 ? `${names[0]} is typing...`
        : names.length === 2 ? `${names[0]} and ${names[1]} are typing...`
        : `${names.length} people are typing...`
      this.typingIndicatorTarget.querySelector("[data-typing-text]").textContent = text
      if (follow) this.scrollToBottom()
    }
  }

  typing() {
    if (!this.channel || this.isTyping) return
    this.isTyping = true
    this.channel.perform("typing")
    if (this.typingTimeout) clearTimeout(this.typingTimeout)
    this.typingTimeout = setTimeout(() => this.stopTyping(), 2000)
  }

  stopTyping() {
    if (!this.channel || !this.isTyping) return
    this.isTyping = false
    this.channel.perform("stop_typing")
  }

  // What was missed while the line was down
  //
  // Messages come over Turbo's own line, not over the one ChatChannel is on. Turbo marks
  // its element "connected" while it hears its stream; the mark coming a second time is
  // a line that was down, and what was said meanwhile was said to nobody here.
  lineTargetConnected(line) {
    let heardBefore = line.hasAttribute("connected")
    this.lineWatcher?.disconnect()
    this.lineWatcher = new MutationObserver(() => {
      if (!line.hasAttribute("connected")) return
      if (heardBefore) {
        this.catchUpTries = 0
        this.missed.changed()
      }
      heardBefore = true
    })
    this.lineWatcher.observe(line, { attributeFilter: ["connected"] })
  }

  lineTargetDisconnected(line) {
    if (!this.hasLineTarget || this.lineTarget === line) this.lineWatcher?.disconnect()
  }

  // The messages on the page and everything after them are asked for again and laid beside
  // what is here. What comes over the line in the meantime waits (handleTurboRender): it
  // may be newer than the answer, which would then put back what was just changed.
  catchUp() {
    if (!this.hasMessagesTarget) return

    clearTimeout(this.catchingUpAgain)
    const asking = this.asking = new AbortController()
    this.catchingUp = this.askForMessages(asking.signal)
      .then((parts) => { if (!asking.signal.aborted) this.showCaughtUp(parts) })
      .catch((error) => {
        if (asking.signal.aborted) return
        console.error("Failed to catch up with the chat:", error)
        // (signed out, or no longer in this chat: the answer stays the same)
        if (error.final || ++this.catchUpTries >= CATCH_UP_TRIES) return
        this.catchingUpAgain = setTimeout(() => this.missed.changed(), CATCH_UP_AGAIN_MS)
      })
      .finally(() => { this.catchingUp = null })
  }

  askForMessages(signal) {
    const shown = Array.from(this.messageList.children).filter((child) => child.dataset.messageId)
    const until = shown.at(-1)?.dataset.messageSentAt || ""

    return everythingFrom((from) => this.askForPage(from, signal), shown[0]?.dataset.messageSentAt || "", {
      key: partKey,
      // A page that ends before the newest message only needs what it shows
      enough: (next) => this.endsEarlyValue && next > until
    })
  }

  async askForPage(from, signal) {
    const url = new URL(this.messagesUrlValue, window.location.origin)
    url.searchParams.set("from", from)
    const response = await fetch(url, {
      // (a script's request: the server would take a page for the one you were last on)
      headers: { "Accept": "text/html", "X-Requested-With": "XMLHttpRequest" },
      redirect: "manual",
      signal: AbortSignal.any([signal, AbortSignal.timeout(CATCH_UP_TIMEOUT_MS)])
    })
    if (!response.ok) throw Object.assign(new Error(`status ${response.status}`), { final: response.status < 500 })

    const template = document.createElement("template")
    template.innerHTML = await response.text()
    const children = Array.from(template.content.children)
    return {
      parts: children.filter(partKey),
      next: children.at(-1)?.dataset.chatNextFrom ?? null
    }
  }

  showCaughtUp(now) {
    const list = this.messageList
    const shown = partsIn(list)
    const versions = (parts) => Array.from(parts, ([key, part]) => ({ key, version: partVersion(part) }))
    const steps = catchUpSteps(versions(shown), versions(now), { insert: !this.endsEarlyValue })
    const follow = this.atNewestMessage
    const place = this.readingPlace()

    steps.remove.forEach((key) => shown.get(key).remove())
    steps.replace.forEach((key) => {
      // A message being rewritten here keeps its form, and what is typed in it
      if (!shown.get(key).querySelector("rhino-editor")) shown.get(key).replaceWith(now.get(key))
    })
    const sending = list.querySelector("[data-chat-sending]")
    const inPlace = partsIn(list)
    steps.insert.forEach(({ key, before }) => {
      list.insertBefore(now.get(key), before ? inPlace.get(before) : sending)
      inPlace.set(key, now.get(key))
    })
    inPlace.forEach((part, key) => this.catchUpReactions(part, now.get(key)))
    this.pageBackFromOldest()

    const missed = steps.insert.filter(({ key }) => !shown.has(key)).map(({ key }) => now.get(key)).filter((part) => part.dataset.messageId)
    const isOwn = (message) => Number(message.dataset.messageUserIdValue) === this.userIdValue
    if (missed.some(isOwn)) this.#sent()

    if (follow) {
      this.scrollToBottom()
      if (missed.length > 0 && document.hasFocus()) this.markAsRead()
    } else {
      this.returnTo(place)
      this.unseenNewCount += missed.filter((message) => !isOwn(message)).length
      this.updateNewMessagesPill()
    }
  }

  // The reactions are sent as a row of their own, and so differ without the message
  // having another version
  catchUpReactions(message, now) {
    const row = message.querySelector("[data-reactions-target='row']")
    const rowNow = message === now ? null : now?.querySelector("[data-reactions-target='row']")
    if (row && rowNow && reactionsIn(row) !== reactionsIn(rowNow)) row.replaceWith(rowNow)
  }

  // The link to older messages names the oldest one on the page, which may be gone now
  pageBackFromOldest() {
    const oldest = Array.from(this.messageList.children).find((child) => child.dataset.messageId)
    if (!oldest || !this.hasOlderMessagesTriggerTarget) return

    const url = new URL(this.olderMessagesTriggerTarget.href)
    url.searchParams.set("before", oldest.dataset.messageId)
    this.olderMessagesTriggerTarget.href = url.pathname + url.search
  }

  // The messages in sight and how far down each is, to put the first that is still there
  // back where it was. Not where it is drawn: a message eases in from a little lower.
  readingPlace() {
    const list = this.messagesTarget.getBoundingClientRect()
    return Array.from(this.messageList.children)
      .filter((child) => {
        const { top, bottom } = child.getBoundingClientRect()
        return child.dataset.messageId && bottom > list.top && top < list.bottom
      })
      .map((message) => ({ id: message.id, down: message.offsetTop - this.messagesTarget.scrollTop }))
  }

  returnTo(place) {
    const kept = place.find(({ id }) => document.getElementById(id))
    if (!kept) return

    // (counted from the top of what is in sight: most browsers have held the place already)
    this.messagesTarget.scrollTop = document.getElementById(kept.id).offsetTop - kept.down
    this.lastTop = this.messagesTarget.scrollTop
  }

  get messageList() {
    return document.getElementById(this.partId("messages"))
  }

  // What is for another part of the page (another chat, another tile) needn't wait
  waitsForCatchingUp(streamElement) {
    if (!this.catchingUp) return false

    const target = document.getElementById(streamElement.getAttribute("target"))
    return !target || this.element.contains(target)
  }

  // Turbo Stream handling
  handleTurboRender(event) {
    const fallback = event.detail.render
    event.detail.render = async (streamElement) => {
      if (this.waitsForCatchingUp(streamElement)) {
        await this.catchingUp
        // A new message that the chat caught up with stands where it belongs already
        const id = this.incomingMessage(streamElement)?.id
        if (id && document.getElementById(id)) return
      }

      // A page of older messages goes in above what the reader is looking at:
      // hold their place instead of dropping them back at the newest message.
      if (this.isOlderMessagesStream(streamElement)) {
        const before = this.hasMessagesTarget
          ? { height: this.messagesTarget.scrollHeight, top: this.messagesTarget.scrollTop }
          : null

        fallback(streamElement)
        this.loadingOlder = false

        // Straight after the render, not in a frame callback: the three streams
        // land one after the other, and each has to correct for its own change
        // before the next one measures.
        if (before) {
          this.messagesTarget.scrollTop = before.top + (this.messagesTarget.scrollHeight - before.height)
        }
        return
      }

      // Anything else (a message, an edit, a reaction, a removal) keeps a reader who is at
      // the newest message there, and leaves one who scrolled up to read where they are.
      const follow = this.atNewestMessage
      const incoming = this.incomingMessage(streamElement)
      const isOwn = Boolean(incoming) && Number(incoming.dataset.messageUserIdValue) === this.userIdValue
      this.hearNewMessage(streamElement)
      if (isOwn) this.#sent()
      fallback(streamElement)
      if (follow) {
        setTimeout(() => this.scrollToBottom(), 50)
      } else if (incoming && !isOwn) {
        this.unseenNewCount += 1
        this.updateNewMessagesPill()
      }
    }
  }

  // Someone else's message arriving while you look at the chat. One you aren't looking
  // at is a notification, which has a sound of its own (notifications_controller.js).
  hearNewMessage(streamElement) {
    if (unseen(this.element)) return

    const message = this.incomingMessage(streamElement)
    if (message && Number(message.dataset.messageUserIdValue) !== this.userIdValue) {
      play("receive", { once: `message-${message.dataset.messageId}` })
    }
  }

  incomingMessage(streamElement) {
    if (streamElement.getAttribute("action") !== "append" || streamElement.getAttribute("target") !== this.partId("messages")) return null
    return streamElement.templateContent.querySelector("[data-message-id]")
  }

  // The three streams a page of older messages arrives in: the messages
  // themselves, the trigger that asks for the page before them, and the day
  // separator they take over.
  isOlderMessagesStream(streamElement) {
    const target = streamElement.getAttribute("target")
    const action = streamElement.getAttribute("action")

    if (target === this.partId("older_messages")) return true
    if (target === this.partId("messages") && action === "prepend") return true
    return action === "remove" && target?.startsWith(this.partId("date"))
  }

  // The id of a part of this chat's page (Chats::Chat#part_id)
  partId(part) {
    return `chat_${this.chatIdValue}_${part}`
  }

  // Scrolling & Read receipts
  get atNewestMessage() {
    if (!this.hasMessagesTarget) return false

    const { scrollHeight, scrollTop, clientHeight } = this.messagesTarget
    return scrollHeight - scrollTop - clientHeight < 80
  }

  scrollToBottom() {
    if (this.hasMessagesTarget) {
      this.messagesTarget.scrollTop = this.messagesTarget.scrollHeight
    }
  }

  // The newest message stays in sight while what is around it settles. Scrolling down
  // once isn't enough: coming from another tool, the message box gets its height after
  // this has scrolled, and takes that much off the end of the list; a picture gets its
  // height when it has loaded. So whenever the list or what is in it changes size, a
  // reader who was at the newest message is put there again. One who scrolled up to
  // read is left alone.
  stayAtNewestMessage() {
    if (!this.hasMessagesTarget) return

    this.followsNewest = true
    this.lastTop = this.messagesTarget.scrollTop
    // Only a reader going up stops it. A scroll is heard a frame after it happened, and
    // by then the message box may have taken its height off the end of the list: the
    // list is no longer at its end, but nobody scrolled away from it.
    this.boundScrolled = () => {
      const top = this.messagesTarget.scrollTop
      if (this.unreadAnchor && Math.abs(top - this.lastTop) > 2) this.unreadAnchor = null
      if (this.atNewestMessage) {
        this.followsNewest = true
        if (this.unseenNewCount > 0) {
          this.clearNewMessagesPill()
          this.markAsRead()
        }
      } else if (top < this.lastTop) {
        this.followsNewest = false
      }
      this.lastTop = top
    }
    this.messagesTarget.addEventListener("scroll", this.boundScrolled, { passive: true })

    this.settling = new ResizeObserver(() => {
      if (this.found) this.scrollToFound()
      else if (this.unreadAnchor) this.scrollToUnreadDivider()
      else if (this.followsNewest) this.scrollToBottom()
    })
    this.settling.observe(this.messagesTarget)
    Array.from(this.messagesTarget.children).forEach((part) => this.settling.observe(part))
  }

  showUnreadDivider() {
    if (!this.hasUnreadDividerTarget || !this.hasMessagesTarget) return

    const list = this.messagesTarget
    const divider = this.unreadDividerTarget
    if (divider.getBoundingClientRect().top >= list.getBoundingClientRect().top) return

    this.unreadAnchor = divider
    this.followsNewest = false
    this.scrollToUnreadDivider()
    this.holdingUnread = setTimeout(() => { this.unreadAnchor = null }, 1500)
  }

  scrollToUnreadDivider() {
    if (!this.unreadAnchor?.isConnected || !this.hasMessagesTarget) return

    const list = this.messagesTarget
    const above = (this.unreadAnchor.getBoundingClientRect().top - list.getBoundingClientRect().top) / drawnScale(list)
    list.scrollTop = Math.max(0, list.scrollTop + above - 24)
    this.lastTop = list.scrollTop
  }

  updateNewMessagesPill() {
    if (!this.hasNewMessagesPillTarget || !this.hasNewMessagesLabelTarget) return

    if (this.unseenNewCount > 0) {
      this.newMessagesLabelTarget.textContent = n_("%{count} new message", "%{count} new messages", this.unseenNewCount)
      this.newMessagesPillTarget.hidden = false
    } else {
      this.newMessagesPillTarget.hidden = true
    }
  }

  clearNewMessagesPill() {
    this.unseenNewCount = 0
    this.updateNewMessagesPill()
  }

  jumpToNewest() {
    this.unreadAnchor = null
    this.found = null
    this.followsNewest = true
    this.clearNewMessagesPill()
    this.scrollToBottom()
    this.markAsRead()
  }

  jumpToMessage(event) {
    const id = event.currentTarget.dataset.replyTargetId
    const url = event.currentTarget.dataset.replyTargetUrl
    const message = id && this.hasMessagesTarget
      ? this.messagesTarget.querySelector(`[data-controller~="message"][data-message-id="${CSS.escape(id)}"]`)
      : null

    if (message) {
      this.unreadAnchor = null
      this.followsNewest = false
      this.found = message
      this.scrollToFound()
      this.highlightMessage(message)
      clearTimeout(this.holdingFound)
      this.holdingFound = setTimeout(() => { this.found = null }, 1500)
    } else if (url) {
      openPage(this.element, url)
    }
  }

  highlightMessage(message) {
    message.removeAttribute("data-found")
    void message.offsetWidth
    message.setAttribute("data-found", "")
    message.addEventListener("animationend", () => message.removeAttribute("data-found"), { once: true })
  }

  // The page was asked for a message (?message=: a mention, a search hit): it opens on
  // that one, in the middle of the list, and lights it up for a moment. It is held
  // there while the rest settles (pictures above it get their height), then left.
  showFound() {
    const message = this.messagesTarget?.querySelector(`[data-message-id="${this.foundValue}"]`)
    if (!message) return

    this.found = message
    this.followsNewest = false
    this.scrollToFound()
    this.highlightMessage(message)
    this.holdingFound = setTimeout(() => { this.found = null }, 1500)
    // Found once: opened again (a reload, the tile in another browser), the chat is at its newest
    forgetInAddress(this.element, "message")
  }

  scrollToFound() {
    if (!this.found?.isConnected || !this.hasMessagesTarget) return

    const list = this.messagesTarget
    // Measured as drawn, scrolled as laid out: a tile is drawn smaller (services/tile.js)
    const above = (this.found.getBoundingClientRect().top - list.getBoundingClientRect().top) / drawnScale(list)
    list.scrollTop += above - Math.max(0, (list.clientHeight - this.found.offsetHeight) / 2)
    this.lastTop = list.scrollTop
  }

  async markAsRead() {
    if (!this.hasReadUrlValue || this.markAsReadPending) return
    // A tile in the workspace's page that is on another desktop is not being read,
    // whatever the window it is in hears
    if (this.element.closest(".workspace-tile")?.hidden) return
    this.markAsReadPending = true
    try {
      await api(this.readUrlValue, "POST")
    } catch (e) {
      console.error("Failed to mark chat as read:", e)
    } finally {
      this.markAsReadPending = false
    }
  }

  // File handling
  openFilePicker() { this.fileInputTarget.click() }

  filesSelected(event) {
    const files = Array.from(event.target.files)
    if (files.length === 0) {
      this.syncFileInput()
      return
    }
    this.addFiles(files)
  }

  addFiles(files) {
    const incoming = Array.from(files)
    if (incoming.length === 0) return
    this.selectedFiles = mergeFiles(this.selectedFiles, incoming)
    this.syncFileInput()
    this.renderFilePreview()
  }

  handlePaste(event) {
    const form = event.target.closest?.("form")
    if (form && this.hasFormTarget && form !== this.formTarget) return
    const files = clipboardFiles(event.clipboardData)
    if (files.length === 0) return

    event.preventDefault()
    event.stopPropagation()
    this.addFiles(files)
    this.focusInput()
  }

  handleDragOver(event) {
    if (!isExternalFileDrag(event.dataTransfer, { internal: this.internalDrag })) return
    event.preventDefault()
    event.dataTransfer.dropEffect = "copy"
    this.element.setAttribute("data-file-drop-over", "")
  }

  handleDragLeave(event) {
    if (!this.element.hasAttribute("data-file-drop-over")) return
    const target = event.relatedTarget
    if (target && (this.element.contains(target) || this.element.contains(target.getRootNode?.()?.host))) return
    this.element.removeAttribute("data-file-drop-over")
  }

  handleDrop(event) {
    if (!isExternalFileDrag(event.dataTransfer, { internal: this.internalDrag })) return
    event.preventDefault()
    event.stopPropagation()
    this.element.removeAttribute("data-file-drop-over")
    const files = droppedFiles(event.dataTransfer)
    if (files.length > 0) this.addFiles(files)
  }

  removeFile(event) {
    this.selectedFiles.splice(parseInt(event.currentTarget.dataset.index), 1)
    this.syncFileInput()
    this.renderFilePreview()
  }

  clearFiles() {
    this.revokeObjectUrls()
    this.selectedFiles = []
    if (this.hasFileInputTarget) this.fileInputTarget.value = ""
    this.renderFilePreview()
  }

  syncFileInput() {
    const dt = new DataTransfer()
    this.selectedFiles.forEach(f => dt.items.add(f))
    this.fileInputTarget.files = dt.files
  }

  revokeObjectUrls() {
    this.objectUrls.forEach(url => URL.revokeObjectURL(url))
    this.objectUrls = []
  }

  renderFilePreview() {
    if (!this.hasFilePreviewTarget) return
    this.revokeObjectUrls()
    this.filePreviewTarget.innerHTML = ""

    if (this.selectedFiles.length === 0) {
      this.filePreviewTarget.classList.add("hidden")
      return
    }

    this.filePreviewTarget.classList.remove("hidden")

    this.selectedFiles.forEach((file, index) => {
      const isImage = file.type.startsWith("image/") && !file.type.includes("svg")
      const template = isImage ? this.imagePreviewTemplateTarget : this.filePreviewTemplateTarget
      const clone = template.content.cloneNode(true)
      const container = clone.firstElementChild

      container.querySelector("[data-action]").dataset.index = index

      if (isImage) {
        const url = URL.createObjectURL(file)
        this.objectUrls.push(url)
        const img = container.querySelector("img")
        img.src = url
        img.alt = file.name
      } else {
        container.querySelector("[data-filename]").textContent = file.name
        container.querySelector("[data-filesize]").textContent = formatFileSize(file.size)
      }

      this.filePreviewTarget.appendChild(clone)
    })
  }

  // Reply handling
  startReply(event) {
    const msg = this.element.querySelector(`[data-message-id="${event.currentTarget.dataset.messageId}"]`)
    if (!msg) return

    if (this.hasReplyToIdTarget) this.replyToIdTarget.value = msg.dataset.messageId
    if (this.hasReplyAuthorTarget) this.replyAuthorTarget.textContent = _("Replying to %{name}", { name: msg.dataset.messageAuthor })
    if (this.hasReplyContentTarget) this.replyContentTarget.textContent = msg.dataset.messageContent || "[File attachment]"
    if (this.hasReplyPreviewTarget) this.replyPreviewTarget.classList.remove("hidden")
    this.#editor?.commands.focus()
  }

  cancelReply() {
    if (this.hasReplyToIdTarget) this.replyToIdTarget.value = ""
    if (this.hasReplyPreviewTarget) this.replyPreviewTarget.classList.add("hidden")
  }

  focusInput() {
    this.#editor?.commands.focus()
  }

  // The keyboard in the messages
  //
  // The arrow keys go from message to message (arrow_keys_controller.js). Up from an
  // empty message box gets there, and down past the newest message comes back.
  composerKey(event) {
    if (event.key !== "ArrowUp" || !this.#editor?.isEmpty) return

    const messages = this.messagesTarget.querySelectorAll("[data-controller~='message']")
    const newest = messages[messages.length - 1]
    if (!newest) return

    event.preventDefault()
    if (!newest.hasAttribute("tabindex")) newest.tabIndex = -1
    newest.focus()
  }

  // On the message itself, not in something inside it: r replies, e edits your own,
  // Delete deletes what you may delete
  messageKey(event) {
    if (event.target !== event.currentTarget || event.metaKey || event.ctrlKey || event.altKey) return

    const message = event.currentTarget
    const press = (selector) => {
      const control = message.querySelector(selector)
      if (!control || control.closest(".hidden")) return
      event.preventDefault()
      control.click()
    }

    if (event.key === "r") {
      event.preventDefault()
      this.startReply(event)
    } else if (event.key === "e") {
      press("[data-message-edit] a")
    } else if (event.key === "Delete" || event.key === "Backspace") {
      press("[data-message-delete] a")
    }
  }

  // Form submission
  submit(event) {
    const editor = this.#editor
    // TipTap's Editor exposes isEmpty, not isBlank — isBlank is always
    // undefined, so !editor.isBlank was always true and let empty sends through.
    const hasText = editor && !editor.isEmpty
    const hasFiles = this.selectedFiles.length > 0

    if (!hasText && !hasFiles) {
      event.preventDefault()
      return
    }

    this.stopTyping()

    // The message leaves the box at once, and shows as being sent where it will be,
    // instead of sitting in the box until the server answers (a phone's network).
    // Only once Turbo has read the form: emptied before that, it would send nothing.
    const html = editor?.getHTML()
    const text = editor?.getText().trim()
    event.target.addEventListener("turbo:submit-start", () => {
      if (hasText) this.#richTextInput?.clear()
      this.#showSending(text || "")
    }, { once: true })

    event.target.addEventListener("turbo:submit-end", (e) => {
      if (e.detail.success) {
        this.clearFiles()
        this.cancelReply()
        this.followsNewest = true
        this.clearNewMessagesPill()
        // Their own message always shows, wherever they were reading
        this.scrollToBottom()
        // Normally the message itself has arrived by now and took its place
        setTimeout(() => this.#sent(), 3000)
      } else {
        this.#sent()
        if (hasText && html) this.#editor?.commands.setContent(html)
      }
    }, { once: true })
  }

  get #richTextInput() {
    const element = this.element.querySelector("[data-controller='rich-text-input']")
    return element && this.application.getControllerForElementAndIdentifier(element, "rich-text-input")
  }

  #showSending(text) {
    this.#sent()
    const list = this.element.querySelector(`#${this.partId("messages")}`)
    if (!list) return
    const sending = document.createElement("div")
    sending.className = "chat-sending"
    sending.dataset.chatSending = ""
    sending.textContent = text || _("Sending files…")
    const label = document.createElement("span")
    label.className = "chat-sending-label"
    label.textContent = _("Sending…")
    sending.append(label)
    list.append(sending)
    this.scrollToBottom()
  }

  // The message being sent has arrived (or won't): what stood in for it goes
  #sent() {
    this.element.querySelectorAll("[data-chat-sending]").forEach((element) => element.remove())
  }

  // The TipTap editor instance, not the <rhino-editor> element itself — the
  // actual editable content lives in its shadow DOM, so plain .focus() on
  // the custom element doesn't move the cursor into it. Use TipTap's own
  // focus command instead, same as rich_text_input_controller does for clear.
  get #editor() {
    return this.element.querySelector("rhino-editor")?.editor
  }
}

// What catching up lays side by side: the messages and the days between them by their id,
// and the New line. What else is in the list (the empty state, a message on its way) has
// no key and is left alone.
function partKey(element) {
  return element.id || (element.dataset.chatTarget === "unreadDivider" ? "unread" : "")
}

function partsIn(list) {
  return new Map(Array.from(list.children).filter(partKey).map((part) => [partKey(part), part]))
}

function partVersion(part) {
  return part.dataset.messageVersion ?? part.textContent.trim()
}

function reactionsIn(row) {
  return Array.from(row.querySelectorAll("[data-emoji]"), (pill) => `${pill.dataset.emoji} ${pill.dataset.userIds}`).join()
}
