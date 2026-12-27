import { Controller } from "@hotwired/stimulus"
import consumer from "channels/consumer"
import { _ } from "services/i18n"

export default class extends Controller {
  static values = { toolId: Number }

  connect() {
    this.setupChannel()
  }

  disconnect() {
    this.channel?.unsubscribe()
  }

  setupChannel() {
    this.channel = consumer.subscriptions.create(
      { channel: "DocsChannel", tool_id: this.toolIdValue },
      {
        connected: () => this.channel.perform("request_editing"),
        received: (data) => this.handleMessage(data)
      }
    )
  }

  // The cards are looked up when the word comes: the list is drawn again while it is
  // open (live_controller.js), so they come and go
  handleMessage(data) {
    switch (data.type) {
      case "locked":
        this.showEditing(this.cardOf(data.document_id), data.user_name)
        break
      case "unlocked":
        this.showEditing(this.cardOf(data.document_id), null)
        break
      case "editing": {
        const writers = new Map(data.documents.map((document) => [ String(document.document_id), document.user_name ]))
        for (const card of this.element.querySelectorAll("[data-document-id]")) {
          this.showEditing(card, writers.get(card.dataset.documentId))
        }
        break
      }
    }
  }

  cardOf(id) {
    return this.element.querySelector(`[data-document-id="${Number(id)}"]`)
  }

  showEditing(card, name) {
    if (!card) return

    const user = card.querySelector("[data-editing-user]")
    const label = card.querySelector("[data-editing-label]")
    card.querySelector("[data-editing-indicator]")?.classList.toggle("hidden", !name)
    label?.classList.toggle("hidden", !name)
    if (!name) return

    if (user) user.textContent = name
    if (label) label.textContent = _("%{locked_by_name} is editing", { locked_by_name: name })
  }
}
