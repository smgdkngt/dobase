import { Controller } from "@hotwired/stimulus"
import { apiPatch } from "services/api"
import { applyTheme } from "services/theme"

// Past this many characters the palette also searches every tool you share
const SEARCH_FROM_LENGTH = 2
const SEARCH_AFTER_MS = 200
const MAX_RECENT = 5

export default class extends Controller {
  static targets = ["input", "results", "item", "sectionHeader", "sectionDivider", "searchFrame", "recent", "recentList"]
  // In the workspace this is no dialog but the top of the menu (shared/sidebar): the
  // menu lists your tools itself, and this shows what you type towards
  static values = { menu: Boolean }

  open() {
    this.reset()
    this.show()
    this.inputTarget.focus()
  }

  // Empty again, as it is when the menu comes in or goes out
  reset() {
    clearTimeout(this.searchTimer)
    this.inputTarget.value = ""
    this.filter()
  }

  // The menu is the workspace's to open and close (workspace_controller.js hears this)
  show() {
    this.menuValue ? this.dispatch("show") : this.element.showModal()
  }

  hide() {
    this.menuValue ? this.dispatch("hide") : this.element.close()
  }

  filter() {
    const query = this.inputTarget.value.toLowerCase().trim()

    this.itemTargets.forEach(item => {
      // Search results already match; the server chose them
      if (item.dataset.searchResult) return

      if (!query) {
        // Themes only show once you type towards them: "theme", "nord". In the menu
        // nothing shows until you type: the tools are there in the menu itself.
        item.classList.toggle("hidden", this.menuValue || "whenTyped" in item.dataset)
      } else if ("whenEmpty" in item.dataset) {
        item.classList.add("hidden")
      } else {
        const name = item.dataset.name
        const type = item.dataset.type
        const match = name.includes(query) || type.includes(query)
        item.classList.toggle("hidden", !match)
      }
    })

    this.#orderTools(Boolean(query))
    this.element.toggleAttribute("data-searching", Boolean(query))
    this._toggleEmptySections()
    this.#selectFirst()
    this._search(query)
  }

  // Asks the server for everything else that matches, once typing pauses
  _search(query) {
    if (!this.hasSearchFrameTarget) return

    clearTimeout(this.searchTimer)
    if (query.length < SEARCH_FROM_LENGTH) {
      this.searchFrameTarget.removeAttribute("src")
      this.searchFrameTarget.replaceChildren()
      return
    }

    this.searchTimer = setTimeout(() => {
      this.searchFrameTarget.src = `/search?q=${encodeURIComponent(query)}`
    }, SEARCH_AFTER_MS)
  }

  // The results arrived; if nothing above them matched, the first one is selected
  searched() {
    if (this._showingMore) {
      // "Show all" or "Back" was pressed: the keyboard goes back to the field, on the first result
      this._showingMore = false
      this.inputTarget.focus()
      const first = this.#visibleItems.find(item => item.dataset.searchResult && item.matches("a"))
      if (first) {
        this.itemTargets.forEach(item => item.classList.remove("selected"))
        first.classList.add("selected")
        first.scrollIntoView({ block: "nearest" })
        return
      }
    }
    if (!this.#selectedItem || this.#selectedItem.classList.contains("hidden")) this.#selectFirst()
  }

  // A button among the results loads other results into their frame ("Show all");
  // typing goes on in the field once they are in
  keepTyping() {
    this._showingMore = true
    // A search typed just before, still on its way, would come in over these
    clearTimeout(this.searchTimer)
  }

  // Hide a section's header (and, for actions, the divider after it) once
  // filtering leaves nothing visible under it — otherwise a filter that only
  // matches tools leaves a dangling "ACTIONS" label with nothing below it.
  _toggleEmptySections() {
    const visible = (item) => !item.classList.contains("hidden")
    const sectionOf = (item) => item.dataset.section || ([ "action", "theme" ].includes(item.dataset.type) ? item.dataset.type : "tool")
    const shown = new Set(this.itemTargets.filter(item => !item.dataset.searchResult && visible(item)).map(sectionOf))

    this.sectionHeaderTargets.forEach(header => header.classList.toggle("hidden", !shown.has(header.dataset.section)))
    this.sectionDividerTargets.forEach(divider => divider.classList.toggle("hidden", !shown.has("action")))
  }

  navigate(event) {
    switch (event.key) {
      case "ArrowDown":
        if (this.menuValue && !this.inputTarget.value.trim()) return this._intoTheMenu(event)
        event.preventDefault()
        this.#moveSelection(1)
        break
      case "ArrowUp":
        // (in the menu with nothing typed, up is on to what lies above the field)
        if (this.menuValue && !this.inputTarget.value.trim()) return
        event.preventDefault()
        this.#moveSelection(-1)
        break
      case "Enter":
        event.preventDefault()
        this.#activateSelected({ fresh: event.shiftKey })
        break
    }
  }

  triggerAction(event) {
    const hotkey = event.currentTarget.dataset.hotkeyTrigger
    this.hide()
    const target = this._findHotkeyElement(hotkey)
    if (!target) return

    // Some hotkey targets are the field itself (e.g. mail search), not a
    // button to click — clicking a text input doesn't focus it the way a
    // real mouse click would, since that focus comes from mousedown, which
    // .click() doesn't dispatch.
    const act = () => target.matches("input, textarea, [contenteditable]") ? target.focus() : target.click()
    // In the workspace the tiles take no keyboard while the menu is in, and the menu
    // is only away a moment after it was asked to go: an action in a tile that is
    // part of this page (it puts the keyboard in a field, say) waits for that
    this.menuValue ? requestAnimationFrame(act) : act()
  }

  // Something the workspace does with its tiles (workspaces/_launcher_actions):
  // workspace_controller.js hears it
  workspaceCommand(event) {
    const { command, desk } = event.currentTarget.dataset
    this.hide()
    window.dispatchEvent(new CustomEvent("workspace:command", { detail: { name: command, desk: Number(desk) || null, shift: false } }))
  }

  // Puts a theme on, here and on every other page this person has open
  async pickTheme(event) {
    this.hide()
    const theme = await apiPatch("/appearance", { theme: event.currentTarget.dataset.theme || null })
    if (theme) applyTheme(theme)
  }

  toolVisited(event) {
    const toolId = String(event.detail?.toolId || "")
    if (!toolId) return

    const toolItem = this.itemTargets.find((item) => item.dataset.paletteToolId === toolId && !("whenEmpty" in item.dataset))
    if (toolItem) {
      this._lastVisitAt = Math.max(Date.now(), (this._lastVisitAt || 0) + 1)
      toolItem.dataset.lastSeen = String(this._lastVisitAt)
    }

    if (!this.hasRecentTarget || !this.hasRecentListTarget) return

    const existing = this.recentListTarget.querySelector(`[data-recent-tool][data-palette-tool-id="${toolId}"]`)
    if (existing) {
      this.recentListTarget.prepend(existing)
      this.recentTarget.hidden = false
      return
    }

    const sidebarLink = this._menu?.querySelector(`[data-sidebar-tool-link][href="/tools/${toolId}"]`)
    if (!sidebarLink) return

    const pill = document.createElement("a")
    pill.href = `/tools/${toolId}`
    pill.className = "menu-recent-item"
    pill.dataset.recentTool = ""
    pill.dataset.paletteToolId = toolId
    pill.dataset.toolName = sidebarLink.dataset.toolName || ""
    pill.dataset.arrowKeysTarget = "item"
    pill.dataset.action = "click->mobile-sidebar#navigate"
    const owner = toolItem?.dataset.toolOwner
    pill.title = owner ? `${pill.dataset.toolName} · ${owner}` : pill.dataset.toolName

    const icon = sidebarLink.querySelector("svg, .tool-emoji")?.cloneNode(true)
    if (icon) {
      if (icon.tagName.toLowerCase() === "svg") {
        icon.setAttribute("width", "14")
        icon.setAttribute("height", "14")
        icon.setAttribute("class", "shrink-0 text-text-secondary")
      }
      pill.append(icon)
    }

    const label = document.createElement("span")
    label.className = "truncate"
    label.textContent = pill.dataset.toolName
    pill.append(label)

    if (owner) {
      const ownerSpan = document.createElement("span")
      ownerSpan.className = "text-text-tertiary truncate"
      ownerSpan.textContent = owner
      pill.append(ownerSpan)
    }

    this.recentListTarget.prepend(pill)
    while (this.recentListTarget.children.length > MAX_RECENT) {
      this.recentListTarget.lastElementChild.remove()
    }
    this.recentTarget.hidden = false
  }

  // Nothing typed: down goes on into the tools of the menu, where the arrow keys are
  // the menu's own (arrow_keys_controller.js)
  _intoTheMenu(event) {
    const links = this._menu?.querySelectorAll("[data-recent-tool], [data-sidebar-tool-link]") || []
    const first = Array.from(links).find((link) => link.getClientRects().length > 0)
    if (!first) return

    event.preventDefault()
    first.focus()
  }

  // And up from the first tool comes back to the field
  backToSearch(event) {
    if (event.detail.side !== "up" || !this._menu?.contains(event.target)) return

    event.preventDefault()
    this.inputTarget.focus()
  }

  get _menu() {
    return this.element.closest("[data-controller~='sidebar']")
  }

  // data-hotkey can list several hotkeys, separated by commas: "#,Shift+#".
  // A comma right after a + is the comma key: "Mod+,".
  // With tiles that are part of this page, the one you are in comes first: another
  // tile of the same kind has the same keys.
  _findHotkeyElement(hotkey) {
    const within = (root) => Array.from(root?.querySelectorAll("[data-hotkey]") || [])
      .find(element => element.dataset.hotkey.split(/(?<!\+),/).includes(hotkey))

    return within(document.querySelector(".workspace-tile[data-focused] > .tile-frame")) || within(document)
  }

  // Private

  #orderTools(byLastSeen) {
    const toolHeader = this.sectionHeaderTargets.find((header) => header.dataset.section === "tool")
    const toolItems = this.itemTargets.filter((item) => item.dataset.paletteToolId && !("whenEmpty" in item.dataset))
    if (!toolHeader || toolItems.length < 2) return

    const sorted = [ ...toolItems ].sort((a, b) => {
      if (byLastSeen) {
        const diff = (Number(b.dataset.lastSeen) || 0) - (Number(a.dataset.lastSeen) || 0)
        if (diff !== 0) return diff
      }
      return (Number(a.dataset.toolOrder) || 0) - (Number(b.dataset.toolOrder) || 0)
    })
    if (sorted.every((item, index) => item === toolItems[index])) return

    toolHeader.after(...sorted)
  }

  get #visibleItems() {
    return this.itemTargets.filter(item => !item.classList.contains("hidden"))
  }

  get #selectedItem() {
    return this.itemTargets.find(item => item.classList.contains("selected"))
  }

  // (never the way back from "Show all" when there are results to go to)
  #selectFirst() {
    const visible = this.#visibleItems
    const first = visible.find(item => !item.dataset.searchBack) || visible[0]
    this.itemTargets.forEach(item => item.classList.remove("selected"))
    if (first) first.classList.add("selected")
  }

  #moveSelection(direction) {
    const visible = this.#visibleItems
    if (!visible.length) return

    const current = this.#selectedItem
    const currentIndex = current ? visible.indexOf(current) : -1
    const nextIndex = Math.max(0, Math.min(visible.length - 1, currentIndex + direction))

    this.itemTargets.forEach(item => item.classList.remove("selected"))
    visible[nextIndex].classList.add("selected")
    visible[nextIndex].scrollIntoView({ block: "nearest" })
  }

  #activateSelected({ fresh = false } = {}) {
    // Results can arrive a moment before the palette marks the first one, and
    // Enter pressed in that moment means that first one
    const selected = this.#selectedItem || this.#visibleItems[0]
    if (!selected) return

    // Actions click the element their hotkey is on; a theme puts itself on, and so
    // does anything else that is a button
    if (selected.dataset.hotkeyTrigger || selected.dataset.type === "theme" || selected.matches("button")) {
      selected.click()
      return
    }

    // Tool items have an href — navigate via Turbo. In the workspace that opens a tile
    // (workspace_controller.js), and with Shift a tile of its own even when the tool
    // is open already; where there is no workspace to take it, Shift changes nothing.
    this.hide()
    if (!selected.href) return

    const opening = new CustomEvent("workspace:open", { cancelable: true, detail: { url: selected.href, fresh: true } })
    if (fresh && !window.dispatchEvent(opening)) return

    Turbo.visit(selected.href)
  }
}
