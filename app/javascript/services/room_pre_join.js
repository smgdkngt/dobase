import { _, intlLocale } from "services/i18n"

export const MEDIA_PREFS_KEY = "dobase:room:media"
// Server expires a participant after 120 s without a heartbeat; clients give a
// 5 s margin before dropping the sidebar mark or pre-join roster on their own.
export const ROOM_STALE_MS = 125000

/**
 * @typedef {{ mic: boolean, camera: boolean }} MediaPreferences
 * @typedef {{ name?: string }} MediaErrorLike
 * @typedef {{ id?: number, name?: string, first_name?: string, initials?: string, avatar_url?: string | null, avatar_look?: { hue: string, second: string, pattern: number } | null }} RoomParticipant
 */

/**
 * @param {Pick<Storage, "getItem"> | null | undefined} [storage]
 * @returns {MediaPreferences}
 */
export function readMediaPreferences(storage = defaultStorage()) {
  try {
    const raw = storage?.getItem(MEDIA_PREFS_KEY)
    if (!raw) return { mic: true, camera: true }
    const parsed = JSON.parse(raw)
    if (!parsed || typeof parsed !== "object") return { mic: true, camera: true }
    return {
      mic: parsed.mic !== false,
      camera: parsed.camera !== false
    }
  } catch {
    return { mic: true, camera: true }
  }
}

/**
 * @param {MediaPreferences} prefs
 * @param {Pick<Storage, "setItem"> | null | undefined} [storage]
 */
export function saveMediaPreferences(prefs, storage = defaultStorage()) {
  try {
    storage?.setItem(MEDIA_PREFS_KEY, JSON.stringify({
      mic: Boolean(prefs.mic),
      camera: Boolean(prefs.camera)
    }))
  } catch {
  }
}

/**
 * @param {MediaErrorLike | null | undefined} audioError
 * @param {MediaErrorLike | null | undefined} videoError
 * @returns {string | null}
 */
export function mediaErrorMessage(audioError, videoError) {
  if (!audioError && !videoError) return null

  if (audioError && videoError) {
    const name = pickErrorName(audioError.name, videoError.name)
    switch (name) {
      case "NotAllowedError":
        return _("Camera and microphone access is blocked. Allow access in your browser's settings, then try again.")
      case "NotFoundError":
        return _("No camera or microphone was found. Connect a device and try again.")
      case "NotReadableError":
        return _("Your camera or microphone is already in use by another application.")
      default:
        return _("Couldn't access your camera or microphone. Try again.")
    }
  }

  if (videoError) {
    switch (videoError.name) {
      case "NotAllowedError":
        return _("Camera access is blocked. Allow access in your browser's settings, or join without video.")
      case "NotFoundError":
        return _("No camera was found. You can still join without video.")
      case "NotReadableError":
        return _("Your camera is already in use by another application. You can still join without video.")
      default:
        return _("Couldn't access your camera. You can still join without video.")
    }
  }

  switch (audioError?.name) {
    case "NotAllowedError":
      return _("Microphone access is blocked. Allow access in your browser's settings, or join without audio.")
    case "NotFoundError":
      return _("No microphone was found. You can still join without audio.")
    case "NotReadableError":
      return _("Your microphone is already in use by another application. You can still join without audio.")
    default:
      return _("Couldn't access your microphone. You can still join without audio.")
  }
}

/**
 * @returns {string}
 */
export function createCallNonce() {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID()
  }
  return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`
}

/**
 * @param {RoomParticipant[]} participants
 * @param {number | null | undefined} currentUserId
 * @returns {RoomParticipant[]}
 */
export function otherParticipants(participants, currentUserId) {
  if (!currentUserId) return participants
  return participants.filter((participant) => participant.id !== currentUserId)
}

/**
 * @param {RoomParticipant[]} participants
 * @returns {string[]}
 */
export function participantDisplayNames(participants) {
  /** @type {Map<string, number>} */
  const counts = new Map()
  for (const participant of participants) {
    const first = (participant.first_name || "").trim().toLowerCase()
    if (first) counts.set(first, (counts.get(first) || 0) + 1)
  }

  return participants.map((participant) => {
    const first = (participant.first_name || "").trim()
    const full = (participant.name || "").trim()
    if (first && (counts.get(first.toLowerCase()) || 0) <= 1) return first
    return full || first
  }).filter(Boolean)
}

/**
 * @param {RoomParticipant[]} participants
 * @returns {string}
 */
export function formatParticipantsSummary(participants) {
  const names = participantDisplayNames(participants)
  if (names.length === 0) return ""
  if (names.length === 1) return _("%{name} is in the call", { name: names[0] })

  if (names.length <= 3) {
    const list = new Intl.ListFormat(intlLocale(), { type: "conjunction" }).format(names)
    return _("%{names} are in the call", { names: list })
  }

  const who = _("%{names} and %{count} more", {
    names: names.slice(0, 2).join(_(", ")),
    count: names.length - 2
  })
  return _("%{names} are in the call", { names: who })
}

/**
 * @param {string | undefined} first
 * @param {string | undefined} second
 * @returns {string | undefined}
 */
function pickErrorName(first, second) {
  const priority = [ "NotAllowedError", "NotFoundError", "NotReadableError" ]
  for (const name of priority) {
    if (first === name || second === name) return name
  }
  return first || second
}

/** @returns {Storage | null} */
function defaultStorage() {
  try {
    return typeof window !== "undefined" ? window.localStorage : null
  } catch {
    return null
  }
}
