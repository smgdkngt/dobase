import { _ } from "services/i18n"

export function disabledFolderIds({ movingFolderIds = [], currentFolderId = "", destinations = [] }) {
  const moving = new Set(movingFolderIds.map(String))
  const disabled = new Set([ String(currentFolderId ?? "") ])

  for (const destination of destinations) {
    const path = (destination.pathIds || []).map(String)
    if (path.some((id) => moving.has(id))) {
      disabled.add(String(destination.id))
    }
  }

  return disabled
}

export async function refusalReason(responses) {
  const refused = responses.find((response) => !response.ok)
  if (!refused) return null

  const body = await refused.json().catch(() => null)
  return body?.errors?.join(" ") || body?.error || _("Those items couldn't be moved.")
}

export async function moveItems({ toolId, files = [], folders = [], targetFolderId = "", csrfToken, fetchFn = Turbo.fetch }) {
  const folderId = targetFolderId === "" || targetFolderId === null ? null : targetFolderId
  const headers = {
    "Content-Type": "application/json",
    "X-CSRF-Token": csrfToken,
    "Accept": "application/json"
  }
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
