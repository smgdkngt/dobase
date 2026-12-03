import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { filename: String, content: String }

  download() {
    const blob = new Blob([this.contentValue], { type: "text/plain;charset=utf-8" })
    const url = URL.createObjectURL(blob)
    const link = document.createElement("a")
    link.href = url
    link.download = this.filenameValue
    this.element.appendChild(link)
    link.click()
    link.remove()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  }
}
