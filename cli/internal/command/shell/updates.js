// Pure helpers for checking whether this desktop app is behind what the server
// expects: CalVer comparison, Electron major check, and once-a-day throttling.

const DAY_MS = 24 * 60 * 60 * 1000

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

// shouldCheck says whether at least a day has passed since lastCheckedAt (ms).
function shouldCheck(lastCheckedAt, now = Date.now(), intervalMs = DAY_MS) {
  if (typeof lastCheckedAt !== "number" || !Number.isFinite(lastCheckedAt)) return true
  return now - lastCheckedAt >= intervalMs
}

module.exports = { DAY_MS, parseCalVer, versionOlder, majorVersion, checkClients, shouldCheck }
