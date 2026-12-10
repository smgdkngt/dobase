// Pure helpers for checking whether this desktop app is behind what the server
// expects: CalVer comparison, Electron major check, throttling, and messages.

const DAY_MS = 24 * 60 * 60 * 1000
const WEEK_MS = 7 * DAY_MS

// parseCalVer turns "2026.12.09" into [2026, 12, 9], or null for non-release builds.
function parseCalVer(version) {
  if (typeof version !== "string") return null
  const clean = version.trim().replace(/^v/, "")
  if (!clean) return null
  const parts = clean.split(".")
  if (parts.length < 2) return null
  const nums = []
  for (const part of parts) {
    if (!/^\d+$/.test(part)) return null
    nums.push(Number(part))
  }
  return nums
}

// versionOlder says whether current is an older CalVer release than required.
function versionOlder(current, required) {
  const have = parseCalVer(current)
  const want = parseCalVer(required)
  if (!have || !want) return false
  const len = Math.max(have.length, want.length)
  for (let i = 0; i < len; i++) {
    const a = i < have.length ? have[i] : 0
    const b = i < want.length ? want[i] : 0
    if (a !== b) return a < b
  }
  return false
}

// majorVersion reads the leading major number from "44.6.0" or 44.
function majorVersion(version) {
  if (typeof version === "number" && Number.isInteger(version) && version > 0) return version
  if (typeof version !== "string") return null
  const match = version.trim().match(/^(\d+)/)
  return match ? Number(match[1]) : null
}

// checkClients compares the installed app (cli CalVer, electron version) with
// the manifest's dobase_clients object.
function checkClients(current, expected) {
  if (!expected || typeof expected !== "object") {
    return { outdated: false, cliOutdated: false, electronOutdated: false, requiredCli: null, requiredElectron: null }
  }
  const cliOutdated = current && current.cli && current.cli !== "dev" ? versionOlder(current.cli, expected.cli) : false
  const haveElectron = majorVersion(current && current.electron)
  const wantElectron = majorVersion(expected.electron)
  const electronOutdated = haveElectron !== null && wantElectron !== null && haveElectron < wantElectron
  return {
    outdated: cliOutdated || electronOutdated,
    cliOutdated,
    electronOutdated,
    requiredCli: typeof expected.cli === "string" ? expected.cli : null,
    requiredElectron: wantElectron,
  }
}

// shouldCheck says whether at least intervalMs (default: a day) has passed since lastCheckedAt (ms).
function shouldCheck(lastCheckedAt, now = Date.now(), intervalMs = DAY_MS) {
  if (typeof lastCheckedAt !== "number" || !Number.isFinite(lastCheckedAt)) return true
  return now - lastCheckedAt >= intervalMs
}

// shouldNotifyUpdate decides whether to show an update notice. When only a
// user-supplied --electron binary is outdated, it notifies at most once a week
// unless checked manually.
function shouldNotifyUpdate(status, options = {}) {
  if (!status || !status.outdated) {
    return { notify: false, customElectronOnly: false }
  }
  const customElectron = typeof options.customElectron === "string" && options.customElectron.trim() !== ""
  const customElectronOnly = customElectron && status.electronOutdated && !status.cliOutdated
  if (customElectronOnly && !options.manual) {
    const now = typeof options.now === "number" ? options.now : Date.now()
    if (!shouldCheck(options.lastCustomElectronNotifiedAt, now, WEEK_MS)) {
      return { notify: false, customElectronOnly: true }
    }
  }
  return { notify: true, customElectronOnly }
}

// updateDialogOptions builds the message box options for an outdated desktop app.
function updateDialogOptions(status, { name, server, customElectron, electronVersion }) {
  const appName = name || "Dobase"
  const customPath = typeof customElectron === "string" ? customElectron.trim() : ""
  if (customPath && status.electronOutdated && !status.cliOutdated) {
    return {
      type: "info",
      buttons: ["OK"],
      defaultId: 0,
      message: `A newer Electron is needed for ${appName}`,
      detail: `${appName} uses your custom Electron at ${customPath} (Electron ${electronVersion}), which is older than Electron ${status.requiredElectron} expected by ${server}. Update ${customPath} yourself, or reinstall without --electron.`,
      canAutoUpdate: false,
    }
  }

  let detail = `Your desktop app is older than what ${server} expects. Updating will run \`dobase update\` and reopen the app.`
  if (customPath && status.electronOutdated) {
    detail += `\n\nNote: your custom Electron at ${customPath} (Electron ${electronVersion}) is older than Electron ${status.requiredElectron} and must be updated by hand.`
  }
  return {
    type: "info",
    buttons: ["Update", "Later"],
    defaultId: 0,
    cancelId: 1,
    message: `A newer version of ${appName} is available`,
    detail,
    canAutoUpdate: true,
  }
}

// formatUpdateFailure builds the one-time notice shown on startup after an
// earlier app-initiated update failed.
function formatUpdateFailure(failure) {
  if (!failure || typeof failure.error !== "string" || !failure.error.trim()) return null
  const reason = failure.error.trim()
  const log = typeof failure.log === "string" ? failure.log.trim() : ""
  return {
    type: "warning",
    buttons: ["OK"],
    defaultId: 0,
    message: "The previous update failed",
    detail: log ? `${reason}\n\nSee ${log}` : reason,
  }
}

// extractCheckFailure turns `dobase update --check` error output into a single
// readable reason for the dialog.
function extractCheckFailure(error, stdout, stderr) {
  const raw = (typeof stderr === "string" && stderr.trim()) || (typeof stdout === "string" && stdout.trim()) || ""
  if (raw) {
    return raw.replace(/^Error:\s*/i, "").trim()
  }
  if (error && error.code === "ENOENT") {
    return "Could not find `dobase`. Run `dobase update` in your terminal to update the CLI and desktop app."
  }
  return (error && error.message) || String(error || "Unknown error")
}

module.exports = {
  DAY_MS,
  WEEK_MS,
  parseCalVer,
  versionOlder,
  majorVersion,
  checkClients,
  shouldCheck,
  shouldNotifyUpdate,
  updateDialogOptions,
  formatUpdateFailure,
  extractCheckFailure,
}
