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

// parseCliVersion extracts the CalVer string from `dobase --version` output.
function parseCliVersion(output) {
  if (typeof output !== "string") return null
  const match = output.trim().match(/^(?:dobase\s+)?(v?\d+(?:\.\d+)+)$/)
  return match && parseCalVer(match[1]) ? match[1].replace(/^v/, "") : null
}

// checkClients compares the installed app (cli CalVer, electron version) with
// the manifest's dobase_clients object and optionally the installed CLI version.
function checkClients(current, expected, installedCli = null) {
  const currentCli = current && current.cli && current.cli !== "dev" ? current.cli : null
  const expectedCli = expected && typeof expected === "object" && typeof expected.cli === "string" ? expected.cli : null
  const installed = typeof installedCli === "string" && installedCli ? installedCli : null
  const cliOlderThanManifest = Boolean(currentCli && expectedCli && versionOlder(currentCli, expectedCli))
  const cliOlderThanInstalled = Boolean(currentCli && installed && versionOlder(currentCli, installed))
  const cliOutdated = cliOlderThanManifest || cliOlderThanInstalled

  const haveElectron = majorVersion(current && current.electron)
  const wantElectron = expected && typeof expected === "object" ? majorVersion(expected.electron) : null
  const electronOutdated = haveElectron !== null && wantElectron !== null && haveElectron < wantElectron

  return {
    outdated: cliOutdated || electronOutdated,
    cliOutdated,
    cliOlderThanManifest,
    cliOlderThanInstalled,
    electronOutdated,
    requiredCli: expectedCli,
    installedCli: installed,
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
      detail: `${appName} uses your custom Electron at ${customPath} (Electron ${electronVersion}), which is older than Electron ${status.requiredElectron} expected by ${server}. Update ${customPath} yourself, or run \`dobase app install --electron default\`.`,
      canAutoUpdate: false,
    }
  }

  let detail = status.cliOlderThanInstalled && !status.cliOlderThanManifest && !status.electronOutdated
    ? `A newer dobase CLI (${status.installedCli}) is installed. Updating will run \`dobase update\` and reopen the app.`
    : `Your desktop app is older than what ${server} expects. Updating will run \`dobase update\` and reopen the app.`
  if (customPath && status.electronOutdated) {
    detail += `\n\nNote: your custom Electron at ${customPath} (Electron ${electronVersion}) is older than Electron ${status.requiredElectron} and must be updated by hand, or run \`dobase app install --electron default\`.`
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

// cleanUpdateEnv builds a clean environment for spawning `dobase`: keeps the
// system environment while stripping DOBASE_* and ELECTRON_* variables.
function cleanUpdateEnv(env) {
  const clean = {}
  if (!env || typeof env !== "object") return clean
  for (const [key, value] of Object.entries(env)) {
    if (value === undefined) continue
    const upper = key.toUpperCase()
    if (upper.startsWith("DOBASE_") || upper.startsWith("ELECTRON_")) continue
    clean[key] = value
  }
  return clean
}

// appLaunchPath returns the path to reopen this app if an update fails:
// the .app bundle on macOS, or process.execPath elsewhere.
function appLaunchPath({ platform, execPath }) {
  if (typeof execPath !== "string" || !execPath) return ""
  if (platform === "darwin") {
    const marker = ".app/Contents/MacOS/"
    const idx = execPath.indexOf(marker)
    if (idx >= 0) return execPath.slice(0, idx + 4)
  }
  return execPath
}

// updateArgs builds the CLI arguments for `dobase update` started from the app.
function updateArgs({ data, log, platform, execPath, code }) {
  const args = ["update", "--from-app"]
  if (data) args.push("--app-data", data)
  if (log) args.push("--app-log", log)
  const launchPath = appLaunchPath({ platform, execPath })
  if (launchPath) args.push("--app-path", launchPath)
  if (platform !== "darwin" && code) args.push("--app-code", code)
  return args
}

module.exports = {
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
}
