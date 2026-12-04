/**
 * @typedef {"disabled" | "ios_needs_home_screen" | "unsupported" | "denied" | "ready"} PushCapability
 */

/**
 * @typedef {{
 *   endpoint: string,
 *   p256dh: string,
 *   auth: string
 * }} SerializedPushSubscription
 */

/**
 * @param {string} base64String
 * @returns {Uint8Array<ArrayBuffer>}
 */
export function urlBase64ToUint8Array(base64String) {
  const normalized = String(base64String || "").replace(/-/g, "+").replace(/_/g, "/")
  const padding = "=".repeat((4 - (normalized.length % 4)) % 4)
  const raw = atob(normalized + padding)
  const output = new Uint8Array(new ArrayBuffer(raw.length))
  for (let i = 0; i < raw.length; i++) {
    output[i] = raw.charCodeAt(i)
  }
  return output
}

/**
 * @param {{ endpoint?: string, toJSON?: () => { endpoint?: string, keys?: { p256dh?: string, auth?: string } } } | null | undefined} subscription
 * @returns {SerializedPushSubscription | null}
 */
export function serializeSubscription(subscription) {
  if (!subscription || typeof subscription.toJSON !== "function") return null
  const json = subscription.toJSON()
  const endpoint = json?.endpoint || subscription.endpoint || ""
  const p256dh = json?.keys?.p256dh || ""
  const auth = json?.keys?.auth || ""
  if (!endpoint || !p256dh || !auth) return null
  return { endpoint, p256dh, auth }
}

/**
 * @param {string} userAgent
 * @param {number} [maxTouchPoints]
 * @returns {boolean}
 */
export function isIosDevice(userAgent, maxTouchPoints = 0) {
  const ua = String(userAgent || "")
  if (/iPhone|iPad|iPod/i.test(ua)) return true
  return /Macintosh/i.test(ua) && maxTouchPoints > 1
}

/**
 * @typedef {{ navigator?: { standalone?: boolean }, matchMedia?: (q: string) => { matches: boolean } }} StandaloneWindow
 */

/**
 * @param {Window | StandaloneWindow} [win]
 * @returns {boolean}
 */
export function isStandaloneDisplay(win = typeof window === "undefined" ? undefined : window) {
  if (!win) return false
  if (win.navigator && "standalone" in win.navigator && win.navigator.standalone === true) return true
  try {
    return Boolean(win.matchMedia?.("(display-mode: standalone)").matches)
  } catch {
    return false
  }
}

/**
 * @param {{
 *   hasServiceWorker: boolean,
 *   hasPushManager: boolean,
 *   hasNotification: boolean,
 *   permission: string,
 *   vapidKey: string,
 *   userAgent: string,
 *   maxTouchPoints?: number,
 *   standalone: boolean
 * }} env
 * @returns {PushCapability}
 */
export function pushCapability(env) {
  if (!env.vapidKey) return "disabled"
  if (isIosDevice(env.userAgent, env.maxTouchPoints ?? 0) && !env.standalone && !env.hasPushManager) {
    return "ios_needs_home_screen"
  }
  if (!env.hasServiceWorker || !env.hasPushManager || !env.hasNotification) return "unsupported"
  if (env.permission === "denied") return "denied"
  return "ready"
}

/**
 * @returns {string}
 */
export function vapidPublicKey() {
  if (typeof document === "undefined") return ""
  return document.querySelector('meta[name="vapid-public-key"]')?.getAttribute("content") || ""
}

/**
 * @returns {PushCapability}
 */
export function browserPushCapability() {
  const hasWindow = typeof window !== "undefined"
  const hasNavigator = typeof navigator !== "undefined"
  return pushCapability({
    hasServiceWorker: hasNavigator && "serviceWorker" in navigator,
    hasPushManager: hasWindow && "PushManager" in window,
    hasNotification: hasWindow && "Notification" in window,
    permission: hasWindow && "Notification" in window ? Notification.permission : "default",
    vapidKey: vapidPublicKey(),
    userAgent: hasNavigator ? navigator.userAgent : "",
    maxTouchPoints: hasNavigator ? navigator.maxTouchPoints : 0,
    standalone: isStandaloneDisplay()
  })
}

/**
 * @returns {Promise<PushSubscription | null>}
 */
export async function currentSubscription() {
  if (browserPushCapability() !== "ready") return null
  try {
    const registration = await navigator.serviceWorker.ready
    return await registration.pushManager.getSubscription()
  } catch {
    return null
  }
}

/**
 * @param {string} path
 * @param {string} method
 * @param {Record<string, string>} body
 * @returns {Promise<boolean>}
 */
async function sendSubscriptionRequest(path, method, body) {
  const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || ""
  const response = await fetch(path, {
    method,
    headers: {
      "Accept": "application/json",
      "Content-Type": "application/json",
      "X-CSRF-Token": csrf
    },
    body: JSON.stringify(body)
  })
  return response.ok
}

/**
 * @returns {Promise<{ ok: boolean, status: "subscribed" | "denied" | "unsupported" | "error" }>}
 */
export async function subscribeToPush() {
  const key = vapidPublicKey()
  if (!key || browserPushCapability() !== "ready") return { ok: false, status: "unsupported" }

  try {
    const permission = Notification.permission === "granted"
      ? "granted"
      : await Notification.requestPermission()
    if (permission !== "granted") return { ok: false, status: "denied" }

    const registration = await navigator.serviceWorker.ready
    let subscription = await registration.pushManager.getSubscription()
    if (!subscription) {
      subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(key)
      })
    }

    const payload = serializeSubscription(subscription)
    if (!payload) return { ok: false, status: "error" }

    const saved = await sendSubscriptionRequest("/push_subscription", "POST", payload)
    return saved ? { ok: true, status: "subscribed" } : { ok: false, status: "error" }
  } catch {
    return { ok: false, status: "error" }
  }
}

/**
 * @returns {Promise<{ ok: boolean }>}
 */
export async function unsubscribeFromPush() {
  try {
    const subscription = await currentSubscription()
    if (!subscription) return { ok: true }

    const endpoint = subscription.endpoint
    await subscription.unsubscribe()
    await sendSubscriptionRequest("/push_subscription", "DELETE", { endpoint })
    return { ok: true }
  } catch {
    return { ok: false }
  }
}

/**
 * @param {URL | string | null | undefined} url
 * @param {string | undefined} [method]
 * @returns {boolean}
 */
export function isSignOutRequest(url, method = "") {
  if (!url) return false
  try {
    const parsed = url instanceof URL ? url : new URL(String(url), "http://localhost")
    const verb = String(method || "").toUpperCase()
    if (parsed.pathname === "/logout") return verb === "POST" || verb === "DELETE"
    if (parsed.pathname === "/session") return verb === "DELETE"
    return false
  } catch {
    return false
  }
}

/**
 * @typedef {{
 *   serviceWorker?: {
 *     getRegistration?: () => Promise<{
 *       pushManager?: {
 *         getSubscription: () => Promise<{ unsubscribe: () => Promise<boolean> } | null>
 *       }
 *     } | undefined>
 *   }
 * }} PushNavigator
 */

/**
 * Unsubscribes the browser's push subscription without calling the server
 * (used on sign-out, where the server removes subscriptions for that session).
 *
 * @param {Navigator | PushNavigator} [nav]
 * @returns {Promise<boolean>}
 */
export async function unsubscribeBrowserPush(nav = typeof navigator === "undefined" ? undefined : navigator) {
  if (!nav?.serviceWorker?.getRegistration) return false
  try {
    const registration = await nav.serviceWorker.getRegistration()
    const subscription = await registration?.pushManager?.getSubscription()
    if (!subscription) return false
    return await subscription.unsubscribe()
  } catch {
    return false
  }
}

/**
 * @param {{ method?: string, body?: unknown } | undefined} fetchOptions
 * @returns {string}
 */
function effectiveMethod(fetchOptions) {
  const body = fetchOptions?.body
  if (body instanceof FormData || body instanceof URLSearchParams) {
    const override = body.get("_method")
    if (typeof override === "string" && override) return override
  }
  return fetchOptions?.method || ""
}

const SIGN_OUT_UNSUBSCRIBE_TIMEOUT_MS = 300

/**
 * @param {Document} [doc]
 */
export function listenForSignOut(doc = document) {
  doc.addEventListener("turbo:before-fetch-request", (event) => {
    const detail = /** @type {CustomEvent<{ url?: URL | string, fetchOptions?: { method?: string, body?: unknown }, resume?: () => void }>} */ (event).detail
    if (!detail) return
    if (!isSignOutRequest(detail.url, effectiveMethod(detail.fetchOptions))) return

    if (typeof detail.resume === "function") {
      event.preventDefault()
      Promise.race([
        unsubscribeBrowserPush(),
        new Promise((resolve) => setTimeout(resolve, SIGN_OUT_UNSUBSCRIBE_TIMEOUT_MS))
      ]).finally(() => detail.resume?.())
    } else {
      unsubscribeBrowserPush()
    }
  })
}
