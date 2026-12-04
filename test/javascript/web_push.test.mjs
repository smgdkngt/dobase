import { test } from "node:test"
import assert from "node:assert/strict"
import {
  urlBase64ToUint8Array,
  serializeSubscription,
  isIosDevice,
  isStandaloneDisplay,
  pushCapability,
  isSignOutRequest,
  unsubscribeBrowserPush
} from "services/web_push"

test("urlBase64ToUint8Array decodes URL-safe base64 without padding", () => {
  const bytes = urlBase64ToUint8Array("-__-AQ")
  assert.deepEqual(Array.from(bytes), [0xfb, 0xff, 0xfe, 0x01])
})

test("serializeSubscription extracts endpoint and encryption keys", () => {
  const sub = {
    endpoint: "https://push.example.net/1",
    toJSON: () => ({
      endpoint: "https://push.example.net/1",
      keys: { p256dh: "pub-key", auth: "auth-key" }
    })
  }
  assert.deepEqual(serializeSubscription(sub), {
    endpoint: "https://push.example.net/1",
    p256dh: "pub-key",
    auth: "auth-key"
  })
  assert.equal(serializeSubscription({ endpoint: "https://push.example.net/1", toJSON: () => ({}) }), null)
  assert.equal(serializeSubscription(null), null)
})

test("isIosDevice detects iPhone, iPad, and iPadOS Safari", () => {
  assert.ok(isIosDevice("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)"))
  assert.ok(isIosDevice("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X)"))
  assert.ok(isIosDevice("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", 5))
  assert.ok(!isIosDevice("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", 0))
  assert.ok(!isIosDevice("Mozilla/5.0 (Linux; Android 15; Pixel 9)", 5))
})

test("pushCapability distinguishes disabled, iOS home screen, unsupported, denied, and ready", () => {
  const base = {
    hasServiceWorker: true,
    hasPushManager: true,
    hasNotification: true,
    permission: "default",
    vapidKey: "BKey",
    userAgent: "Mozilla/5.0 (X11; Linux x86_64) Chrome/135.0",
    maxTouchPoints: 0,
    standalone: false
  }

  assert.equal(pushCapability({ ...base, vapidKey: "" }), "disabled")
  assert.equal(pushCapability(base), "ready")
  assert.equal(pushCapability({ ...base, permission: "denied" }), "denied")
  assert.equal(pushCapability({ ...base, hasPushManager: false }), "unsupported")
  assert.equal(
    pushCapability({
      ...base,
      hasPushManager: false,
      userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
      standalone: false
    }),
    "ios_needs_home_screen"
  )
  assert.equal(
    pushCapability({
      ...base,
      hasPushManager: true,
      userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
      standalone: true
    }),
    "ready"
  )
})

test("isStandaloneDisplay checks navigator.standalone and matchMedia", () => {
  assert.equal(isStandaloneDisplay(undefined), false)
  assert.equal(isStandaloneDisplay({ navigator: { standalone: true } }), true)
  assert.equal(isStandaloneDisplay({ matchMedia: () => ({ matches: true }) }), true)
  assert.equal(isStandaloneDisplay({ navigator: { standalone: false }, matchMedia: () => ({ matches: false }) }), false)
})

test("isSignOutRequest matches logout and DELETE /session only", () => {
  assert.equal(isSignOutRequest(new URL("https://app.example/logout"), "DELETE"), true)
  assert.equal(isSignOutRequest(new URL("https://app.example/logout"), "POST"), true)
  assert.equal(isSignOutRequest(new URL("https://app.example/session"), "DELETE"), true)
  assert.equal(isSignOutRequest(new URL("https://app.example/session"), "POST"), false)
  assert.equal(isSignOutRequest(new URL("https://app.example/sessions/1"), "DELETE"), false)
  assert.equal(isSignOutRequest(new URL("https://app.example/logout"), "GET"), false)
})

test("unsubscribeBrowserPush unsubscribes an active service worker push subscription", async () => {
  let unsubscribed = false
  const nav = {
    serviceWorker: {
      getRegistration: async () => ({
        pushManager: {
          getSubscription: async () => ({
            unsubscribe: async () => {
              unsubscribed = true
              return true
            }
          })
        }
      })
    }
  }

  assert.equal(await unsubscribeBrowserPush(nav), true)
  assert.equal(unsubscribed, true)
  assert.equal(await unsubscribeBrowserPush({}), false)
})
