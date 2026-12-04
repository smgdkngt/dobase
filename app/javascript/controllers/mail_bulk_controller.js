import { Controller } from "@hotwired/stimulus"

// Manages bulk selection in the mail list: select-all, per-row checkboxes,
// showing/hiding the bulk-action toolbar, and submitting move-to-folder.
export default class extends Controller {
  static targets = ["checkbox", "selectAll", "actions", "banner", "pageNotice", "allNotice", "selectAllInput", "confirmButton"]

  connect() {
    this.allMatching = false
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
    if (!event.currentTarget.checked) this.setAllMatching(false)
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

    if (!allOnPageChecked) this.setAllMatching(false)
    if (this.hasSelectAllTarget) {
      this.selectAllTarget.checked = allOnPageChecked
      this.selectAllTarget.indeterminate = anyChecked && !allOnPageChecked
    }

    this.actionsTarget.classList.toggle("hidden", !anyChecked)
    // What is ticked is only known here, and gone when the page is drawn again: it
    // waits with that while something is (live_controller.js)
    this.actionsTarget.toggleAttribute("data-live-busy", anyChecked)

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
}
