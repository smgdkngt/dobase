import { Controller } from "@hotwired/stimulus"
import { openToolSettings, toolSettingsUrl } from "services/tool_settings"

export default class extends Controller {
  static values = {
    toolId: Number,
    toolName: String,
    tab: String
  }

  open(event) {
    event.preventDefault()
    event.stopPropagation()

    const opened = openToolSettings({
      toolId: this.toolIdValue,
      toolName: this.toolNameValue,
      tab: this.hasTabValue ? this.tabValue : null
    })

    if (!opened) {
      const url = toolSettingsUrl({ toolId: this.toolIdValue, tab: this.hasTabValue ? this.tabValue : null })
      if (url) window.location.href = url
    }
  }
}
