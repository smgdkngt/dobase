package command

import (
	"archive/tar"
	"archive/zip"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/smgdkngt/dobase/cli/internal/api"
	"github.com/smgdkngt/dobase/cli/internal/config"
)

// Version is the CLI release version, synced from the cli package.
var Version = "dev"

// Where CLI releases live, and what tests can swap.
var (
	cliReleases          = "https://github.com/smgdkngt/dobase/releases"
	currentExecutable    = os.Executable
	manifestCheckTimeout = 1500 * time.Millisecond
	updateCheckInterval  = 24 * time.Hour
	nowFunc              = time.Now
	waitAppExitTimeout   = 10 * time.Second
	reinstallApp         = func(exe, server string, noOpen bool) error {
		args := []string{"app", "install"}
		if noOpen {
			args = append(args, "--no-open")
		}
		cmd := exec.Command(exe, args...)
		cmd.Env = append(os.Environ(), "DOBASE_URL="+server)
		out, err := cmd.CombinedOutput()
		if err != nil {
			detail := strings.TrimSpace(string(out))
			if detail != "" {
				return fmt.Errorf("%s", detail)
			}
			return err
		}
		return nil
	}
)

// UpdateResult says what `dobase update` (or `dobase update --check`) found or installed.
type UpdateResult struct {
	Version        string
	CurrentVersion string
	Path           string
	UpToDate       bool
	CheckOnly      bool
	AppUpdated     bool
	AppDeferred    bool
	AppServer      string
	AppName        string
}

// parseCalVer parses a dot-separated release version such as "2026.12.09".
func parseCalVer(version string) ([]int, bool) {
	version = strings.TrimPrefix(strings.TrimSpace(version), "v")
	if version == "" {
		return nil, false
	}
	parts := strings.Split(version, ".")
	if len(parts) < 2 {
		return nil, false
	}
	nums := make([]int, len(parts))
	for i, part := range parts {
		if part == "" {
			return nil, false
		}
		n, err := strconv.Atoi(part)
		if err != nil || n < 0 {
			return nil, false
		}
		nums[i] = n
	}
	return nums, true
}

// VersionOlder says whether current is an older release than required.
// Non-release builds such as "dev" never count as older.
func VersionOlder(current, required string) bool {
	have, okHave := parseCalVer(current)
	want, okWant := parseCalVer(required)
	if !okHave || !okWant {
		return false
	}
	n := max(len(have), len(want))
	for i := 0; i < n; i++ {
		a, b := 0, 0
		if i < len(have) {
			a = have[i]
		}
		if i < len(want) {
			b = want[i]
		}
		if a != b {
			return a < b
		}
	}
	return false
}

// StartUpdateCheck asks the server's manifest in the background whether this CLI
// is behind, at most once a day. Returns nil when no check is due or possible.
// Errors are ignored silently so commands are never held up or broken by it.
func StartUpdateCheck(server, currentVersion string) <-chan string {
	if server == "" || currentVersion == "" || currentVersion == "dev" {
		return nil
	}
	if _, ok := parseCalVer(currentVersion); !ok {
		return nil
	}
	statePath := filepath.Join(config.StateDir(), "update-check.json")
	if checkedRecently(statePath, nowFunc()) {
		return nil
	}

	ch := make(chan string, 1)
	go func() {
		defer close(ch)
		required, ok := fetchRequiredCLI(server)
		if !ok {
			return
		}
		recordUpdateCheck(statePath, nowFunc())
		if required == "" || !VersionOlder(currentVersion, required) {
			return
		}
		ch <- fmt.Sprintf("A newer dobase CLI (%s) is available (you have %s). Run `dobase update` to update.", required, currentVersion)
	}()
	return ch
}

func checkedRecently(path string, now time.Time) bool {
	contents, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	data, err := api.Parse(contents)
	if err != nil {
		return false
	}
	checkedAt, err := time.Parse(time.RFC3339, data.Get("checked_at").S())
	if err != nil {
		return false
	}
	return now.Sub(checkedAt) < updateCheckInterval
}

func recordUpdateCheck(path string, now time.Time) {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return
	}
	tmp := path + ".new"
	body := api.Object("checked_at", now.UTC().Format(time.RFC3339)).Pretty() + "\n"
	if err := os.WriteFile(tmp, []byte(body), 0o600); err != nil {
		return
	}
	_ = os.Rename(tmp, path)
}

func fetchRequiredCLI(server string) (string, bool) {
	client := http.Client{Timeout: manifestCheckTimeout}
	req, err := http.NewRequest(http.MethodGet, strings.TrimRight(server, "/")+"/manifest", nil)
	if err != nil {
		return "", false
	}
	req.Header.Set("Accept", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return "", false
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 400 {
		return "", false
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", false
	}
	manifest, err := api.Parse(body)
	if err != nil || !manifest.IsObject() {
		return "", false
	}
	required := manifest.Get("dobase_clients", "cli").S()
	return required, true
}

// cliArchiveName is the release archive for this operating system and chip.
func cliArchiveName() (string, error) {
	switch goos + "/" + goarch {
	case "darwin/arm64":
		return "dobase-aarch64-apple-darwin.tar.gz", nil
	case "darwin/amd64":
		return "dobase-x86_64-apple-darwin.tar.gz", nil
	case "linux/amd64":
		return "dobase-x86_64-unknown-linux-musl.tar.gz", nil
	case "linux/arm64":
		return "dobase-aarch64-unknown-linux-musl.tar.gz", nil
	case "windows/amd64":
		return "dobase-x86_64-pc-windows-msvc.zip", nil
	default:
		return "", api.Failf("There is no build for %s %s. Download one from %s.", goos, goarch, cliReleases)
	}
}

// latestCLIRelease finds the tag that /latest redirects to.
func latestCLIRelease() (string, error) {
	client := http.Client{
		Timeout:       30 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	response, err := client.Get(cliReleases + "/latest")
	if err != nil {
		return "", api.Failf("Could not reach %s: %v", cliReleases, err)
	}
	response.Body.Close()
	location := response.Header.Get("Location")
	tag := ""
	if idx := strings.LastIndex(location, "/"); idx >= 0 {
		tag = strings.TrimSpace(location[idx+1:])
	}
	if tag == "" || tag == "latest" {
		return "", api.Failf("Could not tell the newest release from %s/latest (%s).", cliReleases, response.Status)
	}
	return tag, nil
}

// cliBinaryPath returns the path to this dobase executable, or "" if unknown.
func cliBinaryPath() string {
	exe, err := currentExecutable()
	if err != nil {
		return ""
	}
	return exe
}

func resolveExecutable() (string, error) {
	exe, err := currentExecutable()
	if err != nil {
		return "", err
	}
	if resolved, err := filepath.EvalSymlinks(exe); err == nil {
		exe = resolved
	}
	return exe, nil
}

// isUpToDate says whether current is already at or newer than latest.
// Development builds ("dev") never count as up to date.
func isUpToDate(current, latest string) bool {
	c := strings.TrimPrefix(strings.TrimSpace(current), "v")
	l := strings.TrimPrefix(strings.TrimSpace(latest), "v")
	if c == "" || c == "dev" || l == "" {
		return false
	}
	if c == l {
		return true
	}
	_, okHave := parseCalVer(c)
	_, okWant := parseCalVer(l)
	if !okHave || !okWant {
		return false
	}
	return !VersionOlder(c, l)
}

// checkWritableDir verifies that a new binary can be written into dir.
func checkWritableDir(dir string) error {
	tmp, err := os.CreateTemp(dir, ".dobase-check-*")
	if err != nil {
		return api.Failf("Cannot write to %s (%v). Update dobase manually or reinstall it in a writable directory.", dir, err)
	}
	name := tmp.Name()
	tmp.Close()
	os.Remove(name)
	return nil
}

func pendingAppUpdatePath(data string) string {
	return filepath.Join(data, "pending-app-update.json")
}

func updateFailurePath(data string) string {
	return filepath.Join(data, "update-failed.json")
}

func writePendingAppUpdate(data, version string) error {
	if err := os.MkdirAll(data, 0o700); err != nil {
		return err
	}
	body := api.Object("version", version, "at", nowFunc().UTC().Format(time.RFC3339)).Pretty() + "\n"
	return os.WriteFile(pendingAppUpdatePath(data), []byte(body), 0o600)
}

func clearPendingAppUpdate(data string) {
	_ = os.Remove(pendingAppUpdatePath(data))
}

func recordUpdateFailure(data string, err error) {
	if err == nil || data == "" {
		return
	}
	_ = os.MkdirAll(data, 0o700)
	logPath := os.Getenv("DOBASE_UPDATE_LOG")
	if logPath == "" {
		logPath = filepath.Join(data, "update.log")
	}
	body := api.Object("error", Clean(err.Error()), "log", logPath, "at", nowFunc().UTC().Format(time.RFC3339)).Pretty() + "\n"
	_ = os.WriteFile(updateFailurePath(data), []byte(body), 0o600)
}

func clearUpdateFailure(data string) {
	_ = os.Remove(updateFailurePath(data))
}

// CheckUpdate verifies that the current binary's directory is writable and
// checks the latest release tag without downloading anything.
func CheckUpdate() (UpdateResult, error) {
	if _, err := cliArchiveName(); err != nil {
		return UpdateResult{}, err
	}
	exe, err := resolveExecutable()
	if err != nil {
		return UpdateResult{}, api.Failf("Could not find the dobase binary to replace: %v", err)
	}
	if err := checkWritableDir(filepath.Dir(exe)); err != nil {
		return UpdateResult{}, err
	}
	tag, err := latestCLIRelease()
	if err != nil {
		return UpdateResult{}, err
	}
	return UpdateResult{
		Version:        tag,
		CurrentVersion: Version,
		Path:           exe,
		UpToDate:       isUpToDate(Version, tag),
		CheckOnly:      true,
	}, nil
}

// UpdateCLI downloads the latest dobase release for this system, checks its
// SHA-256 checksum, replaces the current binary atomically, and refreshes the
// desktop app if one is installed.
func UpdateCLI(tell func(string)) (UpdateResult, error) {
	fromApp := os.Getenv("DOBASE_APP_UPDATE") != ""
	appOnly := fromApp && os.Getenv("DOBASE_APP_ONLY") != ""
	app, hasApp := AnyInstalledApp()
	fail := func(res UpdateResult, err error) (UpdateResult, error) {
		if fromApp && hasApp && err != nil {
			recordUpdateFailure(app.Data, err)
		}
		return res, err
	}

	exe, err := resolveExecutable()
	if err != nil {
		return fail(UpdateResult{}, api.Failf("Could not find the dobase binary to replace: %v", err))
	}

	result := UpdateResult{Version: Version, CurrentVersion: Version, Path: exe}

	if !appOnly {
		archiveName, err := cliArchiveName()
		if err != nil {
			return fail(result, err)
		}
		tag, err := latestCLIRelease()
		if err != nil {
			return fail(result, err)
		}
		if isUpToDate(Version, tag) {
			if !fromApp {
				result.UpToDate = true
				return result, nil
			}
			result.Version = Version
		} else {
			if err := checkWritableDir(filepath.Dir(exe)); err != nil {
				return fail(result, err)
			}
			base := cliReleases + "/download/" + tag + "/"
			checksumBytes, _, err := fetch(base + archiveName + ".sha256")
			if err != nil {
				return fail(result, err)
			}
			fields := strings.Fields(string(checksumBytes))
			if len(fields) == 0 {
				return fail(result, api.Failf("Could not read the checksum for %s.", archiveName))
			}
			expected := strings.ToLower(fields[0])

			tell(fmt.Sprintf("Downloading dobase %s…", tag))
			archiveFile, err := downloadAndVerify(base+archiveName, expected)
			if err != nil {
				return fail(result, err)
			}
			defer os.Remove(archiveFile)

			if err := replaceBinaryFromArchive(archiveFile, archiveName, exe); err != nil {
				return fail(result, err)
			}
			result.Version = tag
		}
	}

	if hasApp {
		if fromApp {
			if !waitForAppExit(app.Data) {
				return fail(result, api.Failf("%s is still open; update did not continue.", app.Name))
			}
			tell(fmt.Sprintf("Updating %s…", app.Name))
			if err := reinstallApp(exe, app.Server, false); err != nil {
				return fail(result, api.Failf("Updated dobase to %s, but could not update %s: %v", result.Version, app.Name, err))
			}
			clearUpdateFailure(app.Data)
			clearPendingAppUpdate(app.Data)
			result.AppUpdated = true
			result.AppServer = app.Server
			result.AppName = app.Name
		} else if appRunning(app.Data) {
			_ = writePendingAppUpdate(app.Data, result.Version)
			result.AppDeferred = true
			result.AppServer = app.Server
			result.AppName = app.Name
		} else {
			tell(fmt.Sprintf("Updating %s…", app.Name))
			if err := reinstallApp(exe, app.Server, true); err != nil {
				return result, api.Failf("Updated dobase to %s, but could not update %s: %v", result.Version, app.Name, err)
			}
			clearPendingAppUpdate(app.Data)
			result.AppUpdated = true
			result.AppServer = app.Server
			result.AppName = app.Name
		}
	}
	return result, nil
}

func waitForAppExit(data string) bool {
	deadline := time.Now().Add(waitAppExitTimeout)
	for appRunning(data) {
		if !time.Now().Before(deadline) {
			return false
		}
		time.Sleep(150 * time.Millisecond)
	}
	return true
}

func downloadAndVerify(address, expected string) (string, error) {
	client := http.Client{Timeout: 2 * time.Minute}
	response, err := client.Get(address)
	if err != nil {
		return "", api.Failf("Could not reach %s: %v", address, err)
	}
	defer response.Body.Close()
	if response.StatusCode >= 400 {
		return "", api.Failf("Could not download %s (%s).", address, response.Status)
	}
	tmp, err := os.CreateTemp("", "dobase-release-*")
	if err != nil {
		return "", api.PathError("temp file", err)
	}
	sum := sha256.New()
	_, err = io.Copy(io.MultiWriter(tmp, sum), io.LimitReader(response.Body, 256<<20))
	if closed := tmp.Close(); err == nil {
		err = closed
	}
	if err != nil {
		os.Remove(tmp.Name())
		return "", api.Failf("Could not download %s: %v", address, err)
	}
	if actual := hex.EncodeToString(sum.Sum(nil)); actual != expected {
		os.Remove(tmp.Name())
		return "", api.Failf("The download doesn't match its checksum. Try again later.")
	}
	return tmp.Name(), nil
}

func replaceBinaryFromArchive(archivePath, archiveName, target string) error {
	dir := filepath.Dir(target)
	tmp, err := os.CreateTemp(dir, ".dobase-update-*")
	if err != nil {
		return api.PathError(target, err)
	}
	tmpPath := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			os.Remove(tmpPath)
		}
	}()

	binaryName := "dobase"
	if goos == "windows" {
		binaryName = "dobase.exe"
	}
	if strings.HasSuffix(archiveName, ".zip") {
		err = extractFromZip(archivePath, binaryName, tmp)
	} else {
		err = extractFromTarGz(archivePath, binaryName, tmp)
	}
	if closed := tmp.Close(); err == nil {
		err = closed
	}
	if err != nil {
		return err
	}
	if err := os.Chmod(tmpPath, 0o755); err != nil {
		return api.PathError(tmpPath, err)
	}
	if err := replaceBinary(tmpPath, target, goos == "windows"); err != nil {
		return err
	}
	cleanup = false
	return nil
}

// replaceBinary puts tmpPath in place of target. On Windows a running binary
// cannot be overwritten directly, so target is renamed to target.old first
// (discarding any older .old if possible) before moving tmpPath into place.
func replaceBinary(tmpPath, target string, isWindows bool) error {
	if !isWindows {
		if err := os.Rename(tmpPath, target); err != nil {
			return api.PathError(target, err)
		}
		return nil
	}
	oldPath := target + ".old"
	_ = os.Remove(oldPath)
	movedOld := false
	if err := os.Rename(target, oldPath); err == nil {
		movedOld = true
	} else if !os.IsNotExist(err) {
		return api.PathError(target, err)
	}
	if err := os.Rename(tmpPath, target); err != nil {
		if movedOld {
			_ = os.Rename(oldPath, target)
		}
		return api.PathError(target, err)
	}
	return nil
}

func extractFromTarGz(archivePath, binaryName string, dst io.Writer) error {
	file, err := os.Open(archivePath)
	if err != nil {
		return api.PathError(archivePath, err)
	}
	defer file.Close()
	gz, err := gzip.NewReader(file)
	if err != nil {
		return api.Failf("Could not unpack %s: %v", archivePath, err)
	}
	defer gz.Close()
	reader := tar.NewReader(gz)
	for {
		header, err := reader.Next()
		if err == io.EOF {
			return api.Failf("The release archive has no %s binary.", binaryName)
		}
		if err != nil {
			return api.Failf("Could not read release archive: %v", err)
		}
		if header.Typeflag == tar.TypeReg && filepath.Base(header.Name) == binaryName {
			_, err := io.Copy(dst, io.LimitReader(reader, 256<<20))
			return err
		}
	}
}

func extractFromZip(archivePath, binaryName string, dst io.Writer) error {
	reader, err := zip.OpenReader(archivePath)
	if err != nil {
		return api.Failf("Could not unpack %s: %v", archivePath, err)
	}
	defer reader.Close()
	for _, entry := range reader.File {
		if !entry.Mode().IsDir() && filepath.Base(entry.Name) == binaryName {
			src, err := entry.Open()
			if err != nil {
				return err
			}
			defer src.Close()
			_, err = io.Copy(dst, io.LimitReader(src, 256<<20))
			return err
		}
	}
	return api.Failf("The release archive has no %s binary.", binaryName)
}
