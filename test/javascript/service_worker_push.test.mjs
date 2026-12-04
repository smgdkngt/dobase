import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { Script } from "node:vm"

const templatePath = new URL("../../app/views/pwa/service-worker.js.erb", import.meta.url)

/**
 * @param {boolean} pushEnabled
 */
function loadWorker(pushEnabled) {
  let source = readFileSync(templatePath, "utf8")
  if (pushEnabled) {
    source = source
      .replace(/<%\s*if PushNotifications\.configured\?\s*%>/, "")
      .replace(/<%\s*end\s*%>/, "")
      .replace(/<%=\s*raw Rails\.application\.config\.x\.app\.name\.to_json\s*%>/, JSON.stringify("Dobase"))
  } else {
    source = source.replace(/<%\s*if PushNotifications\.configured\?\s*%>[\s\S]*?<%\s*end\s*%>/, "")
  }

  /** @type {Record<string, Array<(event: any) => void>>} */
  const listeners = {}
  /** @type {Array<{ title: string, options: Record<string, any> }>} */
  const shown = []
  /** @type {string[]} */
  const opened = []
  /** @type {Array<{ url: string, focused?: boolean, focus: () => Promise<void> }>} */
  let windowClients = []

  const selfMock = {
    location: new URL("https://dobase.test/service-worker.js"),
    addEventListener(/** @type {string} */ type, /** @type {(event: any) => void} */ handler) {
      listeners[type] ||= []
      listeners[type].push(handler)
    },
    skipWaiting() {},
    registration: {
      async showNotification(/** @type {string} */ title, /** @type {Record<string, any>} */ options) {
        shown.push({ title, options })
      }
    },
    clients: {
      claim() {},
      async matchAll() {
        return windowClients
      },
      async openWindow(/** @type {string} */ url) {
        opened.push(url)
      }
    }
  }

  new Script(`(function (self) {\n${source}\n})`, { filename: "service-worker.js" }).runInThisContext()(selfMock)

  return {
    listeners,
    shown,
    opened,
    setClients(/** @type {Array<{ url: string, focused?: boolean, focus: () => Promise<void> }>} */ list) {
      windowClients = list
    },
    async dispatch(/** @type {string} */ type, /** @type {Record<string, any>} */ event) {
      /** @type {Promise<any>[]} */
      const pending = []
      const wrapped = {
        ...event,
        waitUntil(/** @type {Promise<any>} */ promise) {
          pending.push(Promise.resolve(promise))
        }
      }
      for (const handler of listeners[type] || []) {
        handler(wrapped)
      }
      await Promise.all(pending)
    }
  }
}

test("registers no push or notificationclick listeners when WebPush is off", () => {
  const worker = loadWorker(false)
  assert.equal(worker.listeners.push, undefined)
  assert.equal(worker.listeners.notificationclick, undefined)
})

test("push handler shows a notification from JSON payload and handles plain text or empty data", async () => {
  const worker = loadWorker(true)

  await worker.dispatch("push", {
    data: {
      json: async () => ({
        title: "Dobase",
        options: { body: "Alice mentioned you", tag: "notification-7", data: { path: "/tools/5/chat" } }
      })
    }
  })

  assert.deepEqual(worker.shown, [{
    title: "Dobase",
    options: { body: "Alice mentioned you", tag: "notification-7", data: { path: "/tools/5/chat" } }
  }])

  await worker.dispatch("push", {
    data: {
      json: async () => { throw new Error("not json") },
      text: async () => "Plain fallback"
    }
  })

  assert.deepEqual(worker.shown[1], { title: "Dobase", options: { body: "Plain fallback" } })

  await worker.dispatch("push", { data: null })
  assert.equal(worker.shown.length, 2)
})

test("notificationclick opens /app/<path> and focuses an existing matching window", async () => {
  const worker = loadWorker(true)
  let closed = false

  await worker.dispatch("notificationclick", {
    notification: {
      data: { path: "/tools/12/board?card=42" },
      close() { closed = true }
    }
  })

  assert.ok(closed)
  assert.deepEqual(worker.opened, ["/app/tools/12/board?card=42"])

  let focused = false
  worker.setClients([{
    url: "https://dobase.test/tools/12/board?card=42",
    async focus() { focused = true }
  }])

  await worker.dispatch("notificationclick", {
    notification: {
      data: { path: "/tools/12/board?card=42" },
      close() {}
    }
  })

  assert.ok(focused)
  assert.equal(worker.opened.length, 1)
})

test("notificationclick refuses off-origin paths and falls back to /app/", async () => {
  const worker = loadWorker(true)

  for (const badPath of ["https://evil.example/phish", "//evil.example/phish", "javascript:alert(1)", ""]) {
    await worker.dispatch("notificationclick", {
      notification: {
        data: { path: badPath },
        close() {}
      }
    })
  }

  assert.deepEqual(worker.opened, ["/app/", "/app/", "/app/", "/app/"])
})
