/**
 * @param {{ toolId?: string | number | null, tab?: string | null, shareGroupId?: string | number | null }} options
 * @returns {string | null}
 */
export function toolSettingsUrl({ toolId, tab, shareGroupId } = {}) {
  if (!toolId) return null

  const params = new URLSearchParams()
  if (tab) params.set("tab", String(tab))
  if (shareGroupId) params.set("share_group_id", String(shareGroupId))
  const query = params.toString()
  return `/tools/${toolId}/edit${query ? `?${query}` : ""}`
}

/**
 * @param {{ toolId?: string | number | null, toolName?: string | null, tab?: string | null, shareGroupId?: string | number | null }} options
 * @returns {boolean}
 */
export function openToolSettings({ toolId, toolName, tab, shareGroupId } = {}) {
  const url = toolSettingsUrl({ toolId, tab, shareGroupId })
  if (!url) return false

  const dialog = document.getElementById("edit-tool-modal")
  const frame = document.getElementById("edit-tool-form")
  if (!(dialog instanceof HTMLDialogElement) || !frame) {
    if (window.parent !== window) {
      window.parent.postMessage({ tile: "editTool", toolId, toolName, tab, shareGroupId }, location.origin)
      return true
    }
    return false
  }

  const title = document.getElementById("edit-tool-modal-title")
  if (title) {
    title.textContent = toolName || title.dataset.defaultTitle || title.textContent
  }

  if (frame.getAttribute("src") === url) {
    /** @type {any} */ (frame).reload?.()
  } else {
    frame.replaceChildren()
    frame.setAttribute("src", url)
  }

  if (!dialog.open) dialog.showModal()
  return true
}
