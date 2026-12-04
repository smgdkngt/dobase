import { test, beforeEach } from "node:test"
import assert from "node:assert/strict"
import {
  MEDIA_PREFS_KEY,
  ROOM_STALE_MS,
  createCallNonce,
  otherParticipants,
  readMediaPreferences,
  saveMediaPreferences,
  mediaErrorMessage,
  participantDisplayNames,
  formatParticipantsSummary
} from "services/room_pre_join"

/** @type {Map<string, string>} */
let stored

/**
 * @param {{ refusing?: boolean }} [options]
 * @returns {Pick<Storage, "getItem" | "setItem">}
 */
function makeStorage({ refusing = false } = {}) {
  const refuse = () => { throw new Error("refused") }
  return {
    getItem: refusing ? refuse : (key) => stored.get(key) ?? null,
    setItem: refusing ? refuse : (key, value) => { stored.set(key, value) }
  }
}

beforeEach(() => {
  stored = new Map()
  Object.assign(globalThis, { window: { localStorage: makeStorage() } })
})

test("readMediaPreferences defaults to mic and camera on", () => {
  assert.deepEqual(readMediaPreferences(), { mic: true, camera: true })
})

test("saveMediaPreferences persists choices and reads them back", () => {
  saveMediaPreferences({ mic: true, camera: false })
  assert.deepEqual(readMediaPreferences(), { mic: true, camera: false })

  saveMediaPreferences({ mic: false, camera: false })
  assert.deepEqual(readMediaPreferences(), { mic: false, camera: false })
})

test("readMediaPreferences handles corrupt or refusing storage", () => {
  stored.set(MEDIA_PREFS_KEY, "not json")
  assert.deepEqual(readMediaPreferences(), { mic: true, camera: true })

  const refusing = makeStorage({ refusing: true })
  saveMediaPreferences({ mic: false, camera: false }, refusing)
  assert.deepEqual(readMediaPreferences(refusing), { mic: true, camera: true })
})

test("mediaErrorMessage returns null when neither device errored", () => {
  assert.equal(mediaErrorMessage(null, null), null)
})

test("mediaErrorMessage reports camera-only errors when mic succeeded", () => {
  assert.match(mediaErrorMessage(null, { name: "NotFoundError" }) || "", /No camera was found/i)
  assert.match(mediaErrorMessage(null, { name: "NotAllowedError" }) || "", /Camera access is blocked/i)
  assert.match(mediaErrorMessage(null, { name: "NotReadableError" }) || "", /Your camera is already in use/i)
  assert.match(mediaErrorMessage(null, { name: "OtherError" }) || "", /Couldn't access your camera/i)
})

test("mediaErrorMessage reports microphone-only errors when camera succeeded", () => {
  assert.match(mediaErrorMessage({ name: "NotFoundError" }, null) || "", /No microphone was found/i)
  assert.match(mediaErrorMessage({ name: "NotAllowedError" }, null) || "", /Microphone access is blocked/i)
  assert.match(mediaErrorMessage({ name: "NotReadableError" }, null) || "", /Your microphone is already in use/i)
  assert.match(mediaErrorMessage({ name: "OtherError" }, null) || "", /Couldn't access your microphone/i)
})

test("mediaErrorMessage combines errors when both failed", () => {
  assert.match(mediaErrorMessage({ name: "NotFoundError" }, { name: "NotFoundError" }) || "", /No camera or microphone was found/i)
  assert.match(mediaErrorMessage({ name: "NotFoundError" }, { name: "NotAllowedError" }) || "", /Camera and microphone access is blocked/i)
})

test("participantDisplayNames uses first names and falls back to full names on collision", () => {
  assert.deepEqual(
    participantDisplayNames([
      { first_name: "Marcus", name: "Marcus Bell" },
      { first_name: "Priya", name: "Priya Nair" }
    ]),
    [ "Marcus", "Priya" ]
  )

  assert.deepEqual(
    participantDisplayNames([
      { first_name: "Marcus", name: "Marcus Bell" },
      { first_name: "Marcus", name: "Marcus Chen" }
    ]),
    [ "Marcus Bell", "Marcus Chen" ]
  )
})

test("formatParticipantsSummary formats 0, 1, 2, 3, and 4+ participants", () => {
  const marcus = { first_name: "Marcus", name: "Marcus Bell" }
  const priya = { first_name: "Priya", name: "Priya Nair" }
  const sam = { first_name: "Sam", name: "Sam Lee" }
  const eva = { first_name: "Eva", name: "Eva Park" }

  assert.equal(formatParticipantsSummary([]), "")
  assert.equal(formatParticipantsSummary([ marcus ]), "Marcus is in the call")
  assert.equal(formatParticipantsSummary([ marcus, priya ]), "Marcus and Priya are in the call")
  assert.equal(formatParticipantsSummary([ marcus, priya, sam ]), "Marcus, Priya, and Sam are in the call")
  assert.equal(formatParticipantsSummary([ marcus, priya, sam, eva ]), "Marcus, Priya and 2 more are in the call")
})

test("ROOM_STALE_MS allows 120s server staleness plus a small margin", () => {
  assert.equal(ROOM_STALE_MS, 125000)
})

test("createCallNonce produces distinct non-empty nonces", () => {
  const first = createCallNonce()
  const second = createCallNonce()
  assert.equal(typeof first, "string")
  assert.ok(first.length > 0)
  assert.notEqual(first, second)
})

test("otherParticipants omits the current user from the pre-join roster", () => {
  const list = [
    { id: 1, first_name: "Me", name: "Me Myself" },
    { id: 2, first_name: "Marcus", name: "Marcus Bell" }
  ]

  assert.deepEqual(otherParticipants(list, 1), [ { id: 2, first_name: "Marcus", name: "Marcus Bell" } ])
  assert.deepEqual(otherParticipants(list, null), list)
})
