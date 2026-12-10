import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { Script } from "node:vm"

// The app `dobase app install` makes is Electron started on these scripts, which
// are of the older kind there (require, module.exports) and so are read as that
const shell = new URL("../../cli/internal/command/shell/", import.meta.url)
const script = (/** @type {string} */ name) => new Script(`(function (require, module, exports, __dirname) {${readFileSync(new URL(name, shell), "utf8")}\n})`, { filename: name })
/** @param {string} name */
function loadShell(name) {
  const mod = { exports: /** @type {Record<string, any>} */ ({}) }
  script(name).runInThisContext()(null, mod, mod.exports, "")
  return mod.exports
}

const { inside, page, outward } = loadShell("links.js")
const {
  DAY_MS,
  WEEK_MS,
  parseCalVer,
  parseCliVersion,
  versionOlder,
  majorVersion,
  checkClients,
  shouldCheck,
  shouldNotifyUpdate,
  updateDialogOptions,
  formatUpdateFailure,
  extractCheckFailure,
  cleanUpdateEnv,
  appLaunchPath,
  updateArgs,
} = loadShell("updates.js")
const { buildMenuTemplate } = loadShell("menu.js")
const { FIND_BAR_WIDTH, FIND_BAR_HEIGHT, findBarBounds, formatFindCount, sameFileURL } = loadShell("find.js")

test("the server's own pages are inside, everything else is not", () => {
  for (const address of ["https://dobase.test/", "https://dobase.test/tools/8/board?card=3#top", "https://dobase.test"]) {
    assert.ok(inside("https://dobase.test", address), address)
    assert.ok(inside("https://dobase.test/", address), address)
  }
  for (const address of ["http://dobase.test/", "https://dobase.test.example.com/", "https://dobase.test:8443/", "https://example.com/https://dobase.test/",
    "https://dobase.test@example.com/", "blob:https://dobase.test/1234", "javascript:alert(1)", "about:blank", "", "tools/8", null, undefined]) {
    assert.ok(!inside("https://dobase.test", address), String(address))
  }
})

test("a server under a path keeps to that path", () => {
  assert.ok(inside("https://example.com/dobase", "https://example.com/dobase/tools/8"))
  assert.ok(inside("https://example.com/dobase/", "https://example.com/dobase"))
  assert.ok(!inside("https://example.com/dobase", "https://example.com/"))
  assert.ok(!inside("https://example.com/dobase", "https://example.com/dobase-two/tools/8"))
})

test("a link handed to the app is a page of the server or nothing", () => {
  assert.equal(page("https://dobase.test", "web+dobase://tools/8/mails/new?draft_id=400"), "https://dobase.test/tools/8/mails/new?draft_id=400")
  assert.equal(page("https://dobase.test/", "web+dobase:tools/8"), "https://dobase.test/tools/8")
  assert.equal(page("https://dobase.test", "web+dobase://"), "https://dobase.test/")
  assert.equal(page("https://example.com/dobase", "web+dobase://tools/8"), "https://example.com/dobase/tools/8")
  assert.equal(page("https://dobase.test", "https://dobase.test/tools/8"), "https://dobase.test/tools/8")

  // What Electron is started with beside a link, and links that lead away
  for (const link of ["https://example.com/tools/8", "web+dobase://../../etc", "/home/someone/.local/share/dobase/shell", "--no-sandbox", "", null, undefined]) {
    const address = page("https://example.com/dobase", link)
    assert.ok(address === null || address.startsWith("https://example.com/dobase/"), `${link} became ${address}`)
  }
  assert.equal(page("https://dobase.test", "https://example.com/"), null)
  assert.equal(page("https://dobase.test", "/home/someone/.local/share/dobase/shell"), null)
  assert.equal(page("https://dobase.test", undefined), null)
})

test("only pages, letters and numbers to call are handed to the system", () => {
  for (const address of ["https://example.com/", "http://example.com/", "mailto:someone@example.com", "tel:+31612345678"]) assert.ok(outward(address), address)
  for (const address of ["file:///etc/passwd", "javascript:alert(1)", "smb://server/share", "vscode://open", "", "example.com", null]) assert.ok(!outward(address), String(address))
})

test("CalVer and Electron versions are compared against dobase_clients", () => {
  assert.deepEqual(parseCalVer("2026.12.09"), [2026, 12, 9])
  assert.equal(parseCalVer("dev"), null)
  assert.equal(versionOlder("2026.09.24", "2026.12.09"), true)
  assert.equal(versionOlder("2026.12.09", "2026.12.09"), false)
  assert.equal(versionOlder("2026.12.10", "2026.12.09"), false)
  assert.equal(versionOlder("dev", "2026.12.09"), false)
  assert.equal(majorVersion("44.6.0"), 44)
  assert.equal(majorVersion(44), 44)
  assert.equal(majorVersion("unknown"), null)

  assert.equal(checkClients({ cli: "2026.12.09", electron: "44.6.0" }, { cli: "2026.12.09", electron: 44 }).outdated, false)
  assert.equal(checkClients({ cli: "2026.09.24", electron: "44.6.0" }, { cli: "2026.12.09", electron: 44 }).cliOutdated, true)
  assert.equal(checkClients({ cli: "2026.12.09", electron: "43.2.1" }, { cli: "2026.12.09", electron: 44 }).electronOutdated, true)
  assert.equal(checkClients({ cli: "dev", electron: "44.6.0" }, { cli: "2026.12.09", electron: 44 }).outdated, false)
  assert.equal(checkClients({ cli: "dev", electron: "43.0.0" }, { cli: "2026.12.09", electron: 44 }).outdated, true)
  assert.equal(checkClients({ cli: "2026.09.24", electron: "43.0.0" }, null).outdated, false)

  // Installed CLI newer than app config.cli triggers update even without a manifest
  assert.equal(parseCliVersion("dobase 2026.12.10\n"), "2026.12.10")
  assert.equal(parseCliVersion("dobase dev\n"), null)
  const behindInstalled = checkClients({ cli: "2026.12.09", electron: "44.6.0" }, null, "2026.12.10")
  assert.equal(behindInstalled.outdated, true)
  assert.equal(behindInstalled.cliOutdated, true)
  assert.equal(behindInstalled.cliOlderThanInstalled, true)
  assert.equal(checkClients({ cli: "2026.12.10", electron: "44.6.0" }, null, "2026.12.10").outdated, false)
  assert.equal(checkClients({ cli: "dev", electron: "44.6.0" }, null, "2026.12.10").outdated, false)
})

test("update check runs at most once per day and custom --electron warns at most once per week", () => {
  const now = 1_700_000_000_000
  assert.equal(shouldCheck(null, now), true)
  assert.equal(shouldCheck(undefined, now), true)
  assert.equal(shouldCheck(now - DAY_MS + 1, now), false)
  assert.equal(shouldCheck(now - DAY_MS, now), true)

  const electronOnly = checkClients({ cli: "2026.12.09", electron: "43.0.0" }, { cli: "2026.12.09", electron: 44 })
  assert.deepEqual(shouldNotifyUpdate(electronOnly, {
    manual: false,
    customElectron: "/opt/electron/electron",
    lastCustomElectronNotifiedAt: null,
    now,
  }), { notify: true, customElectronOnly: true })
  assert.deepEqual(shouldNotifyUpdate(electronOnly, {
    manual: false,
    customElectron: "/opt/electron/electron",
    lastCustomElectronNotifiedAt: now - WEEK_MS + 1,
    now,
  }), { notify: false, customElectronOnly: true })
  assert.deepEqual(shouldNotifyUpdate(electronOnly, {
    manual: false,
    customElectron: "/opt/electron/electron",
    lastCustomElectronNotifiedAt: now - WEEK_MS,
    now,
  }), { notify: true, customElectronOnly: true })
  assert.deepEqual(shouldNotifyUpdate(electronOnly, {
    manual: true,
    customElectron: "/opt/electron/electron",
    lastCustomElectronNotifiedAt: now - 1000,
    now,
  }), { notify: true, customElectronOnly: true })

  // When the CLI is also behind, notify even within the weekly custom-electron window
  const bothOutdated = checkClients({ cli: "2026.09.24", electron: "43.0.0" }, { cli: "2026.12.09", electron: 44 })
  assert.deepEqual(shouldNotifyUpdate(bothOutdated, {
    manual: false,
    customElectron: "/opt/electron/electron",
    lastCustomElectronNotifiedAt: now - 1000,
    now,
  }), { notify: true, customElectronOnly: false })
})

test("update dialogs explain custom --electron paths and previous update failures", () => {
  const electronOnly = checkClients({ cli: "2026.12.09", electron: "43.0.0" }, { cli: "2026.12.09", electron: 44 })
  const customDlg = updateDialogOptions(electronOnly, {
    name: "Dobase",
    server: "https://dobase.test",
    customElectron: "/opt/electron/electron",
    electronVersion: "43.0.0",
  })
  assert.equal(customDlg.canAutoUpdate, false)
  assert.deepEqual(customDlg.buttons, ["OK"])
  assert.ok(customDlg.detail.includes("/opt/electron/electron"))
  assert.ok(customDlg.detail.includes("Electron 44"))
  assert.ok(customDlg.detail.includes("dobase app install --electron default"))

  const bothOutdated = checkClients({ cli: "2026.09.24", electron: "43.0.0" }, { cli: "2026.12.09", electron: 44 })
  const bothDlg = updateDialogOptions(bothOutdated, {
    name: "Dobase",
    server: "https://dobase.test",
    customElectron: "/opt/electron/electron",
    electronVersion: "43.0.0",
  })
  assert.equal(bothDlg.canAutoUpdate, true)
  assert.deepEqual(bothDlg.buttons, ["Update", "Later"])
  assert.ok(bothDlg.detail.includes("/opt/electron/electron"))
  assert.ok(bothDlg.detail.includes("dobase app install --electron default"))

  const installedOnly = checkClients({ cli: "2026.12.09", electron: "44.6.0" }, null, "2026.12.10")
  const installedDlg = updateDialogOptions(installedOnly, {
    name: "Dobase",
    server: "https://dobase.test",
    electronVersion: "44.6.0",
  })
  assert.equal(installedDlg.canAutoUpdate, true)
  assert.deepEqual(installedDlg.buttons, ["Update", "Later"])
  assert.ok(installedDlg.detail.includes("2026.12.10"))

  const cleanEnv = cleanUpdateEnv({
    PATH: "/usr/bin",
    HOME: "/home/sem",
    DOBASE_URL: "https://dobase.test",
    DOBASE_TOKEN: "secret",
    DOBASE_APP_UPDATE: "1",
    ELECTRON_RUN_AS_NODE: "1",
  })
  assert.deepEqual(cleanEnv, { PATH: "/usr/bin", HOME: "/home/sem" })

  assert.equal(appLaunchPath({ platform: "darwin", execPath: "/Users/sem/Applications/Dobase.app/Contents/MacOS/Electron" }), "/Users/sem/Applications/Dobase.app")
  assert.equal(appLaunchPath({ platform: "linux", execPath: "/usr/bin/electron" }), "/usr/bin/electron")

  assert.deepEqual(
    updateArgs({
      data: "/home/sem/.local/share/dobase/data",
      log: "/home/sem/.local/share/dobase/data/update.log",
      platform: "linux",
      execPath: "/usr/bin/electron",
      code: "/home/sem/.local/share/dobase/shell",
    }),
    [
      "update", "--from-app",
      "--app-data", "/home/sem/.local/share/dobase/data",
      "--app-log", "/home/sem/.local/share/dobase/data/update.log",
      "--app-path", "/usr/bin/electron",
      "--app-code", "/home/sem/.local/share/dobase/shell",
    ],
  )
  assert.deepEqual(
    updateArgs({
      data: "/Users/sem/.local/share/dobase/data",
      log: "/Users/sem/.local/share/dobase/data/update.log",
      platform: "darwin",
      execPath: "/Users/sem/Applications/Dobase.app/Contents/MacOS/Electron",
      code: "/Users/sem/Applications/Dobase.app/Contents/Resources/app",
    }),
    [
      "update", "--from-app",
      "--app-data", "/Users/sem/.local/share/dobase/data",
      "--app-log", "/Users/sem/.local/share/dobase/data/update.log",
      "--app-path", "/Users/sem/Applications/Dobase.app",
    ],
  )

  const failure = formatUpdateFailure({ error: "Updated dobase, but app install failed", log: "/data/update.log" })
  assert.equal(failure.message, "The previous update failed")
  assert.ok(failure.detail.includes("Updated dobase, but app install failed"))
  assert.ok(failure.detail.includes("/data/update.log"))
  assert.equal(formatUpdateFailure(null), null)
  assert.equal(formatUpdateFailure({ error: "  " }), null)

  assert.equal(extractCheckFailure(new Error("exit 1"), "", "Error: Cannot write to /usr/local/bin\n"), "Cannot write to /usr/local/bin")
  assert.ok(extractCheckFailure(Object.assign(new Error("spawn"), { code: "ENOENT" }), "", "").includes("dobase"))
})

test("Find WebContentsView bounds, count formatting, and file URL sender check", () => {
  assert.deepEqual(
    findBarBounds([1200, 800], { strip: true, stripHeight: 36 }),
    { x: 1200 - FIND_BAR_WIDTH - 12, y: 36 + 8, width: FIND_BAR_WIDTH, height: FIND_BAR_HEIGHT },
  )
  assert.deepEqual(
    findBarBounds({ width: 1000, height: 700 }, { strip: false }),
    { x: 1000 - FIND_BAR_WIDTH - 12, y: 8, width: FIND_BAR_WIDTH, height: FIND_BAR_HEIGHT },
  )
  const narrow = findBarBounds([260, 400], { strip: false })
  assert.equal(narrow.width, 236)
  assert.equal(narrow.x, 12)

  assert.equal(formatFindCount("", { active: 1, matches: 3 }), "")
  assert.equal(formatFindCount("abc", { active: 2, matches: 5 }), "2 / 5")
  assert.equal(formatFindCount("abc", { active: 0, matches: 0 }), "0 / 0")

  assert.equal(sameFileURL("file:///app/shell/find.html", "file:///app/shell/find.html"), true)
  assert.equal(sameFileURL("file:///app/shell/find.html#q", "file:///app/shell/find.html"), true)
  assert.equal(sameFileURL("file:///app/shell/other.html", "file:///app/shell/find.html"), false)
  assert.equal(sameFileURL("https://dobase.test/find.html", "file:///app/shell/find.html"), false)
  assert.equal(sameFileURL(undefined, "file:///app/shell/find.html"), false)
})

test("macOS menu has app menu with Settings and Check for Updates, plus File, Edit, View, Window", () => {
  /** @type {string[]} */
  const called = []
  const actions = {
    settings: () => called.push("settings"),
    checkForUpdates: () => called.push("updates"),
    newWindow: () => called.push("newWindow"),
    print: () => called.push("print"),
    find: () => called.push("find"),
    findNext: () => called.push("findNext"),
    findPrevious: () => called.push("findPrevious"),
    back: () => called.push("back"),
    forward: () => called.push("forward"),
  }
  const template = buildMenuTemplate({ name: "Our Tools", mac: true, actions })
  assert.deepEqual(template.map((/** @type {any} */ m) => m.label || m.role), ["Our Tools", "File", "Edit", "View", "windowMenu"])

  const appItems = template[0].submenu
  const settings = appItems.find((/** @type {any} */ i) => i.label === "Settings…")
  const updates = appItems.find((/** @type {any} */ i) => i.label === "Check for Updates…")
  assert.equal(settings.accelerator, "CmdOrCtrl+,")
  assert.ok(updates)
  settings.click()
  updates.click()

  const fileItems = template[1].submenu
  assert.equal(fileItems.find((/** @type {any} */ i) => i.label === "New Window").accelerator, "CmdOrCtrl+N")
  assert.equal(fileItems.find((/** @type {any} */ i) => i.role === "close").label, "Close Window")
  assert.equal(fileItems.find((/** @type {any} */ i) => i.label === "Print…").accelerator, "CmdOrCtrl+P")

  const editItems = template[2].submenu
  assert.equal(editItems.find((/** @type {any} */ i) => i.label === "Find…").accelerator, "CmdOrCtrl+F")
  assert.equal(editItems.find((/** @type {any} */ i) => i.label === "Find Next").accelerator, "CmdOrCtrl+G")
  assert.equal(editItems.find((/** @type {any} */ i) => i.label === "Find Previous").accelerator, "Shift+CmdOrCtrl+G")

  const viewItems = template[3].submenu
  assert.equal(viewItems.find((/** @type {any} */ i) => i.label === "Back").accelerator, "CmdOrCtrl+[")
  assert.equal(viewItems.find((/** @type {any} */ i) => i.label === "Forward").accelerator, "CmdOrCtrl+]")
  assert.ok(viewItems.some((/** @type {any} */ i) => i.role === "reload"))
  assert.ok(viewItems.some((/** @type {any} */ i) => i.role === "zoomIn"))
  assert.ok(viewItems.some((/** @type {any} */ i) => i.role === "togglefullscreen"))

  fileItems.find((/** @type {any} */ i) => i.label === "New Window").click()
  fileItems.find((/** @type {any} */ i) => i.label === "Print…").click()
  editItems.find((/** @type {any} */ i) => i.label === "Find…").click()
  editItems.find((/** @type {any} */ i) => i.label === "Find Next").click()
  editItems.find((/** @type {any} */ i) => i.label === "Find Previous").click()
  viewItems.find((/** @type {any} */ i) => i.label === "Back").click()
  viewItems.find((/** @type {any} */ i) => i.label === "Forward").click()
  assert.deepEqual(called, ["settings", "updates", "newWindow", "print", "find", "findNext", "findPrevious", "back", "forward"])
})

test("Linux menu omits app menu and puts Settings and Check for Updates in File", () => {
  const template = buildMenuTemplate({ name: "Dobase", mac: false, actions: {} })
  assert.deepEqual(template.map((/** @type {any} */ m) => m.label || m.role), ["File", "Edit", "View", "windowMenu"])
  const fileItems = template[0].submenu
  assert.equal(fileItems.find((/** @type {any} */ i) => i.label === "Settings…").accelerator, "CmdOrCtrl+,")
  assert.ok(fileItems.find((/** @type {any} */ i) => i.label === "Check for Updates…"))
  assert.ok(fileItems.find((/** @type {any} */ i) => i.role === "quit"))
})

test("preload.js stays focused on data-app-window and badge bridge without injecting page UI", () => {
  const preload = readFileSync(new URL("preload.js", shell), "utf8")
  assert.ok(preload.includes("appWindow"))
  assert.ok(preload.includes("dobase:badge"))
  assert.ok(!preload.includes("attachShadow"))
  assert.ok(!preload.includes("dobase:find"))
})

test("main.js uses WebContentsView for Find, verifies senderFrame, and has no startup auto-update env vars", () => {
  const main = readFileSync(new URL("main.js", shell), "utf8")
  assert.ok(main.includes("ours(event.senderFrame?.url)"))
  assert.ok(main.includes("sameFileURL(event.senderFrame?.url, findURL)"))
  assert.ok(main.includes("new WebContentsView"))
  assert.ok(main.includes("contentView.addChildView"))
  assert.ok(!main.includes("DOBASE_APP_UPDATE"))
  assert.ok(!main.includes("DOBASE_APP_ONLY"))
  assert.ok(!main.includes("pending-app-update"))
})

test("the scripts are ones Electron can read", () => {
  for (const name of ["main.js", "preload.js", "links.js", "menu.js", "updates.js", "find.js", "find_preload.js", "find_view.js"]) {
    assert.doesNotThrow(() => script(name), name)
  }
})
