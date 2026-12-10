import { Controller } from "@hotwired/stimulus"
import { csrfToken } from "services/api"
import { openPage, visitPage } from "services/tile"

export default class extends Controller {
  static targets = ["dialog", "list", "empty", "input", "error"]
  static values = {
    accountLabels: { type: Array, default: [] },
    errorMessage: { type: String, default: "Could not update label" }
  }

  open(event) {
    event.currentTarget.closest("[popover]:popover-open")?.hidePopover()
    const { labelsUrl, currentLabels } = event.currentTarget.dataset
    if (!labelsUrl) return

    this.labelsUrl = labelsUrl
    this.dirty = false
    this.current = new Map()
    for (const name of this.parseLabels(currentLabels)) {
      this.current.set(name.toLowerCase(), name)
    }

    const merged = new Map()
    for (const name of this.accountLabelsValue) {
      merged.set(name.toLowerCase(), name)
    }
    for (const [key, name] of this.current.entries()) {
      if (!merged.has(key)) merged.set(key, name)
    }
    this.allLabels = Array.from(merged.values()).sort((a, b) => a.localeCompare(b, undefined, { sensitivity: "base" }))

    this.clearError()
    this.renderList()
    this.inputTarget.value = ""
    this.dialogTarget.showModal()

    const firstCheckbox = this.listTarget.querySelector("input[type='checkbox']")
    ;(firstCheckbox || this.inputTarget).focus()
  }

  async toggle(event) {
    const checkbox = event.currentTarget
    const name = checkbox.value
    const adding = checkbox.checked
    checkbox.disabled = true
    this.clearError()

    try {
      const response = adding
        ? await this.request(this.labelsUrl, "POST", { name })
        : await this.request(`${this.labelsUrl}/${encodeURIComponent(name)}`, "DELETE")

      if (!response.ok) {
        checkbox.checked = !adding
        this.showError(await this.extractError(response))
        return
      }

      if (adding) {
        this.current.set(name.toLowerCase(), name)
      } else {
        this.current.delete(name.toLowerCase())
      }
      this.dirty = true
    } catch {
      checkbox.checked = !adding
      this.showError(this.errorMessageValue)
    } finally {
      checkbox.disabled = false
    }
  }

  async create(event) {
    event.preventDefault()
    const name = this.inputTarget.value.trim()
    if (!name || !this.labelsUrl) return

    this.clearError()
    this.inputTarget.disabled = true

    try {
      const response = await this.request(this.labelsUrl, "POST", { name })
      if (!response.ok) {
        this.showError(await this.extractError(response))
        return
      }

      const data = await response.json().catch(() => ({}))
      const saved = (data && data.label) || name
      const key = saved.toLowerCase()
      this.current.set(key, saved)
      if (!this.allLabels.some((existing) => existing.toLowerCase() === key)) {
        this.allLabels = [...this.allLabels, saved].sort((a, b) => a.localeCompare(b, undefined, { sensitivity: "base" }))
      }
      if (!this.accountLabelsValue.some((existing) => existing.toLowerCase() === key)) {
        this.accountLabelsValue = [...this.accountLabelsValue, saved]
      }
      this.dirty = true
      this.inputTarget.value = ""
      this.renderList()
    } catch {
      this.showError(this.errorMessageValue)
    } finally {
      this.inputTarget.disabled = false
      this.inputTarget.focus()
    }
  }

  closed() {
    if (!this.dirty) return
    this.dirty = false
    visitPage(this.element)
  }

  filter(event) {
    event.preventDefault()
    event.stopPropagation()
    const url = event.currentTarget.dataset.url
    if (url) openPage(this.element, url)
  }

  renderList() {
    this.listTarget.replaceChildren()
    this.emptyTarget.hidden = this.allLabels.length > 0

    for (const name of this.allLabels) {
      const row = document.createElement("label")
      row.className = "mail-label-option"

      const checkbox = document.createElement("input")
      checkbox.type = "checkbox"
      checkbox.className = "mail-label-checkbox"
      checkbox.value = name
      checkbox.checked = this.current.has(name.toLowerCase())
      checkbox.dataset.action = "change->mail-labels#toggle"

      const text = document.createElement("span")
      text.className = "truncate"
      text.dir = "auto"
      text.textContent = name

      row.append(checkbox, text)
      this.listTarget.append(row)
    }
  }

  request(url, method, body = null) {
    const headers = {
      "Accept": "application/json",
      "X-CSRF-Token": csrfToken()
    }
    const options = { method, headers }
    if (body) {
      headers["Content-Type"] = "application/json"
      options.body = JSON.stringify(body)
    }
    return Turbo.fetch(url, options)
  }

  async extractError(response) {
    try {
      const data = await response.json()
      if (Array.isArray(data?.errors) && data.errors.length > 0) return data.errors.join(", ")
      if (typeof data?.error === "string" && data.error) return data.error
    } catch {
      // ignore non-JSON body
    }
    return this.errorMessageValue
  }

  showError(message) {
    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
  }

  clearError() {
    this.errorTarget.textContent = ""
    this.errorTarget.hidden = true
  }

  parseLabels(raw) {
    try {
      const parsed = JSON.parse(raw || "[]")
      return Array.isArray(parsed) ? parsed : []
    } catch {
      return []
    }
  }
}
