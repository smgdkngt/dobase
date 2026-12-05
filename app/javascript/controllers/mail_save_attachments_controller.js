import { Controller } from "@hotwired/stimulus"
import { csrfToken } from "services/api"
import { showFlash } from "services/flash"
import { play } from "services/sound"
import { _, n_ } from "services/i18n"

export default class extends Controller {
  static targets = ["dialog", "list", "choice"]

  open(event) {
    if (!this.hasDialogTarget) return

    this.sgid = event.currentTarget.dataset.saveSgid
    let names = []
    try {
      names = JSON.parse(event.currentTarget.dataset.saveNames || "[]")
    } catch {
      names = []
    }

    if (this.hasListTarget) {
      this.listTarget.replaceChildren(...names.map((name) => {
        const item = document.createElement("li")
        item.textContent = name
        return item
      }))
    }

    this.choiceTargets.forEach((button) => { button.disabled = false })
    this.saving = false
    this.dialogTarget.showModal()
  }

  async save(event) {
    if (this.saving || !this.sgid) return

    const { uploadUrl, toolName } = event.currentTarget.dataset
    if (!uploadUrl) return

    this.saving = true
    this.choiceTargets.forEach((button) => { button.disabled = true })

    try {
      const response = await Turbo.fetch(uploadUrl, {
        method: "POST",
        headers: {
          "Accept": "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": csrfToken()
        },
        body: JSON.stringify({ dropped: this.sgid })
      })

      const text = await response.text()
      let body = null
      try {
        body = text ? JSON.parse(text) : null
      } catch {
        body = null
      }

      if (!response.ok) {
        play("error")
        const message = body?.error || (Array.isArray(body?.errors) ? body.errors.join(", ") : null) || _("Couldn't save attachments")
        showFlash(message)
        return
      }

      const count = Array.isArray(body) ? body.length : 1
      this.dialogTarget.close()
      play("drop")
      showFlash(n_("Saved %{count} attachment to %{tool}", "Saved %{count} attachments to %{tool}", count, { tool: toolName }), "notice")
    } catch {
      play("error")
      showFlash(_("Couldn't save attachments"))
    } finally {
      this.saving = false
      this.choiceTargets.forEach((button) => { button.disabled = false })
    }
  }
}
