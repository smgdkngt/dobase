import test from "node:test"
import assert from "node:assert/strict"
import { toolSettingsUrl, openToolSettings } from "services/tool_settings"

test("toolSettingsUrl builds the edit URL with optional tab and share_group_id", () => {
  assert.equal(toolSettingsUrl({}), null)
  assert.equal(toolSettingsUrl({ toolId: 42 }), "/tools/42/edit")
  assert.equal(toolSettingsUrl({ toolId: 42, tab: "collaborators" }), "/tools/42/edit?tab=collaborators")
  assert.equal(
    toolSettingsUrl({ toolId: 42, tab: "collaborators", shareGroupId: 7 }),
    "/tools/42/edit?tab=collaborators&share_group_id=7"
  )
})

test("openToolSettings updates modal title, loads frame, and opens dialog", () => {
  class FakeDialog {
    constructor() {
      this.open = false
      this.shown = 0
    }
    showModal() {
      this.open = true
      this.shown += 1
    }
  }

  const dialog = new FakeDialog()
  const title = { textContent: "Edit tool", dataset: { defaultTitle: "Edit tool" } }
  let replaced = 0
  let reloaded = 0
  /** @type {string | null} */
  let src = null
  const frame = {
    getAttribute: (/** @type {string} */ name) => (name === "src" ? src : null),
    setAttribute: (/** @type {string} */ name, /** @type {string} */ value) => { if (name === "src") src = value },
    replaceChildren: () => { replaced += 1 },
    reload: () => { reloaded += 1 }
  }

  const prevDialog = globalThis.HTMLDialogElement
  const prevDocument = globalThis.document
  globalThis.HTMLDialogElement = /** @type {any} */ (FakeDialog)
  globalThis.document = /** @type {any} */ ({
    getElementById: (/** @type {string} */ id) => (/** @type {Record<string, unknown>} */ ({
      "edit-tool-modal": dialog,
      "edit-tool-form": frame,
      "edit-tool-modal-title": title
    }))[id] || null
  })

  try {
    assert.equal(openToolSettings({ toolId: 12, toolName: "Team Chat", tab: "collaborators" }), true)
    assert.equal(title.textContent, "Team Chat")
    assert.equal(src, "/tools/12/edit?tab=collaborators")
    assert.equal(replaced, 1)
    assert.equal(reloaded, 0)
    assert.equal(dialog.shown, 1)

    assert.equal(openToolSettings({ toolId: 12, toolName: "Team Chat", tab: "collaborators" }), true)
    assert.equal(reloaded, 1)
    assert.equal(dialog.shown, 1)

    assert.equal(openToolSettings({ toolId: 15 }), true)
    assert.equal(title.textContent, "Edit tool")
    assert.equal(src, "/tools/15/edit")
    assert.equal(replaced, 2)
  } finally {
    globalThis.HTMLDialogElement = prevDialog
    globalThis.document = prevDocument
  }
})
