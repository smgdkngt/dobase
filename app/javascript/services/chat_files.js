const EXTENSION_FOR_TYPE = {
  "image/png": "png",
  "image/jpeg": "jpg",
  "image/gif": "gif",
  "image/webp": "webp"
}

/**
 * @param {DataTransfer | null | undefined} clipboardData
 * @returns {File[]}
 */
export function clipboardFiles(clipboardData) {
  if (!clipboardData) return []
  if (clipboardData.getData?.("text/plain")?.trim()) return []
  if (clipboardData.files && clipboardData.files.length > 0) {
    return Array.from(clipboardData.files)
  }

  const files = []
  for (const item of Array.from(clipboardData.items || [])) {
    if (item.kind === "file") {
      const file = item.getAsFile()
      if (file) files.push(file)
    }
  }
  return files
}

/**
 * @param {File} file
 * @returns {boolean}
 */
function isEmptyUntyped(file) {
  return file.size === 0 && !file.type
}

/**
 * @param {DataTransfer | null | undefined} dataTransfer
 * @returns {File[]}
 */
export function droppedFiles(dataTransfer) {
  if (!dataTransfer) return []

  const fileItems = Array.from(dataTransfer.items || []).filter((item) => item.kind === "file")
  if (fileItems.length > 0) {
    const files = []
    for (const item of fileItems) {
      const entry = typeof item.webkitGetAsEntry === "function" ? item.webkitGetAsEntry() : null
      if (entry?.isDirectory) continue
      const file = item.getAsFile()
      if (file && !isEmptyUntyped(file)) files.push(file)
    }
    return files
  }

  return Array.from(dataTransfer.files || []).filter((file) => !isEmptyUntyped(file))
}

/**
 * @param {File} file
 * @returns {File}
 */
export function normalizeFile(file) {
  if (file.name) return file
  const extension = EXTENSION_FOR_TYPE[/** @type {keyof typeof EXTENSION_FOR_TYPE} */ (file.type)]
  const name = extension ? `pasted-image.${extension}` : "pasted-file"
  return new File([ file ], name, { type: file.type, lastModified: file.lastModified })
}

/**
 * @param {File[]} existing
 * @param {Iterable<File>} incoming
 * @returns {File[]}
 */
export function mergeFiles(existing, incoming) {
  const merged = [ ...existing ]
  for (const raw of incoming) {
    const file = normalizeFile(raw)
    const duplicate = merged.some(
      (kept) => kept.name === file.name && kept.size === file.size && kept.lastModified === file.lastModified
    )
    if (!duplicate) merged.push(file)
  }
  return merged
}

/**
 * @param {DataTransfer | null | undefined} dataTransfer
 * @param {{ internal?: boolean }} [options]
 * @returns {boolean}
 */
export function isExternalFileDrag(dataTransfer, { internal = false } = {}) {
  if (internal) return false
  const types = Array.from(dataTransfer?.types || [])
  return types.includes("Files") && !types.includes("application/x-dobase")
}
