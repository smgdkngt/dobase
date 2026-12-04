import { _ } from "services/i18n"

/**
 * @typedef {{ id: string | number, pathIds?: Array<string | number> }} Destination
 */

/**
 * The folders a selection can't be moved into: where it is now, and inside a folder that moves.
 * @param {{ movingFolderIds?: Array<string | number>, currentFolderId?: string | number | null, destinations?: Destination[] }} options
 * @returns {Set<string>}
 */
export function disabledFolderIds({ movingFolderIds = [], currentFolderId = "", destinations = [] }) {
  const moving = new Set(movingFolderIds.map(String))
  const disabled = new Set([ String(currentFolderId ?? "") ])

  for (const destination of destinations) {
    const path = (destination.pathIds || []).map(String)
    if (path.some((/** @type {string} */ id) => moving.has(id))) {
      disabled.add(String(destination.id))
    }
  }

  return disabled
}

/**
 * @param {Response[]} responses
 * @returns {Promise<string | null>}
 */
export async function refusalReason(responses) {
  const refused = responses.find((response) => !response.ok)
  if (!refused) return null

  const body = await refused.json().catch(() => null)
  return body?.errors?.join(" ") || body?.error || _("Those items couldn't be moved.")
}

/**
 * @param {{ toolId: string | number, files?: Array<string | number>, folders?: Array<string | number>, targetFolderId?: string | number | null, csrfToken: string, fetchFn?: (url: string, options: RequestInit) => Promise<Response> }} options
 * @returns {Promise<{ ok: boolean, refusal: string | null }>}
 */
export async function moveItems({ toolId, files = [], folders = [], targetFolderId = "", csrfToken, fetchFn = Turbo.fetch }) {
  const folderId = targetFolderId === "" || targetFolderId === null ? null : targetFolderId
  const headers = {
    "Content-Type": "application/json",
    "X-CSRF-Token": csrfToken,
    "Accept": "application/json"
  }
  /** @type {Promise<Response>[]} */
  const promises = []

  files.forEach((id) => {
    promises.push(fetchFn(`/tools/${toolId}/files/items/${id}`, {
      method: "PATCH",
      headers,
      body: JSON.stringify({ file: { folder_id: folderId } })
    }))
  })

  folders.forEach((id) => {
    if (String(id) === String(targetFolderId)) return
    promises.push(fetchFn(`/tools/${toolId}/files/folders/${id}`, {
      method: "PATCH",
      headers,
      body: JSON.stringify({ folder: { parent_id: folderId } })
    }))
  })

  const responses = await Promise.all(promises)
  const refusal = await refusalReason(responses)
  return { ok: !refusal, refusal }
}
