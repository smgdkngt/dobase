import { describe, it } from "node:test"
import assert from "node:assert/strict"
import { disabledFolderIds, moveItems } from "services/file_move"

describe("disabledFolderIds", () => {
  /** @type {import("services/file_move").Destination[]} */
  const destinations = [
    { id: "", pathIds: [] },
    { id: "1", pathIds: [ "1" ] },
    { id: "2", pathIds: [ "1", "2" ] },
    { id: "3", pathIds: [ "1", "2", "3" ] },
    { id: "4", pathIds: [ "4" ] }
  ]

  it("disables the current folder for files", () => {
    const disabled = disabledFolderIds({ movingFolderIds: [], currentFolderId: "1", destinations })
    assert.deepEqual([ ...disabled ].sort(), [ "1" ])
  })

  it("disables moving folders and all of their descendants", () => {
    const disabled = disabledFolderIds({ movingFolderIds: [ "1" ], currentFolderId: "", destinations })
    assert.deepEqual([ ...disabled ].sort(), [ "", "1", "2", "3" ])
    assert.equal(disabled.has("4"), false)
  })

  it("allows moving a nested item to root", () => {
    const disabled = disabledFolderIds({ movingFolderIds: [ "2" ], currentFolderId: "1", destinations })
    assert.equal(disabled.has(""), false)
    assert.equal(disabled.has("1"), true)
    assert.equal(disabled.has("2"), true)
    assert.equal(disabled.has("3"), true)
    assert.equal(disabled.has("4"), false)
  })
})

describe("moveItems", () => {
  it("patches files and folders to the target folder or null for root", async () => {
    /** @type {any[]} */
    const calls = []
    /** @type {(url: string, options: RequestInit) => Promise<Response>} */
    const fetchFn = async (url, options) => {
      calls.push({ url, method: options.method, body: JSON.parse(String(options.body)) })
      return /** @type {Response} */ (/** @type {unknown} */ ({ ok: true, json: async () => ({}) }))
    }

    const result = await moveItems({
      toolId: "5",
      files: [ "10" ],
      folders: [ "2", "3" ],
      targetFolderId: "2",
      csrfToken: "tok",
      fetchFn
    })

    assert.equal(result.ok, true)
    assert.equal(result.refusal, null)
    assert.deepEqual(calls, [
      { url: "/tools/5/files/items/10", method: "PATCH", body: { file: { folder_id: "2" } } },
      { url: "/tools/5/files/folders/3", method: "PATCH", body: { folder: { parent_id: "2" } } }
    ])
  })

  it("converts empty targetFolderId to null and surfaces server errors", async () => {
    /** @type {any[]} */
    const calls = []
    /** @type {(url: string, options: RequestInit) => Promise<Response>} */
    const fetchFn = async (url, options) => {
      calls.push({ url, body: JSON.parse(String(options.body)) })
      return /** @type {Response} */ (/** @type {unknown} */ ({ ok: false, json: async () => ({ errors: [ "Maximum folder depth reached" ] }) }))
    }

    const result = await moveItems({
      toolId: "5",
      files: [ "10" ],
      folders: [],
      targetFolderId: "",
      csrfToken: "tok",
      fetchFn
    })

    assert.equal(result.ok, false)
    assert.equal(result.refusal, "Maximum folder depth reached")
    assert.deepEqual(calls, [
      { url: "/tools/5/files/items/10", body: { file: { folder_id: null } } }
    ])
  })
})
