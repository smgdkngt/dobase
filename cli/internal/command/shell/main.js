// Dobase as an app of its own: the server's pages in windows of this app, and
// every other address handed to the system. `dobase app install` puts this
// beside an Electron, with a config.json that names the server.
const { app, BrowserWindow, Menu, clipboard, desktopCapturer, dialog, ipcMain, nativeTheme, net, screen, session, shell, systemPreferences } = require("electron")
const { execFile, spawn } = require("node:child_process")
const fs = require("node:fs")
const path = require("node:path")
const { pathToFileURL } = require("node:url")
const { inside, page, outward } = require("./links")
const { buildMenuTemplate } = require("./menu")
const { checkClients, extractCheckFailure, formatUpdateFailure, shouldCheck, shouldNotifyUpdate, updateDialogOptions } = require("./updates")
const { findBarBounds, sameFileURL } = require("./find")

const config = JSON.parse(fs.readFileSync(path.join(__dirname, "config.json"), "utf8"))
const mac = process.platform === "darwin"
const ours = (address) => inside(config.server, address)

app.setName(config.name)
// The sign-in lives where `dobase app remove` finds it
app.setPath("userData", config.data)
if (process.platform === "linux") app.setDesktopName("dobase.desktop")

// What the pages may ask for. The camera and the microphone are for calls.
const allowed = new Set(["notifications", "media", "display-capture", "fullscreen", "clipboard-read", "clipboard-sanitized-write", "speaker-selection"])
const kept = path.join(config.data, "window.json")
const updateStamp = path.join(config.data, "update-check.json")
const updateLog = path.join(config.data, "update.log")
const updateFailureFile = path.join(config.data, "update-failed.json")
const pendingAppUpdateFile = path.join(config.data, "pending-app-update.json")
const findURL = pathToFileURL(path.join(__dirname, "find.html")).href
// A Mac's window gives the page the strip its buttons are in, as high as the
// workspace's bar. Until a page turns out not to keep that strip free.
const stripHeight = 36
let strip = mac
let started = false
let waiting = null // a link that came before the app could show it
let latest = null // the window last worked in
let pendingUpdateEnv = null // set while quitting to hand off to `dobase update`

const findWindows = new Map() // parent BrowserWindow -> child Find BrowserWindow
const findOwners = new Map() // child Find webContents.id -> parent BrowserWindow
const lastFindText = new WeakMap() // parent BrowserWindow -> last query

if (app.requestSingleInstanceLock()) {
  waiting = linkIn(process.argv)
  // A Mac hands a link over as an event, the others start the app once more with it
  app.on("open-url", (event, link) => {
    event.preventDefault()
    show(link)
  })
  app.on("second-instance", (event, argv) => show(linkIn(argv)))
  // On macOS closing the last window leaves the app running for notifications and the Dock
  app.on("window-all-closed", () => {
    if (!mac) app.quit()
  })
  app.on("activate", () => {
    if (started && mainWindows().length === 0) open()
  })
  app.on("will-quit", (event) => {
    if (!pendingUpdateEnv) return
    const extraEnv = pendingUpdateEnv
    pendingUpdateEnv = null
    event.preventDefault()
    spawnDetachedUpdate(
      extraEnv,
      () => {
        app.releaseSingleInstanceLock()
        app.exit(0)
      },
      (err) => {
        writeUpdateFailure(`Could not start \`dobase update\`: ${err && err.message ? err.message : String(err)}`)
        app.releaseSingleInstanceLock()
        app.exit(0)
      },
    )
  })
  app.whenReady().then(start)
} else {
  app.quit()
}

function start() {
  // If `dobase update` updated the CLI in a terminal while the app was open,
  // finish updating the app now before opening any windows.
  if (consumePendingAppUpdate()) {
    spawnDetachedUpdate(
      { DOBASE_APP_ONLY: "1" },
      () => {
        app.releaseSingleInstanceLock()
        app.exit(0)
      },
      () => startApp(),
    )
    return
  }
  startApp()
}

function startApp() {
  started = true
  Menu.setApplicationMenu(Menu.buildFromTemplate(buildMenuTemplate({
    name: config.name,
    mac,
    actions: {
      settings: openSettings,
      checkForUpdates: () => checkForUpdates({ manual: true }),
      newWindow: () => open(),
      print: printActiveWindow,
      find: openFindBar,
      back: () => navigateHistory("back"),
      forward: () => navigateHistory("forward"),
    },
  })))

  // Unread badge from notifications_controller.js via preload.js
  ipcMain.on("dobase:badge", (event, count) => {
    if (!ours(event.senderFrame?.url)) return
    const n = Number.isFinite(Number(count)) ? Math.max(0, Math.floor(Number(count))) : 0
    if (mac && app.dock) app.dock.setBadge(n > 0 ? String(n) : "")
    else app.setBadgeCount(n)
  })

  // Find-in-page controls from the frameless Find child window (find.html)
  const findParentFor = (event) => {
    if (!sameFileURL(event.senderFrame?.url, findURL)) return null
    const parent = findOwners.get(event.sender.id)
    if (!parent || parent.isDestroyed() || !ours(parent.webContents.getURL())) return null
    return parent
  }

  ipcMain.on("dobase:find", (event, options) => {
    const parent = findParentFor(event)
    if (!parent) return
    const text = typeof options?.text === "string" ? options.text : ""
    lastFindText.set(parent, text)
    if (!text) {
      parent.webContents.stopFindInPage("clearSelection")
      return
    }
    parent.webContents.findInPage(text, {
      forward: options.forward !== false,
      findNext: Boolean(options.findNext),
    })
  })
  ipcMain.on("dobase:find-stop", (event) => {
    const parent = findParentFor(event)
    if (!parent) return
    lastFindText.set(parent, "")
    parent.webContents.stopFindInPage("clearSelection")
  })
  ipcMain.on("dobase:find-close", (event) => {
    const parent = findParentFor(event)
    if (!parent) return
    closeFindBar(parent, { refocus: true })
  })

  const pages = session.defaultSession
  pages.setPermissionCheckHandler((contents, permission, origin) => allowed.has(permission) && ours(origin))
  pages.setPermissionRequestHandler(async (contents, permission, answer, details) => {
    if (!allowed.has(permission) || !ours(details.requestingUrl)) return answer(false)
    // macOS asks about the camera and the microphone itself, once
    if (mac && permission === "media") {
      for (const kind of details.mediaTypes || []) await systemPreferences.askForMediaAccess(kind === "video" ? "camera" : "microphone")
    }
    answer(true)
  })
  // Sharing a screen: the system's own picker where there is one (macOS, and
  // Wayland, where asking for the sources is what shows it)
  pages.setDisplayMediaRequestHandler((request, answer) => {
    desktopCapturer.getSources({ types: ["screen", "window"] }).then((sources) => answer(sources.length ? { video: sources[0] } : null), () => answer(null))
  }, { useSystemPicker: true })
  // A link to a file opens a window that never gets a page: it goes with the file
  pages.on("will-download", (event, item, contents) => {
    const window = contents && BrowserWindow.fromWebContents(contents)
    if (window && !contents.getURL()) item.once("done", () => window.isDestroyed() || window.close())
  })

  open(page(config.server, waiting))
  showPreviousUpdateFailure()
  // Check whether this app is behind what the server expects, after the first window opens
  checkForUpdates({ manual: false })
}

function isFindWindow(win) {
  return Boolean(win && !win.isDestroyed() && findOwners.has(win.webContents.id))
}

function mainWindows() {
  return BrowserWindow.getAllWindows().filter((w) => !isFindWindow(w))
}

function activeWindow() {
  let win = BrowserWindow.getFocusedWindow()
  if (win && !win.isDestroyed() && findOwners.has(win.webContents.id)) {
    win = findOwners.get(win.webContents.id)
  }
  if (!win || win.isDestroyed()) win = latest
  return win && !win.isDestroyed() ? win : null
}

function openSettings() {
  const profile = config.server.replace(/\/*$/, "") + "/profile/edit"
  const win = activeWindow()
  if (win) {
    win.webContents.loadURL(profile)
    if (win.isMinimized()) win.restore()
    win.focus()
  } else {
    open(profile)
  }
}

function printActiveWindow() {
  const win = activeWindow()
  if (win) win.webContents.print()
}

function positionFindBar(parent) {
  const findWin = findWindows.get(parent)
  if (!findWin || findWin.isDestroyed() || parent.isDestroyed()) return
  findWin.setBounds(findBarBounds(parent.getContentBounds(), { strip, stripHeight }))
}

function closeFindBar(parent, { refocus = true } = {}) {
  const findWin = findWindows.get(parent)
  if (!parent.isDestroyed()) {
    parent.webContents.stopFindInPage("clearSelection")
  }
  if (findWin) {
    findWindows.delete(parent)
    if (!findWin.isDestroyed()) {
      findOwners.delete(findWin.webContents.id)
      findWin.close()
    }
  }
  if (refocus && !parent.isDestroyed()) {
    parent.focus()
  }
}

function openFindBar() {
  const parent = activeWindow()
  if (!parent || !ours(parent.webContents.getURL())) return
  let findWin = findWindows.get(parent)
  if (findWin && !findWin.isDestroyed()) {
    positionFindBar(parent)
    findWin.show()
    findWin.focus()
    findWin.webContents.send("dobase:find-focus", lastFindText.get(parent) || "")
    return
  }

  const bounds = findBarBounds(parent.getContentBounds(), { strip, stripHeight })
  findWin = new BrowserWindow({
    parent,
    ...bounds,
    frame: false,
    resizable: false,
    movable: false,
    minimizable: false,
    maximizable: false,
    fullscreenable: false,
    skipTaskbar: true,
    show: false,
    hasShadow: true,
    backgroundColor: nativeTheme.shouldUseDarkColors ? "#2c2c2e" : "#ffffff",
    webPreferences: {
      preload: path.join(__dirname, "find_preload.js"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
    },
  })
  findWin.setMenuBarVisibility(false)
  findWindows.set(parent, findWin)
  findOwners.set(findWin.webContents.id, parent)

  const findContents = findWin.webContents
  findContents.setWindowOpenHandler(() => ({ action: "deny" }))
  findContents.on("will-navigate", (event) => event.preventDefault())
  findContents.on("will-redirect", (event) => event.preventDefault())

  findWin.once("ready-to-show", () => {
    if (findWin.isDestroyed() || parent.isDestroyed()) return
    positionFindBar(parent)
    findWin.show()
    findWin.focus()
    findContents.send("dobase:find-focus", lastFindText.get(parent) || "")
  })
  findWin.on("closed", () => {
    if (findWindows.get(parent) === findWin) {
      findWindows.delete(parent)
      if (!parent.isDestroyed()) {
        parent.webContents.stopFindInPage("clearSelection")
        parent.focus()
      }
    }
    findOwners.delete(findContents.id)
  })

  findWin.loadFile(path.join(__dirname, "find.html"))
}

function navigateHistory(direction) {
  const win = activeWindow()
  if (!win) return
  const contents = win.webContents
  const nav = contents.navigationHistory
  if (direction === "back") {
    if (nav ? nav.canGoBack() : contents.canGoBack()) {
      if (nav) nav.goBack()
      else contents.goBack()
    }
  } else if (nav ? nav.canGoForward() : contents.canGoForward()) {
    if (nav) nav.goForward()
    else contents.goForward()
  }
}

function readUpdateStamp() {
  try {
    const saved = JSON.parse(fs.readFileSync(updateStamp, "utf8"))
    return {
      checkedAt: typeof saved.checkedAt === "number" ? saved.checkedAt : null,
      customElectronNotifiedAt: typeof saved.customElectronNotifiedAt === "number" ? saved.customElectronNotifiedAt : null,
    }
  } catch {
    return { checkedAt: null, customElectronNotifiedAt: null }
  }
}

function writeUpdateStamp(stamp) {
  try {
    fs.mkdirSync(config.data, { recursive: true })
    fs.writeFileSync(updateStamp, JSON.stringify(stamp) + "\n")
  } catch {}
}

function consumePendingAppUpdate() {
  try {
    if (!fs.existsSync(pendingAppUpdateFile)) return false
    fs.unlinkSync(pendingAppUpdateFile)
    return true
  } catch {
    return false
  }
}

function writeUpdateFailure(errorMessage) {
  try {
    fs.mkdirSync(config.data, { recursive: true })
    fs.writeFileSync(updateFailureFile, JSON.stringify({
      error: errorMessage,
      log: updateLog,
      at: new Date().toISOString(),
    }) + "\n")
  } catch {}
}

function showPreviousUpdateFailure() {
  let saved = null
  try {
    const raw = fs.readFileSync(updateFailureFile, "utf8")
    fs.unlinkSync(updateFailureFile)
    saved = JSON.parse(raw)
  } catch {
    return
  }
  const notice = formatUpdateFailure(saved)
  if (!notice) return
  const parent = activeWindow()
  if (parent) dialog.showMessageBox(parent, notice)
  else dialog.showMessageBox(notice)
}

async function checkForUpdates({ manual }) {
  const now = Date.now()
  const stamp = readUpdateStamp()
  if (!manual && !shouldCheck(stamp.checkedAt, now)) return

  const manifestURL = config.server.replace(/\/*$/, "") + "/manifest"
  let manifest
  try {
    const response = await net.fetch(manifestURL, {
      headers: { Accept: "application/json" },
      signal: AbortSignal.timeout(5000),
    })
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    manifest = await response.json()
  } catch (error) {
    if (manual) {
      const parent = activeWindow()
      const options = {
        type: "warning", buttons: ["OK"], defaultId: 0,
        message: "Could not check for updates",
        detail: `${manifestURL}\n${error && error.message ? error.message : String(error)}`,
      }
      if (parent) await dialog.showMessageBox(parent, options)
      else await dialog.showMessageBox(options)
    }
    return
  }

  stamp.checkedAt = now
  writeUpdateStamp(stamp)

  const status = checkClients({ cli: config.cli, electron: process.versions.electron }, manifest.dobase_clients)
  const decision = shouldNotifyUpdate(status, {
    manual,
    customElectron: config.customElectron,
    lastCustomElectronNotifiedAt: stamp.customElectronNotifiedAt,
    now,
  })
  const parent = activeWindow()
  if (decision.notify) {
    const options = updateDialogOptions(status, {
      name: config.name,
      server: config.server,
      customElectron: config.customElectron,
      electronVersion: process.versions.electron,
    })
    if (decision.customElectronOnly) {
      stamp.customElectronNotifiedAt = now
      writeUpdateStamp(stamp)
    }
    const { response } = parent ? await dialog.showMessageBox(parent, options) : await dialog.showMessageBox(options)
    if (options.canAutoUpdate && response === 0) runUpdate()
  } else if (manual && !status.outdated) {
    const parts = [`Electron ${process.versions.electron}`]
    if (config.cli) parts.push(`CLI ${config.cli}`)
    const options = {
      type: "info", buttons: ["OK"], defaultId: 0,
      message: `${config.name} is up to date`,
      detail: parts.join(" · "),
    }
    if (parent) await dialog.showMessageBox(parent, options)
    else await dialog.showMessageBox(options)
  }
}

function cliBinary() {
  return config.cliPath && fs.existsSync(config.cliPath) ? config.cliPath : "dobase"
}

function checkCanUpdate() {
  return new Promise((resolve) => {
    execFile(cliBinary(), ["update", "--check"], { timeout: 15000 }, (error, stdout, stderr) => {
      if (error) {
        resolve({ ok: false, reason: extractCheckFailure(error, stdout, stderr) })
      } else {
        resolve({ ok: true, reason: "" })
      }
    })
  })
}

function spawnDetachedUpdate(extraEnv, onSpawn, onError) {
  const cli = cliBinary()
  let logFd = "ignore"
  try {
    fs.mkdirSync(config.data, { recursive: true })
    logFd = fs.openSync(updateLog, "w")
  } catch {}
  const child = spawn(cli, ["update"], {
    detached: true,
    stdio: ["ignore", logFd, logFd],
    env: { ...process.env, DOBASE_APP_UPDATE: "1", DOBASE_UPDATE_LOG: updateLog, ...extraEnv },
  })
  if (typeof logFd === "number") {
    try { fs.closeSync(logFd) } catch {}
  }
  child.once("spawn", () => {
    child.unref()
    if (onSpawn) onSpawn()
  })
  child.once("error", (err) => {
    if (onError) onError(err)
  })
}

async function runUpdate() {
  const check = await checkCanUpdate()
  if (!check.ok) {
    const parent = activeWindow()
    const options = {
      type: "warning", buttons: ["OK"], defaultId: 0,
      message: `Could not update ${config.name}`,
      detail: check.reason,
    }
    if (parent) await dialog.showMessageBox(parent, options)
    else await dialog.showMessageBox(options)
    return
  }
  pendingUpdateEnv = {}
  app.quit()
}

// show is the app being asked for: on a page, or just to come forward.
function show(link) {
  if (!started) {
    waiting = link || waiting
    return
  }
  const address = page(config.server, link)
  if (address || !latest) return open(address)
  if (latest.isMinimized()) latest.restore()
  latest.focus()
}

function linkIn(argv) {
  return argv.slice(1).find((argument) => page(config.server, argument)) || null
}

function open(address, where = place()) {
  const window = new BrowserWindow({
    ...where, minWidth: 360, minHeight: 400, title: config.name,
    backgroundColor: nativeTheme.shouldUseDarkColors ? "#1c1c1e" : "#f5f5f7",
    ...(strip ? { titleBarStyle: "hidden", titleBarOverlay: { height: stripHeight } } : {}),
    webPreferences: { preload: path.join(__dirname, "preload.js"), spellcheck: true },
  })
  // The menu's keys work without its bar, which Alt would otherwise bring out
  window.setMenuBarVisibility(false)
  latest = window
  window.on("focus", () => { latest = window })
  for (const eventName of ["move", "resize", "enter-full-screen", "leave-full-screen", "maximize", "unmaximize"]) {
    window.on(eventName, () => positionFindBar(window))
  }
  window.on("close", () => {
    try {
      fs.writeFileSync(kept, JSON.stringify(window.getNormalBounds()))
    } catch {}
  })
  window.on("closed", () => {
    closeFindBar(window, { refocus: false })
    if (latest === window) latest = mainWindows()[0] || null
  })

  const contents = window.webContents
  contents.on("found-in-page", (event, result) => {
    const findWin = findWindows.get(window)
    if (findWin && !findWin.isDestroyed()) {
      findWin.webContents.send("dobase:find-result", { active: result.activeMatchOrdinal, matches: result.matches })
    }
  })
  // Another page of the server gets a window of its own, the rest goes to the system
  contents.setWindowOpenHandler(({ url }) => {
    if (ours(url)) open(url)
    else if (outward(url)) shell.openExternal(url)
    return { action: "deny" }
  })
  const stay = (event) => {
    if (!event.isMainFrame || ours(event.url)) return
    event.preventDefault()
    if (outward(event.url)) shell.openExternal(event.url)
    if (!contents.getURL()) window.close()
  }
  contents.on("will-navigate", stay)
  contents.on("will-redirect", stay)
  // A page with unfinished work (an unsent mail, a call) is asked about first
  contents.on("will-prevent-unload", (event) => {
    const leave = dialog.showMessageBoxSync(window, {
      type: "question", buttons: ["Leave", "Stay"], defaultId: 1, cancelId: 1,
      message: "Leave this page?", detail: "Changes you made may not be saved.",
    }) === 0
    if (leave) event.preventDefault()
    else pendingUpdateEnv = null
  })
  contents.on("context-menu", (event, at) => {
    const items = menuFor(contents, at)
    if (items.length) Menu.buildFromTemplate(items).popup({ window })
  })
  contents.on("did-fail-load", async (event, code, description, failed, mainFrame) => {
    // -3 is a page that gave way to another one, or to a download
    if (!mainFrame || code === -3 || window.isDestroyed()) return
    const { response } = await dialog.showMessageBox(window, {
      type: "warning", buttons: ["Try Again", "Close"], defaultId: 0, cancelId: 1,
      message: `${config.name} can't be reached`, detail: `${failed}\n${description}`,
    })
    if (window.isDestroyed()) return
    if (response === 0) contents.loadURL(failed)
    else window.close()
  })

  // The page says how high it keeps the top of the window free (--titlebar-height,
  // app_window.css). A server from before it knew of this window keeps nothing
  // free: its page would lie under the window's buttons with nothing to drag the
  // window by, so the window is made again with its title bar.
  const keepsStrip = async () => {
    if (!ours(contents.getURL())) return
    contents.off("dom-ready", keepsStrip)
    const free = await contents.executeJavaScript('parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--titlebar-height"))').catch(() => stripHeight)
    if (free > 0 || !strip || window.isDestroyed()) return
    strip = false
    open(contents.getURL(), window.getNormalBounds())
    window.destroy()
  }
  if (strip) contents.on("dom-ready", keepsStrip)

  window.loadURL(address || config.server.replace(/\/*$/, "/"))
  return window
}

// place is where a new window goes: a step from the one you are in, or where
// the last one was when the app closed.
function place() {
  const from = activeWindow()
  if (from && !from.isDestroyed()) {
    const { x, y, width, height } = from.getNormalBounds()
    return { x: x + 28, y: y + 28, width, height }
  }
  try {
    const last = JSON.parse(fs.readFileSync(kept, "utf8"))
    const display = screen.getDisplayMatching(last).workArea
    // A screen that is gone takes its place along
    const inSight = last.x < display.x + display.width && last.x + last.width > display.x &&
      last.y < display.y + display.height && last.y + last.height > display.y
    if (last.width > 0 && last.height > 0 && inSight) return { x: last.x, y: last.y, width: last.width, height: last.height }
  } catch {}
  return { width: 1440, height: 900 }
}

// menuFor is the menu under the right mouse button, which a browser brings and
// Electron leaves out: spelling, the clipboard, and what to do with a link or
// a picture.
function menuFor(contents, at) {
  const items = []
  for (const word of at.dictionarySuggestions) items.push({ label: word, click: () => contents.replaceMisspelling(word) })
  if (at.misspelledWord) {
    items.push({ label: "Add to Dictionary", click: () => contents.session.addWordToSpellCheckerDictionary(at.misspelledWord) }, { type: "separator" })
  }
  if (at.linkURL) {
    if (ours(at.linkURL)) items.push({ label: "Open in New Window", click: () => open(at.linkURL) })
    else if (outward(at.linkURL)) items.push({ label: "Open in Browser", click: () => shell.openExternal(at.linkURL) })
    items.push({ label: "Copy Link", click: () => clipboard.writeText(at.linkURL) }, { type: "separator" })
  }
  if (at.mediaType === "image") {
    items.push({ label: "Copy Image", click: () => contents.copyImageAt(at.x, at.y) })
    if (at.srcURL) items.push({ label: "Save Image As…", click: () => contents.downloadURL(at.srcURL) })
    items.push({ type: "separator" })
  }
  if (at.isEditable) items.push({ role: "cut" }, { role: "copy" }, { role: "paste" }, { role: "selectAll" })
  else if (at.selectionText) items.push({ role: "copy" })
  while (items.length && items[items.length - 1].type === "separator") items.pop()
  return items
}
