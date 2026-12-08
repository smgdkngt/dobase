import { Controller } from "@hotwired/stimulus"
import { api } from "services/api"
import { showFlash } from "services/flash"
import { reportPresence } from "services/presence"
import { pageInUse, unsentText } from "services/page_in_use"
import { pageAddress, visitPage, tileOf } from "services/tile"
import { addAgainLater, forgetAddAgain, takeAddAgain } from "services/add_again"
import { _ } from "services/i18n"

// What a drawing of the page after adding a card ends with, whichever way it came
const DRAWN = [ "turbo:load", "turbo:morph", "turbo:frame-render" ]

const PHONE = "(max-width: 639px)"

export default class extends Controller {
  static targets = ["columns", "cardModal", "cardDetailDialog", "addCardForm", "addCardInput", "addCardBtn", "archivedSection", "archivedToggle", "archivedToggleLabel"]
  static values = { toolId: String }

  // ── Card detail modal ──

  connect() {
    this._adding = this._noteAdding.bind(this)
    this._added = this._noteAdded.bind(this)
    this._addAgain = this._openAddAgain.bind(this)
    this.element.addEventListener("turbo:submit-start", this._adding)
    this.element.addEventListener("turbo:submit-end", this._added)
    DRAWN.forEach((name) => document.addEventListener(name, this._addAgain))
    this._openAddAgain()

    if (this.hasCardDetailDialogTarget) {
      this._onModalClose = () => {
        reportPresence(null)
        if (!this.cardDetailDialogTarget.open) {
          this._markOpenCard(null)
          this._returnFocus()
          delete this.cardDetailDialogTarget.dataset.docked
          delete this.cardDetailDialogTarget.dataset.liveBusy
          delete this.cardDetailDialogTarget.dataset.openCard
        }
        // Closed because the page is going elsewhere: that visit stands
        if ("closedForNavigation" in this.cardDetailDialogTarget.dataset) {
          delete this.cardDetailDialogTarget.dataset.closedForNavigation
          return
        }
        // The dialog's "close" event doesn't fire until its CSS closing
        // transition finishes (allow-discrete keeps it in the top layer
        // until then), so this flag is consumed here rather than cleared
        // on a timer — a fixed delay would race the transition duration.
        if (this._suppressCloseVisit) {
          this._suppressCloseVisit = false
          return
        }
        // Opened again before this close was heard (the next card clicked while the dialog
        // was fading out): the visit would close it. Its own close brings the refresh.
        if (this.cardDetailDialogTarget.open) return

        const url = pageAddress(this.element)
        url.searchParams.delete("card")
        this._refreshingAfterClose = true
        visitPage(this.element, url)
      }
      this.cardDetailDialogTarget.addEventListener("close", this._onModalClose)
      this._onEscape = this._closeOnEscape.bind(this)
      this.element.addEventListener("keydown", this._onEscape)
      this._onLooseEscape = this._closeOnLooseEscape.bind(this)
      document.documentElement.addEventListener("keydown", this._onLooseEscape)
      this._onSheetMorph = this._keepSheet.bind(this)
      this.cardDetailDialogTarget.addEventListener("turbo:before-morph-element", this._onSheetMorph)
      this._onDrawn = this._sheetAfterDrawing.bind(this)
      DRAWN.forEach((name) => document.addEventListener(name, this._onDrawn))
      this._onRender = this._carrySheet.bind(this)
      document.addEventListener("turbo:before-render", this._onRender)
      document.addEventListener("turbo:before-frame-render", this._onRender)
      this._onCardChanged = this._cardChanged.bind(this)
      this.cardDetailDialogTarget.addEventListener("turbo:frame-load", this._onCardChanged)
      this.cardDetailDialogTarget.addEventListener("board-card:saved", this._onCardChanged)
      this._onBeforeRender = this._keepWhatWasStarted.bind(this)
      document.addEventListener("turbo:before-render", this._onBeforeRender)

      // Auto-open card if ?card=ID is in the URL
      const cardId = pageAddress(this.element).searchParams.get("card")
      if (cardId) this.#openCardById(cardId)
    }
  }

  disconnect() {
    this.element.removeEventListener("turbo:submit-start", this._adding)
    this.element.removeEventListener("turbo:submit-end", this._added)
    DRAWN.forEach((name) => document.removeEventListener(name, this._addAgain))

    if (this.hasCardDetailDialogTarget && this._onModalClose) {
      this.cardDetailDialogTarget.removeEventListener("close", this._onModalClose)
      this.cardDetailDialogTarget.removeEventListener("turbo:frame-load", this._onCardChanged)
      this.cardDetailDialogTarget.removeEventListener("board-card:saved", this._onCardChanged)
      this.element.removeEventListener("keydown", this._onEscape)
      document.documentElement.removeEventListener("keydown", this._onLooseEscape)
      this.cardDetailDialogTarget.removeEventListener("turbo:before-morph-element", this._onSheetMorph)
      DRAWN.forEach((name) => document.removeEventListener(name, this._onDrawn))
      document.removeEventListener("turbo:before-render", this._onRender)
      document.removeEventListener("turbo:before-frame-render", this._onRender)
      document.removeEventListener("turbo:before-render", this._onBeforeRender)
    }
  }

  // The refresh after a close takes a moment to arrive. Whatever was started in the
  // meantime (the next card opened, a title being typed) would be closed and emptied by
  // it, so then it is let go: the address is right already, and the page catches up at
  // the next close or save.
  _keepWhatWasStarted(event) {
    if (!this._refreshingAfterClose) return

    this._refreshingAfterClose = false
    if (pageInUse()) event.detail.render = () => {}
  }

  openCard(event) {
    // An archived card says it with a param: it is no data-card-id, which the
    // board drags and counts
    const cardId = event.params.cardId || event.currentTarget.dataset.cardId
    this.#openCardById(cardId)
  }

  // A card is a role="button" div (it also has to be draggable), so Enter and
  // Space have to open it the way a real button would.
  openCardKey(event) {
    if (event.key !== "Enter" && event.key !== " ") return
    event.preventDefault()
    this.#openCardById(event.currentTarget.dataset.cardId)
  }

  #openCardById(cardId) {
    const url = `/tools/${this.toolIdValue}/board/cards/${cardId}`
    reportPresence(`card:${cardId}`)

    // Open immediately with a skeleton so the dialog's entrance isn't spent
    // staring at a blank sheet — content swaps in once the fetch resolves.
    if (this.hasCardModalTarget) {
      this.cardModalTarget.innerHTML = this._cardSkeletonHTML()
    }
    if (this.hasCardDetailDialogTarget) this.cardDetailDialogTarget.dataset.openCard = cardId
    this._markOpenCard(cardId)
    if (this.hasCardDetailDialogTarget) this._showSheet()

    fetch(url, {
      headers: {
        "Accept": "text/html",
        "X-Requested-With": "XMLHttpRequest"
      }
    })
      .then(response => {
        // A missing card 404s server-side and redirects (eventually back to
        // this same board). Following that would inject a whole copy of the
        // page into the modal, whose own board controller would repeat the
        // same auto-open and nest again. Bail out instead.
        if (!response.ok || response.redirected) {
          // Close without the "close" listener's own Turbo.visit — we're
          // already clearing the ?card= param below, and a second full-page
          // visit here would wipe out the flash we're about to show.
          if (this.hasCardDetailDialogTarget) {
            this._suppressCloseVisit = true
            this.cardDetailDialogTarget.close()
          }
          this._clearCardParam()
          showFlash(_("This card no longer exists."))
          return null
        }
        return response.text()
      })
      .then(html => {
        if (html === null) return
        if (this.hasCardModalTarget) {
          this.cardModalTarget.innerHTML = html
          // The dialog opened on a skeleton, so it kept the focus itself. Hand it
          // to the card, where the first Tab lands on its own buttons.
          this.cardModalTarget.querySelector("[autofocus], button, a[href]")?.focus()
        }
      })
      .catch(error => {
        console.error("Error loading card:", error)
      })
  }

  _cardSkeletonHTML() {
    return `
      <div class="card-sheet-content">
        <div class="card-sheet-top"><div class="skeleton h-4 w-24"></div></div>
        <div class="card-sheet-body flex flex-col gap-3">
          <div class="skeleton h-6 w-2/3"></div>
          <div class="skeleton h-4 w-full mt-4"></div>
          <div class="skeleton h-4 w-full"></div>
          <div class="skeleton h-4 w-5/6"></div>
          <div class="skeleton h-4 w-1/2"></div>
        </div>
      </div>
    `
  }

  _showSheet() {
    const sheet = this.cardDetailDialogTarget
    if (sheet.open) return

    const phone = matchMedia(PHONE).matches
    sheet.classList.toggle("modal-dialog", phone)
    sheet.toggleAttribute("data-docked", !phone)
    sheet.dataset.liveBusy = ""
    phone ? sheet.showModal() : sheet.show()
  }

  get _openedCardId() {
    return this.hasCardDetailDialogTarget ? this.cardDetailDialogTarget.dataset.openCard : null
  }

  _carrySheet(event) {
    const sheet = this.cardDetailDialogTarget
    if (!sheet.open || !sheet.hasAttribute("data-docked") || event.detail.renderMethod === "morph") return
    if (event.type === "turbo:before-frame-render" && !event.target.contains(this.element)) return

    const fresh = (event.detail.newFrame || event.detail.newBody)?.querySelector("#card-detail-modal")
    if (fresh?.closest("[data-board-tool-id-value]")?.dataset.boardToolIdValue === this.toolIdValue) fresh.replaceWith(sheet)
  }

  _keepSheet(event) {
    if (event.target === this.cardDetailDialogTarget && this.cardDetailDialogTarget.open) event.preventDefault()
  }

  _sheetAfterDrawing() {
    const sheet = this.cardDetailDialogTarget
    if (!sheet.open || !this._openedCardId) return

    const id = this._openedCardId
    const there = this.element.querySelector(`#board-card-${id}, [data-archived-card="${id}"]`)
    there ? this._markOpenCard(id) : sheet.close()
  }

  _closeOnLooseEscape(event) {
    if (tileOf(this.element) || document.activeElement !== document.body) return
    this._closeOnEscape(event)
  }

  _closeOnEscape(event) {
    const sheet = this.cardDetailDialogTarget
    if (event.key !== "Escape" || event.defaultPrevented || !sheet.open || sheet.matches(":modal")) return
    if (document.querySelector("dialog:modal, :popover-open")) return

    const field = event.composedPath()[0] || event.target
    const typing = field.isContentEditable || field.matches?.("input, textarea, select")
    if (typing && !sheet.contains(field) && !sheet.contains(document.activeElement)) return

    event.preventDefault()
    sheet.close()
  }

  _markOpenCard(cardId) {
    this.element.querySelectorAll(".board-card[aria-current]").forEach((card) => card.removeAttribute("aria-current"))
    if (cardId) this.element.querySelector(`#board-card-${cardId}`)?.setAttribute("aria-current", "true")
  }

  _returnFocus() {
    const active = document.activeElement
    const lost = !active || active === document.body || this.cardDetailDialogTarget.contains(active) || active.matches(".board-card")
    const card = this._openedCardId && this.element.querySelector(`#board-card-${this._openedCardId}`)
    if (lost && card) card.focus({ preventScroll: true })
  }

  async _cardChanged() {
    if (!this.hasColumnsTarget) return

    const response = await fetch(pageAddress(this.element), { headers: { "Accept": "text/html", "X-Tile": "1" } })
    if (!response.ok) return
    const fresh = new DOMParser().parseFromString(await response.text(), "text/html").getElementById(this.columnsTarget.id)
    if (!fresh || !this.columnsTarget.isConnected || unsentText(this.columnsTarget) || this.columnsTarget.querySelector(".board-column-name-input")) return

    Turbo.morphElements(this.columnsTarget, fresh)
    this._markOpenCard(this.cardDetailDialogTarget.open ? this._openedCardId : null)
  }

  _clearCardParam() {
    // (a tile in the workspace's page has no address in the window's)
    if (tileOf(this.element)) return

    const url = new URL(window.location.href)
    url.searchParams.delete("card")
    window.history.replaceState(history.state, "", url)
  }

  // ── Column collapse ──

  collapseColumn(event) {
    event.stopPropagation()
    this.#toggleColumnCollapse(event.currentTarget.dataset.columnId, true)
  }

  expandColumn(event) {
    this.#toggleColumnCollapse(event.currentTarget.dataset.columnId, false)
  }

  #toggleColumnCollapse(columnId, collapsed) {
    const column = document.getElementById(`board-column-${columnId}`)
    column.classList.toggle("collapsed", collapsed)
    api(`/tools/${this.toolIdValue}/board/columns/${columnId}`, "PATCH", { collapsed })
  }

  // ── Column rename ──

  // Renaming is a double-click on the column name; Enter and Space on the
  // focused name do the same thing for keyboard users.
  startRenameColumnKey(event) {
    if (event.key !== "Enter" && event.key !== " ") return
    event.preventDefault()
    this.startRenameColumn(event)
  }

  startRenameColumn(event) {
    const span = event.currentTarget
    const columnId = span.dataset.columnId
    const currentName = span.textContent.trim()

    const input = document.createElement("input")
    input.type = "text"
    input.value = currentName
    input.className = "board-column-name-input"

    const finishRename = async () => {
      const newName = input.value.trim()
      if (newName && newName !== currentName) {
        await api(`/tools/${this.toolIdValue}/board/columns/${columnId}`, "PATCH", { name: newName })
        span.textContent = newName
      }
      input.replaceWith(span)
    }

    input.addEventListener("blur", finishRename)
    input.addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); input.blur() }
      if (e.key === "Escape") { input.value = currentName; input.blur() }
    })

    span.replaceWith(input)
    input.focus()
    input.select()
  }

  // ── Archived cards toggle ──

  toggleArchived(event) {
    const columnId = event.currentTarget.dataset.columnId
    const section = this.archivedSectionTargets.find(s => s.dataset.columnId === columnId)
    const label = this.archivedToggleLabelTargets.find(l => l.dataset.columnId === columnId)
    if (section) {
      const isHidden = !section.classList.contains("flex")
      section.classList.toggle("hidden", !isHidden)
      section.classList.toggle("flex", isHidden)
      event.currentTarget.setAttribute("aria-expanded", String(isHidden))
      if (label) {
        const count = label.textContent.match(/\d+/)?.[0] || ""
        label.textContent = isHidden ? _("Hide %{count} archived", { count }) : _("%{count} archived", { count })
      }
    }
  }

  // ── Add card form ──

  // To the column the card you are on is in (the arrow keys go from card to card);
  // the first column when you are on none
  addCardToFirstColumn() {
    const columnId = document.activeElement?.closest?.("[data-column-id]")?.dataset.columnId
    const shown = (add) => add.getClientRects().length > 0
    const button = this.addCardBtnTargets.find((add) => add.dataset.columnId === columnId && shown(add)) || this.addCardBtnTargets.find(shown)
    if (button) return button.click()

    const first = this.addCardBtnTargets[0]
    if (!first) return
    this.#toggleColumnCollapse(first.dataset.columnId, false)
    first.click()
  }

  showAddCard(event) {
    const columnId = event.currentTarget.dataset.columnId
    const form = this.addCardFormTargets.find(f => f.dataset.columnId === columnId)
    const input = this.addCardInputTargets.find(i => i.dataset.columnId === columnId)
    const button = this.addCardBtnTargets.find(b => b.dataset.columnId === columnId)
    if (form) {
      button?.classList.add("hidden")
      form.classList.add("active")
      input?.focus()
    }
  }

  hideAddCard(event) {
    const columnId = event.currentTarget.dataset.columnId
    this._hideAddCardForm(columnId)
  }

  addCardKeydown(event) {
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault()
      event.target.form.requestSubmit()
    }
    if (event.key === "Escape") {
      this._hideAddCardForm(event.currentTarget.dataset.columnId)
    }
  }

  // A card added from a column's field: the page drawn after it opens that field again,
  // so the next card is typed straight away
  _noteAdding(event) {
    const form = this.addCardFormTargets.find((add) => add.contains(event.target))
    if (form) addAgainLater(`board-${this.toolIdValue}`, form.dataset.columnId)
  }

  _noteAdded(event) {
    const form = this.addCardFormTargets.find((add) => add.contains(event.target))
    if (form && !event.detail.success) forgetAddAgain()
  }

  _openAddAgain() {
    // Not drawn again yet (another tile was): the field it went from is still open
    if (this.addCardFormTargets.some((form) => form.classList.contains("active"))) return

    const columnId = takeAddAgain(`board-${this.toolIdValue}`)
    if (!columnId) return

    const form = this.addCardFormTargets.find(f => f.dataset.columnId === columnId)
    const input = this.addCardInputTargets.find(i => i.dataset.columnId === columnId)
    const button = this.addCardBtnTargets.find(b => b.dataset.columnId === columnId)
    if (!form || !input) return

    button?.classList.add("hidden")
    form.classList.add("active")
    input.value = ""
    input.focus()
  }

  // ── Private ──

  _hideAddCardForm(columnId) {
    const form = this.addCardFormTargets.find(f => f.dataset.columnId === columnId)
    const input = this.addCardInputTargets.find(i => i.dataset.columnId === columnId)
    if (form) {
      form.classList.remove("active")
      if (input) input.value = ""
      const btn = this.addCardBtnTargets.find(b => b.dataset.columnId === columnId)
      if (btn) btn.classList.remove("hidden")
    }
  }
}
