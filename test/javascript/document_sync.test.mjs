import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { documentSyncParams, subscribeDocumentSync } from "services/document_sync_subscription"
import { reloadPage } from "services/tile"

test("documentSyncParams includes the editor schema version", () => {
  assert.deepEqual(documentSyncParams(42, 2), {
    channel: "DocumentSyncChannel",
    document_id: 42,
    schema_version: 2
  })
})

test("subscribeDocumentSync sends schema_version and triggers onRejected when refused", () => {
  /** @type {Array<{ params: Record<string, unknown>, callbacks: Record<string, any> }>} */
  const subscriptions = []
  const consumer = {
    subscriptions: {
      create(/** @type {Record<string, unknown>} */ params, /** @type {Record<string, any>} */ callbacks) {
        subscriptions.push({ params, callbacks })
        return { unsubscribe() {} }
      }
    }
  }

  /** @type {any[]} */
  const received = []
  let rejected = 0

  subscribeDocumentSync(consumer, {
    documentId: 7,
    schemaVersion: 2,
    onReceive: (data) => received.push(data),
    onRejected: () => { rejected += 1 }
  })

  assert.equal(subscriptions.length, 1)
  const created = subscriptions[0]
  assert.deepEqual(created.params, {
    channel: "DocumentSyncChannel",
    document_id: 7,
    schema_version: 2
  })

  created.callbacks.received({ type: "sync" })
  assert.deepEqual(received, [ { type: "sync" } ])

  created.callbacks.rejected()
  assert.equal(rejected, 1)
})

test("reloadPage reloads a tile in place and visits window.location outside a tile", () => {
  /** @type {string[]} */
  const tileCalls = []
  const tile = {
    replaceChildren() { tileCalls.push("replaceChildren") },
    reload() { tileCalls.push("reload") }
  }
  const tileElement = /** @type {any} */ ({
    closest(/** @type {string} */ selector) {
      return selector === "turbo-frame.tile-frame" ? tile : null
    }
  })

  /** @type {Array<{ url: string, options: Record<string, unknown> }>} */
  const visits = []
  const g = /** @type {any} */ (globalThis)
  const previousWindow = g.window
  const previousTurbo = g.Turbo

  try {
    g.window = { location: { href: "https://dobase.test/tools/1/docs/documents/2/edit" } }
    g.Turbo = {
      visit(/** @type {string} */ url, /** @type {Record<string, unknown>} */ options) {
        visits.push({ url, options })
      }
    }

    reloadPage(tileElement)
    assert.deepEqual(tileCalls, [ "replaceChildren", "reload" ])
    assert.deepEqual(visits, [])

    const pageElement = /** @type {any} */ ({ closest: () => null })
    reloadPage(pageElement)
    assert.deepEqual(visits, [
      { url: "https://dobase.test/tools/1/docs/documents/2/edit", options: { action: "replace" } }
    ])
  } finally {
    g.window = previousWindow
    g.Turbo = previousTurbo
  }
})

test("document editor controller keeps SCHEMA_VERSION in sync with DocumentSyncChannel", () => {
  const controllerSource = readFileSync(new URL("../../app/javascript/controllers/document_editor_controller.js", import.meta.url), "utf8")
  const channelSource = readFileSync(new URL("../../app/channels/document_sync_channel.rb", import.meta.url), "utf8")

  const clientMatch = controllerSource.match(/export const SCHEMA_VERSION = (\d+)/)
  const serverMatch = channelSource.match(/SCHEMA_VERSION = (\d+)/)

  assert.ok(clientMatch, "editor controller should define SCHEMA_VERSION")
  assert.ok(serverMatch, "DocumentSyncChannel should define SCHEMA_VERSION")
  assert.equal(clientMatch[1], serverMatch[1])
  assert.match(controllerSource, /schemaVersion:\s*SCHEMA_VERSION/)
  assert.match(controllerSource, /onRejected:\s*\(\)\s*=>\s*this\.startOver\(\)/)
  assert.match(controllerSource, /reloadPage\(this\.element\)/)
})
