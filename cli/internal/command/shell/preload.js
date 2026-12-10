// Runs in each page before its own scripts. A browser tells a page it is an
// installed app through display-mode; here nothing does, so the page is told
// the way app_window.css reads it: html[data-app-window].
const { contextBridge, ipcRenderer } = require("electron")

function mark() {
  if (!document.documentElement) return false
  document.documentElement.dataset.appWindow = ""
  return true
}

if (!mark()) {
  new MutationObserver((changes, observer) => {
    if (mark()) observer.disconnect()
  }).observe(document, { childList: true })
}

// Bridge for the page to update the native Dock / launcher badge count.
contextBridge.exposeInMainWorld("dobaseApp", {
  setBadge(count) {
    ipcRenderer.send("dobase:badge", count)
  },
})

// Simple find-in-page bar kept entirely in the shell (closed shadow DOM so the
// page's styles, Turbo morphs and keyboard shortcuts never interfere with it).
let findBar = null

function ensureFindBar() {
  if (findBar) return findBar
  const host = document.createElement("div")
  host.dataset.arrowKeysSkip = ""
  host.style.cssText = "position:fixed;top:44px;right:16px;z-index:2147483647;display:none;"
  for (const eventName of ["keydown", "keyup", "keypress"]) {
    host.addEventListener(eventName, (event) => event.stopPropagation())
  }

  const shadow = host.attachShadow({ mode: "closed" })
  const style = document.createElement("style")
  style.textContent = `
    .bar {
      display: flex; align-items: center; gap: 4px;
      padding: 6px 8px; border-radius: 8px;
      background: #ffffff; color: #1d1d1f;
      border: 1px solid rgba(0, 0, 0, 0.14);
      box-shadow: 0 8px 24px rgba(0, 0, 0, 0.16);
      font: 13px/1.2 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
    }
    input {
      width: 200px; padding: 4px 6px; border: 1px solid rgba(0, 0, 0, 0.15);
      border-radius: 5px; background: transparent; color: inherit; font: inherit;
      outline: none;
    }
    input:focus { border-color: #0071e3; }
    .count { min-width: 44px; text-align: center; font-size: 12px; opacity: 0.7; }
    button {
      border: none; background: transparent; color: inherit; cursor: pointer;
      width: 24px; height: 24px; border-radius: 4px; font: inherit;
      display: inline-flex; align-items: center; justify-content: center;
    }
    button:hover { background: rgba(0, 0, 0, 0.08); }
    @media (prefers-color-scheme: dark) {
      .bar { background: #2c2c2e; color: #f5f5f7; border-color: rgba(255, 255, 255, 0.16); }
      input { border-color: rgba(255, 255, 255, 0.2); }
      button:hover { background: rgba(255, 255, 255, 0.12); }
    }
  `

  const bar = document.createElement("div")
  bar.className = "bar"

  const input = document.createElement("input")
  input.type = "search"
  input.placeholder = "Find in page"
  input.setAttribute("aria-label", "Find in page")

  const count = document.createElement("span")
  count.className = "count"

  const prev = document.createElement("button")
  prev.type = "button"
  prev.textContent = "▲"
  prev.title = "Previous match"

  const next = document.createElement("button")
  next.type = "button"
  next.textContent = "▼"
  next.title = "Next match"

  const close = document.createElement("button")
  close.type = "button"
  close.textContent = "×"
  close.title = "Close"

  const search = (forward, findNext) => {
    const text = input.value
    if (!text) {
      count.textContent = ""
      ipcRenderer.send("dobase:find-stop")
      return
    }
    ipcRenderer.send("dobase:find", { text, forward, findNext })
  }

  const hide = () => {
    host.style.display = "none"
    count.textContent = ""
    ipcRenderer.send("dobase:find-stop")
  }

  input.addEventListener("input", () => search(true, false))
  input.addEventListener("keydown", (event) => {
    if (event.key === "Enter") {
      event.preventDefault()
      search(!event.shiftKey, true)
    } else if (event.key === "Escape") {
      event.preventDefault()
      hide()
    }
  })
  prev.addEventListener("click", () => search(false, true))
  next.addEventListener("click", () => search(true, true))
  close.addEventListener("click", hide)

  bar.append(input, count, prev, next, close)
  shadow.append(style, bar)
  document.documentElement.append(host)

  findBar = { host, input, count, search, hide }
  return findBar
}

ipcRenderer.on("dobase:find-open", () => {
  if (!document.documentElement) return
  const bar = ensureFindBar()
  bar.host.style.display = "block"
  bar.input.focus()
  bar.input.select()
  if (bar.input.value) bar.search(true, false)
})

ipcRenderer.on("dobase:find-result", (event, result) => {
  if (!findBar || findBar.host.style.display === "none") return
  if (!findBar.input.value) {
    findBar.count.textContent = ""
    return
  }
  const active = Number(result?.active) || 0
  const matches = Number(result?.matches) || 0
  findBar.count.textContent = `${active} / ${matches}`
})
