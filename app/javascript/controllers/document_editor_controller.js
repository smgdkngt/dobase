import { Controller } from "@hotwired/stimulus"
import { Collaboration, CollaborationCaret, Mention, Table, TableCell, TableHeader, TableRow, TaskItem, TaskList } from "rhino-editor"
import { applyPlaceholder } from "services/rhino_placeholder"
import { DocumentSync } from "services/document_sync"
import { createMentionSuggestion } from "services/mention_suggestion"
import { api } from "services/api"
import { reloadPage, tileOf } from "services/tile"
import { _ } from "services/i18n"

// Bump whenever the editor gains TipTap schema extensions (tables, task lists,
// etc.). Kept in step with DocumentSyncChannel::SCHEMA_VERSION so editors from
// before a deploy are refused and reload instead of stripping unknown nodes.
export const SCHEMA_VERSION = 2

const TABLE_ACTIONS = new Set([
  "addRowBefore",
  "addRowAfter",
  "deleteRow",
  "addColumnBefore",
  "addColumnAfter",
  "deleteColumn",
  "deleteTable"
])

export default class extends Controller {
  static targets = ["form", "title", "editor", "saveIndicator", "headingButton", "headingLabel", "headingMenu", "headingOption", "taskListButton", "insertTableButton", "tableMenuButton", "tableMenu", "printTitle"]
  static values = {
    documentId: Number,
    saveUrl: String,
    userName: String,
    userColor: String,
    mentions: Array,
    mentionUrl: String
  }

  connect() {
    this.saveTimeout = null
    this.pendingSaveTimeout = null
    this.isSaving = false
    this.pendingSave = false
    this.lastSavedTitle = this.titleTarget.value
    // Whether the text was written in on this page since it was last saved
    this.contentChanged = false
    this.loaded = false
    this.startingOver = false

    // The editor is deferred so its options can be set before it starts
    applyPlaceholder(this.editorTarget)
    this._syncToolbar = () => this.syncToolbar()
    this._handleFlushRequest = (event) => this.handleFlushRequest(event)
    this.editorTarget.addEventListener("rhino-initialize", this._syncToolbar)
    this.editorTarget.addEventListener("rhino-selection-change", this._syncToolbar)
    this.editorTarget.addEventListener("rhino-change", this._syncToolbar)
    this.element.addEventListener("document-actions:flush", this._handleFlushRequest)
    this.startSharedEditing()
    this.setupKeyboardShortcuts()
    this.saveBeforeLeaving = () => this.flushPendingSave({ keepalive: true })
    window.addEventListener("pagehide", this.saveBeforeLeaving)
  }

  disconnect() {
    // Leaving the page (a Turbo visit keeps the document alive, so the save still goes through)
    this.flushPendingSave()
    window.removeEventListener("pagehide", this.saveBeforeLeaving)
    this.editorTarget.removeEventListener("rhino-initialize", this._syncToolbar)
    this.editorTarget.removeEventListener("rhino-selection-change", this._syncToolbar)
    this.editorTarget.removeEventListener("rhino-change", this._syncToolbar)
    this.element.removeEventListener("document-actions:flush", this._handleFlushRequest)
    clearTimeout(this.waiting)
    this.sync?.destroy()
    this.sync = null
    this.removeKeyboardShortcuts()
  }

  // Everyone in the document writes in the same Yjs copy, which merges what
  // people type at the same time. The editor starts empty and fills from that
  // copy: handing it the saved HTML as well would add a second copy of the text
  // on every visit.
  startSharedEditing() {
    this.sync = new DocumentSync(this.documentIdValue, {
      schemaVersion: SCHEMA_VERSION,
      onSynced: ({ seed, compact }) => this.onSynced(seed, compact),
      // The others don't have that change, so saying "Saved" would be wrong
      onRefused: (reason) => this.showSaveIndicator(reason, true),
      onReplaced: () => this.startOver(),
      onRejected: () => this.startOver(),
      onLocalChange: () => this._writtenHere()
    })
    this.sync.describeMe({ name: this.userNameValue, color: this.userColorValue })
    this.sync.awareness.on("change", (changes, origin) => this._showNamesOfMoved(changes, origin))

    this.editorTarget.addExtensions(
      Collaboration.configure({ document: this.sync.doc }),
      CollaborationCaret.configure({
        provider: this.sync,
        user: { name: this.userNameValue, color: this.userColorValue },
        render: (user) => this._caretFor(user)
      }),
      Mention.configure({
        HTMLAttributes: { class: "mention" },
        suggestion: createMentionSuggestion({
          users: this.mentionsValue,
          // Only the page where the name was picked tells the colleague
          onPick: (user) => api(this.mentionUrlValue, "POST", { user_id: user.id })
        })
      }),
      Table.configure({ resizable: false }),
      TableRow,
      TableHeader,
      TableCell,
      TaskList,
      TaskItem.configure({ nested: true })
    )

    // The shared copy keeps the history — one editor undoing its own steps on
    // top of that would undo other people's words too
    this.editorTarget.starterKitOptions = { ...(this.editorTarget.starterKitOptions || {}), undoRedo: false }

    const input = document.getElementById(this.editorTarget.getAttribute("input"))
    this.savedHtml = input?.value || ""
    if (input) input.value = ""
    this.editorTarget.startEditor()

    // Until the shared copy is here the editor is empty and the document isn't:
    // nothing can be typed in it yet, and after a few seconds of that it says why
    this.editorTarget.inert = true
    this.waiting = setTimeout(() => this.showSaveIndicator("Connecting..."), 3000)
  }

  // Someone else's caret: a line in their colour with their name on it, the
  // markup the caret styles expect. The name shows for a moment where the caret
  // lands, then fades (see docs.css).
  _caretFor(user) {
    const caret = document.createElement("span")
    caret.classList.add("collaboration-carets__caret")
    caret.style.borderColor = user.color

    const label = document.createElement("div")
    label.classList.add("collaboration-carets__label")
    label.style.backgroundColor = user.color
    label.dataset.caretName = user.name
    label.textContent = user.name
    caret.appendChild(label)
    return caret
  }

  // The editor keeps a moved caret's element, so its name wouldn't show again
  // by itself: play it again for everyone whose caret just changed
  _showNamesOfMoved({ added, updated }, origin) {
    if (origin !== this.sync) return

    const states = this.sync.awareness.getStates()
    const names = added.concat(updated).map((id) => states.get(id)?.user?.name).filter(Boolean)
    if (names.length === 0) return

    requestAnimationFrame(() => {
      this.editorTarget.querySelectorAll("[data-caret-name]").forEach((label) => {
        if (!names.includes(label.dataset.caretName)) return
        label.getAnimations().forEach((animation) => {
          animation.cancel()
          animation.play()
        })
      })
    })
  }

  // Only what is written on this page is this page's to save. The text filling
  // the editor as it opens is no edit, and what the others write is saved by
  // their own pages: saving it here too would put this person's name on it.
  _writtenHere() {
    if (!this.loaded || this.startingOver) return

    this.contentChanged = true
    this.scheduleAutoSave()
  }

  // The first page to open a document since this was built fills the shared copy
  // with the text as it was saved; everyone after joins what that page made.
  async onSynced(seed, compact) {
    // The copy can be here before the editor is: a tab opened in the background
    // takes its time starting one, and the text would be handed to nobody
    await this.editorTarget.initializationComplete
    if (!this.sync || this.startingOver) return

    if (seed !== null && seed !== undefined) {
      const html = seed || this.savedHtml
      if (html) this.editorTarget.editor?.commands.setContent(html)
    }
    // Only now is what the editor holds the document: it can be written in, and saved
    this.loaded = true
    this.editorTarget.inert = false
    clearTimeout(this.waiting)
    if (this.hasSaveIndicatorTarget && this.saveIndicatorTarget.dataset.status === "connecting") this.showSaveIndicator("Saved")
    this.syncToolbar()
    this.dispatch("synced")

    if (compact) this.sync.compact()
  }

  // The shared copy this page writes in was thrown away, most often because
  // the text was replaced from outside the editor (the API). This page still
  // shows the old text, so it opens the document again — without saving on the
  // way out, which would put the old text back.
  startOver() {
    if (this.startingOver) return

    this.startingOver = true
    this.sync?.abandon()
    clearTimeout(this.saveTimeout)
    this.saveTimeout = null
    clearTimeout(this.pendingSaveTimeout)
    this.pendingSaveTimeout = null
    this.pendingSave = false
    reloadPage(this.element)
  }

  setupKeyboardShortcuts() {
    this.handleKeydown = this.handleKeydown.bind(this)
    document.addEventListener("keydown", this.handleKeydown)
  }

  removeKeyboardShortcuts() {
    document.removeEventListener("keydown", this.handleKeydown)
  }

  handleKeydown(event) {
    // (in a tile that is part of the workspace's page, only while the keyboard is in it)
    if (tileOf(this.element) && !this.element.contains(document.activeElement)) return

    if ((event.metaKey || event.ctrlKey) && event.key === "s") {
      event.preventDefault()
      if (this.saveTimeout) clearTimeout(this.saveTimeout)
      this.save()
    }
  }

  // Saves right away what the autosave was still waiting to save
  flushPendingSave({ keepalive = false } = {}) {
    if (!this.saveTimeout && !this.pendingSaveTimeout) return

    clearTimeout(this.saveTimeout)
    this.saveTimeout = null
    clearTimeout(this.pendingSaveTimeout)
    this.pendingSaveTimeout = null
    this.save({ keepalive })
  }

  applyHeading(event) {
    const level = Number(event.currentTarget.dataset.headingLevel)
    if (this.hasHeadingMenuTarget && this.headingMenuTarget.matches(":popover-open")) {
      this.headingMenuTarget.hidePopover()
    }

    const editor = this.editorTarget.editor
    if (!editor || !this.loaded) return

    if (level === 0) {
      editor.chain().focus().setParagraph().run()
    } else {
      editor.chain().focus().setHeading({ level }).run()
    }
    this.syncToolbar()
  }

  toggleTaskList() {
    const editor = this.editorTarget.editor
    if (!editor || !this.loaded) return

    editor.chain().focus().toggleTaskList().run()
    this.syncToolbar()
  }

  insertTable() {
    const editor = this.editorTarget.editor
    if (!editor || !this.loaded) return

    editor.chain().focus().insertTable({ rows: 3, cols: 3, withHeaderRow: true }).run()
    this.syncToolbar()
  }

  applyTableAction(event) {
    const action = event.currentTarget.dataset.tableAction
    if (this.hasTableMenuTarget && this.tableMenuTarget.matches(":popover-open")) {
      this.tableMenuTarget.hidePopover()
    }

    const editor = this.editorTarget.editor
    if (!editor || !this.loaded || !TABLE_ACTIONS.has(action)) return

    editor.chain().focus()[action]().run()
    this.syncToolbar()
  }

  syncToolbar() {
    this.syncHeadingMenu()
    this.syncTaskListButton()
    this.syncTableMenu()
  }

  syncTaskListButton() {
    const editor = this.editorTarget.editor
    if (!editor || !this.hasTaskListButtonTarget) return

    const active = editor.isActive("taskList")
    this.taskListButtonTarget.dataset.active = active ? "true" : "false"
    this.taskListButtonTarget.setAttribute("aria-pressed", active ? "true" : "false")
  }

  syncTableMenu() {
    const editor = this.editorTarget.editor
    if (!editor || !this.hasTableMenuButtonTarget) return

    const inTable = editor.isActive("table")
    this.tableMenuButtonTarget.hidden = !inTable
    this.tableMenuButtonTarget.dataset.active = inTable ? "true" : "false"
    if (!inTable && this.hasTableMenuTarget && this.tableMenuTarget.matches(":popover-open")) {
      this.tableMenuTarget.hidePopover()
    }
  }

  syncHeadingMenu() {
    const editor = this.editorTarget.editor
    if (!editor || !this.hasHeadingButtonTarget) return

    const activeLevel = [1, 2, 3].find((level) => editor.isActive("heading", { level })) || 0
    if (this.hasHeadingLabelTarget) {
      this.headingLabelTarget.textContent = activeLevel ? `H${activeLevel}` : "H"
    }
    this.headingButtonTarget.dataset.active = activeLevel ? "true" : "false"

    const labels = this._headingLabels()
    const label = labels[String(activeLevel)] || labels["0"]
    if (label) {
      this.headingButtonTarget.title = label
      this.headingButtonTarget.setAttribute("aria-label", label)
    }

    this.headingOptionTargets.forEach((option) => {
      if (Number(option.dataset.headingLevel) === activeLevel) {
        option.setAttribute("aria-current", "true")
      } else {
        option.removeAttribute("aria-current")
      }
    })
  }

  _headingLabels() {
    if (this._parsedHeadingLabels) return this._parsedHeadingLabels

    try {
      this._parsedHeadingLabels = JSON.parse(this.headingButtonTarget.dataset.headingLabels || "{}")
    } catch {
      this._parsedHeadingLabels = {}
    }
    return this._parsedHeadingLabels
  }

  handleFlushRequest(event) {
    if (this.saveTimeout) {
      clearTimeout(this.saveTimeout)
      this.saveTimeout = null
    }
    if (this.pendingSaveTimeout) {
      clearTimeout(this.pendingSaveTimeout)
      this.pendingSaveTimeout = null
    }
    if (this._isDirty() || this.isSaving || this.pendingSave) {
      event.detail?.promises?.push(this.flushSave())
    }
  }

  async flushSave() {
    while (true) {
      if (this.saveTimeout) {
        clearTimeout(this.saveTimeout)
        this.saveTimeout = null
      }
      if (this.pendingSaveTimeout) {
        clearTimeout(this.pendingSaveTimeout)
        this.pendingSaveTimeout = null
      }

      if (this.isSaving) {
        if (this._isDirty()) this.pendingSave = true
        const saved = await this._activeSavePromise
        if (!saved) return
        continue
      }

      if (!this._isDirty() && !this.pendingSave) return

      const saved = await this.save()
      if (!saved) return
    }
  }

  _isDirty() {
    return this.titleTarget.value !== this.lastSavedTitle || (this.contentChanged && this.loaded)
  }

  scheduleAutoSave() {
    if (this.hasPrintTitleTarget) {
      this.printTitleTarget.textContent = this.titleTarget.value
    }
    if (this.saveTimeout) clearTimeout(this.saveTimeout)
    this.showSaveIndicator("Editing...")
    this.saveTimeout = setTimeout(() => this.save(), 2000)
  }

  // keepalive lets the request outlive a closing tab (for bodies up to 64 KB)
  save({ keepalive = false } = {}) {
    if (this.pendingSaveTimeout) {
      clearTimeout(this.pendingSaveTimeout)
      this.pendingSaveTimeout = null
    }
    if (this.isSaving) {
      this.pendingSave = true
      return this._activeSavePromise
    }

    this._activeSavePromise = this._performSave({ keepalive })
    return this._activeSavePromise
  }

  async _performSave({ keepalive = false } = {}) {
    this.saveTimeout = null
    if (this.startingOver) return false

    // Opening a document, or leaving the title as it was, is nothing to save
    const title = this.titleTarget.value
    const sendsContent = this.contentChanged && this.loaded
    if (title === this.lastSavedTitle && !sendsContent) {
      this.pendingSave = false
      this.showSaveIndicator("Saved")
      return true
    }

    this.isSaving = true
    this.pendingSave = false
    this.contentChanged = false
    this.showSaveIndicator("Saving...")

    let saved = false
    try {
      const formData = new FormData(this.formTarget)
      formData.set("docs_document[title]", title)
      // Only text written here goes along. Until the shared copy has arrived
      // the editor is empty and the document isn't: a new title can be saved
      // by then, and the text stays as it is.
      if (!sendsContent) formData.delete("docs_document[content]")

      const response = await fetch(this.saveUrlValue, {
        method: "PATCH",
        headers: {
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content,
          "Accept": "application/json"
        },
        body: formData,
        keepalive
      })

      if (response.ok) {
        this.lastSavedTitle = title
        this.showSaveIndicator("Saved")
        saved = true
      } else {
        this.contentChanged ||= sendsContent
        this.showSaveIndicator("Save failed", true)
      }
    } catch {
      this.contentChanged ||= sendsContent
      this.showSaveIndicator("Save failed", true)
    } finally {
      this.isSaving = false
      this._activeSavePromise = null

      if (this.pendingSave && !this.startingOver) {
        this.pendingSaveTimeout = setTimeout(() => {
          this.pendingSaveTimeout = null
          this.save()
        }, 100)
      }
    }

    return saved
  }

  showSaveIndicator(status, isError = false) {
    if (!this.hasSaveIndicatorTarget) return

    const indicator = this.saveIndicatorTarget
    indicator.classList.remove("text-error", "text-success")

    if (isError) {
      indicator.classList.add("text-error")
    } else if (status === "Saved") {
      indicator.classList.add("text-success")
    }

    indicator.dataset.status = status === "Connecting..." ? "connecting" : ""
    indicator.textContent = _(status)
  }
}
