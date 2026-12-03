import { Controller } from "@hotwired/stimulus"
import { inQuotes, parseRecipients, validAddress } from "services/recipients"

export default class extends Controller {
  static targets = [
    "hidden", "list", "entry", "input", "token", "template",
    "options", "option", "suggestion", "suggestions", "toolCheckbox", "toolCount"
  ]

  connect() {
    this.form = this.element.closest("form")
    this._onSubmit = () => this.commit()
    this.form?.addEventListener("submit", this._onSubmit)
    this.activeOption = null
    this.syncHidden()
    this.syncSuggestions()
    this.updateToolCount()
  }

  disconnect() {
    this.form?.removeEventListener("submit", this._onSubmit)
  }

  focusInput({ target }) {
    if (target === this.listTarget) this.inputTarget.focus()
  }

  typed() {
    this.syncHidden()
    this.filterOptions()
  }

  inputKey(event) {
    const input = this.inputTarget
    const atStart = input.selectionStart === 0 && input.selectionEnd === 0
    const visible = this.visibleOptions()

    switch (event.key) {
      case "ArrowDown":
      case "ArrowUp": {
        if (visible.length === 0) return
        event.preventDefault()
        const index = visible.indexOf(this.activeOption)
        const next = event.key === "ArrowDown"
          ? Math.min(index + 1, visible.length - 1)
          : Math.max(index - 1, 0)
        this.activateOption(visible[next])
        return
      }
      case "Enter":
        if (this.optionsOpen() && this.activeOption) {
          event.preventDefault()
          this.pickOption(this.activeOption)
        }
        return
      case ",":
      case ";":
        if (!input.value.trim() || inQuotes(input.value)) return
        event.preventDefault()
        this.commit()
        return
      case " ":
        if (validAddress(input.value.trim())) {
          event.preventDefault()
          this.commit()
        }
        return
      case "Tab":
        if (!event.shiftKey && input.value.trim()) {
          if (this.optionsOpen() && this.activeOption) {
            this.pickOption(this.activeOption)
          } else {
            this.commit()
          }
        }
        return
      case "Escape":
        if (!this.optionsOpen()) return
        event.preventDefault()
        event.stopPropagation()
        this.closeOptions()
        return
      case "Backspace":
        if (!atStart || this.tokenTargets.length === 0) return
        event.preventDefault()
        this.dropToken(this.tokenTargets.at(-1))
        return
    }
  }

  pasted(event) {
    const text = event.clipboardData?.getData("text/plain") || ""
    const parsed = parseRecipients(text)
    if (parsed.length === 0) return
    if (parsed.length === 1 && !validAddress(parsed[0].address)) return

    event.preventDefault()
    parsed.forEach((recipient) => this.addToken(recipient))
    this.syncHidden()
    this.syncSuggestions()
    this.closeOptions()
  }

  left() {
    this.closeOptions()
    if (this.inputTarget.value.trim() && validAddress(this.inputTarget.value.trim())) {
      this.commit()
    } else {
      this.syncHidden()
    }
  }

  keepFocus(event) {
    event.preventDefault()
  }

  chooseOption({ currentTarget }) {
    this.pickOption(currentTarget)
    this.inputTarget.focus()
  }

  pickSuggestion({ currentTarget }) {
    this.addToken({ name: currentTarget.dataset.name || "", address: currentTarget.dataset.address })
    this.syncHidden()
    this.syncSuggestions()
    this.inputTarget.focus()
  }

  removeToken({ currentTarget }) {
    const token = currentTarget.closest("[data-invite-recipients-target='token']")
    if (token) this.dropToken(token)
    this.inputTarget.focus()
  }

  selectGroup({ params: { ids } }) {
    const idSet = new Set((ids || []).map(String))
    const matching = this.toolCheckboxTargets.filter((box) => idSet.has(box.value))
    const allChecked = matching.length > 0 && matching.every((box) => box.checked)
    matching.forEach((box) => { box.checked = !allChecked })
    this.updateToolCount()
  }

  selectAllTools() {
    this.toolCheckboxTargets.forEach((box) => { box.checked = true })
    this.updateToolCount()
  }

  clearTools() {
    this.toolCheckboxTargets.forEach((box) => { box.checked = false })
    this.updateToolCount()
  }

  updateToolCount() {
    if (!this.hasToolCountTarget) return

    const count = this.toolCheckboxTargets.filter((box) => box.checked).length
    this.toolCountTarget.textContent = `+${count}`
    this.toolCountTarget.classList.toggle("hidden", count === 0)
  }

  commit() {
    const text = this.inputTarget.value.trim()
    if (!text) return this.syncHidden()

    this.inputTarget.value = ""
    this.closeOptions()
    parseRecipients(text).forEach((recipient) => this.addToken(recipient))
    this.syncHidden()
    this.syncSuggestions()
  }

  pickOption(option) {
    this.inputTarget.value = ""
    this.addToken({ name: option.dataset.name || "", address: option.dataset.address })
    this.closeOptions()
    this.syncHidden()
    this.syncSuggestions()
  }

  addToken({ name, address }) {
    const normalized = address.trim().toLowerCase()
    if (!normalized) return
    if (this.hasAddress(normalized)) return

    const token = this.templateTarget.content.firstElementChild.cloneNode(true)
    const valid = validAddress(normalized)
    token.dataset.address = normalized
    token.dataset.name = name || ""
    token.toggleAttribute("data-invalid", !valid)
    token.querySelector("[data-part='label']").textContent = name ? `${name}` : normalized
    token.title = normalized
    this.listTarget.insertBefore(token, this.entryTarget)
  }

  dropToken(token) {
    token.remove()
    this.syncHidden()
    this.syncSuggestions()
  }

  hasAddress(address) {
    return this.tokenTargets.some((token) => token.dataset.address === address)
  }

  syncHidden() {
    const addresses = this.tokenTargets.map((token) => token.dataset.address)
    const typed = this.inputTarget.value.trim()
    if (typed) addresses.push(typed)
    this.hiddenTarget.value = addresses.join(", ")
  }

  syncSuggestions() {
    if (!this.hasSuggestionsTarget) return

    const chosen = new Set(this.tokenTargets.map((token) => token.dataset.address))
    let shown = 0
    this.suggestionTargets.forEach((pill) => {
      const hidden = chosen.has(pill.dataset.address.toLowerCase())
      pill.hidden = hidden
      if (!hidden) shown += 1
    })
    this.suggestionsTarget.hidden = shown === 0
  }

  filterOptions() {
    if (!this.hasOptionsTarget) return

    const query = this.inputTarget.value.trim().toLowerCase()
    if (!query) return this.closeOptions()

    const chosen = new Set(this.tokenTargets.map((token) => token.dataset.address))
    const matches = []
    this.optionTargets.forEach((option) => {
      const address = option.dataset.address.toLowerCase()
      const name = (option.dataset.name || "").toLowerCase()
      const match = !chosen.has(address) && (address.includes(query) || name.includes(query))
      option.hidden = !match
      if (match) matches.push(option)
    })

    if (matches.length === 0) return this.closeOptions()

    this.optionsTarget.hidden = false
    this.inputTarget.setAttribute("aria-expanded", "true")
    this.activateOption(validAddress(query) ? null : matches[0])
  }

  visibleOptions() {
    if (!this.optionsOpen()) return []
    return this.optionTargets.filter((option) => !option.hidden)
  }

  optionsOpen() {
    return this.hasOptionsTarget && !this.optionsTarget.hidden
  }

  activateOption(option) {
    this.optionTargets.forEach((one) => one.setAttribute("aria-selected", String(one === option)))
    this.activeOption = option || null
    option?.scrollIntoView({ block: "nearest" })
  }

  closeOptions() {
    if (!this.hasOptionsTarget) return
    this.activeOption = null
    this.optionsTarget.hidden = true
    this.inputTarget.setAttribute("aria-expanded", "false")
  }
}
