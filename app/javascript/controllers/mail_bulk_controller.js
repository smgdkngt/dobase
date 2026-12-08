import { Controller } from "@hotwired/stimulus"
import { typing } from "services/typing"

const LONG_PRESS = 500
const STILL = 10

// Manages bulk selection in the mail list: select-all, per-row checkboxes,
// showing/hiding the bulk-action toolbar, and submitting move-to-folder.
export default class extends Controller {
  static targets = ["checkbox", "selectAll", "actions", "banner", "pageNotice", "allNotice", "selectAllInput", "confirmButton"]
  static values = { tool: String }

  connect() {
    this.allMatching = false
    this.hadPicked = false
  }

  disconnect() {
    clearTimeout(this.holding?.timer)
  }

  get selecting() {
    return this.element.hasAttribute("data-selecting")
  }

  start() {
    this.element.setAttribute("data-selecting", "")
    // What is ticked is only known here, and gone when the page is drawn again: it
    // waits with that while something is (live_controller.js)
    this.element.setAttribute("data-live-busy", "")
  }

  leave() {
    this.checkboxTargets.forEach(cb => cb.checked = false)
    this.setAllMatching(false)
    this.hadPicked = false
    this.anchor = null
    this.element.removeAttribute("data-selecting")
    this.element.removeAttribute("data-live-busy")
    this.updateActions()
  }

  chosen(event) {
    const entry = event.target.closest?.("[data-mail-select]")
    if (!entry || entry.dataset.mailSelect !== String(this.toolValue)) return
    this.start()
    this.updateActions()
  }

  clicked(event) {
    const row = this.rowOf(event.target)
    if (!row || event.target.matches("input[type=checkbox]")) return
    if (this.swallowClick) {
      this.swallowClick = false
      return this.stop(event)
    }
    if (event.button !== 0) return
    const modified = event.shiftKey || event.metaKey || event.ctrlKey
    if (!modified && !this.selecting) return

    this.stop(event)
    if (event.shiftKey && this.anchor && this.anchor !== row) this.pickRun(row)
    else this.flip(row)
  }

  keyed(event) {
    if (event.key !== " " || event.altKey || event.ctrlKey || event.metaKey) return
    const row = this.rowOf(event.target)
    if (!row || !event.target.matches("a[href]")) return
    event.preventDefault()
    if (event.shiftKey && this.anchor && this.anchor !== row) this.pickRun(row)
    else this.flip(row)
  }

  escaped(event) {
    if (event.key !== "Escape" || !this.selecting || event.defaultPrevented) return
    if (typing(event) || document.querySelector("dialog[open], :popover-open")) return
    const tile = this.element.closest(".tile-frame")
    if (tile && !tile.contains(document.activeElement)) return
    event.preventDefault()
    event.stopPropagation()
    this.leave()
  }

  pressed(event) {
    if (event.pointerType !== "touch") return
    const row = this.rowOf(event.target)
    if (!row || event.target.matches("input[type=checkbox]")) return
    clearTimeout(this.holding?.timer)
    this.holding = {
      x: event.clientX,
      y: event.clientY,
      timer: setTimeout(() => {
        this.holding = null
        this.swallowClick = true
        setTimeout(() => { this.swallowClick = false }, 800)
        this.flip(row)
      }, LONG_PRESS)
    }
  }

  moved(event) {
    if (!this.holding) return
    if (Math.hypot(event.clientX - this.holding.x, event.clientY - this.holding.y) > STILL) this.released()
  }

  released() {
    clearTimeout(this.holding?.timer)
    this.holding = null
  }

  held(event) {
    if (!this.rowOf(event.target)) return
    if (this.holding || this.swallowClick) event.preventDefault()
  }

  toggleAll() {
    const checked = this.selectAllTarget.checked
    this.checkboxTargets.forEach(cb => cb.checked = checked)
    this.setAllMatching(false)
    this.updateActions()
  }

  toggle(event) {
    // Keep ticking the box from triggering the row's navigation.
    event.stopPropagation()
    this.anchor = this.rowOf(event.currentTarget)
    if (!event.currentTarget.checked) this.setAllMatching(false)
    this.updateActions()
  }

  flip(row) {
    const box = this.boxOf(row)
    if (!box) return
    if (!this.selecting) this.start()
    box.checked = !box.checked
    this.anchor = row
    if (!box.checked) this.setAllMatching(false)
    this.updateActions()
  }

  pickRun(row) {
    const rows = this.checkboxTargets.map(cb => this.rowOf(cb))
    const from = rows.indexOf(this.anchor)
    const to = rows.indexOf(row)
    if (from < 0 || to < 0) return this.flip(row)
    if (!this.selecting) this.start()
    rows.slice(Math.min(from, to), Math.max(from, to) + 1).forEach(each => { this.boxOf(each).checked = true })
    this.updateActions()
  }

  selectAllMatching() {
    this.checkboxTargets.forEach(cb => cb.checked = true)
    this.selectAllTarget.checked = true
    this.selectAllTarget.indeterminate = false
    this.setAllMatching(true)
    this.updateActions()
  }

  clearSelection() {
    this.checkboxTargets.forEach(cb => cb.checked = false)
    this.selectAllTarget.checked = false
    this.selectAllTarget.indeterminate = false
    this.setAllMatching(false)
    this.updateActions()
  }

  updateActions() {
    const checkedCount = this.checkboxTargets.filter(cb => cb.checked).length
    const anyChecked = checkedCount > 0
    const allOnPageChecked = this.checkboxTargets.length > 0 && checkedCount === this.checkboxTargets.length

    this.checkboxTargets.forEach(cb => this.rowOf(cb)?.toggleAttribute("data-picked", cb.checked))
    if (anyChecked) {
      this.hadPicked = true
      if (!this.selecting) this.start()
    } else if (this.hadPicked && this.selecting) {
      return this.leave()
    }

    if (!allOnPageChecked) this.setAllMatching(false)
    if (this.hasSelectAllTarget) {
      this.selectAllTarget.checked = allOnPageChecked
      this.selectAllTarget.indeterminate = anyChecked && !allOnPageChecked
    }

    if (this.hasActionsTarget) this.actionsTarget.classList.toggle("hidden", !anyChecked)

    if (this.hasBannerTarget) {
      this.bannerTarget.hidden = !allOnPageChecked
      if (this.hasPageNoticeTarget) this.pageNoticeTarget.hidden = this.allMatching
      if (this.hasAllNoticeTarget) this.allNoticeTarget.hidden = !this.allMatching
    }
  }

  setAllMatching(active) {
    this.allMatching = active
    if (this.hasSelectAllInputTarget) this.selectAllInputTarget.value = active ? "1" : ""
    this.checkboxTargets.forEach(cb => cb.name = active ? "" : "message_ids[]")
    this.confirmButtonTargets.forEach(btn => {
      if (active && btn.dataset.selectAllConfirm) {
        btn.dataset.turboConfirm = btn.dataset.selectAllConfirm
        if (btn.dataset.selectAllConfirmButton) btn.dataset.turboConfirmButton = btn.dataset.selectAllConfirmButton
      } else {
        delete btn.dataset.turboConfirm
        delete btn.dataset.turboConfirmButton
      }
    })
  }

  moveToFolder(event) {
    this.setHidden("action_type", "move_to_folder")
    this.setHidden("target_folder", event.currentTarget.dataset.folder)
    this.element.requestSubmit()
  }

  setHidden(name, value) {
    let input = this.element.querySelector(`input[type="hidden"][name="${name}"]`)
    if (!input) {
      input = document.createElement("input")
      input.type = "hidden"
      input.name = name
      this.element.appendChild(input)
    }
    input.value = value
  }

  rowOf(element) {
    const row = element?.closest?.(".mail-list-item")
    return row && this.element.contains(row) ? row : null
  }

  boxOf(row) {
    return row?.querySelector("input[data-mail-bulk-target='checkbox']")
  }

  stop(event) {
    event.preventDefault()
    event.stopPropagation()
  }
}
