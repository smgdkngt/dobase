package command

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/smgdkngt/dobase/cli/internal/api"
)

func tarGzOf(t *testing.T, name, contents string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o755, Size: int64(len(contents))}); err != nil {
		t.Fatal(err)
	}
	if _, err := tw.Write([]byte(contents)); err != nil {
		t.Fatal(err)
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func fakeCLIReleases(t *testing.T, tag, archiveName string, archive []byte, badChecksum bool) *httptest.Server {
	t.Helper()
	sum := sha256.Sum256(archive)
	checksum := hex.EncodeToString(sum[:])
	if badChecksum {
		checksum = strings.Repeat("0", 64)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/latest":
			http.Redirect(w, r, "/tag/"+tag, http.StatusFound)
		case "/download/" + tag + "/" + archiveName + ".sha256":
			w.Write([]byte(checksum + "  " + archiveName + "\n"))
		case "/download/" + tag + "/" + archiveName:
			w.Write(archive)
		default:
			http.NotFound(w, r)
		}
	}))
	oldReleases := cliReleases
	cliReleases = server.URL
	t.Cleanup(func() {
		server.Close()
		cliReleases = oldReleases
	})
	return server
}

func TestVersionOlderComparesCalVerAndIgnoresDev(t *testing.T) {
	for _, tc := range []struct {
		have, want string
		older      bool
	}{
		{"2026.09.24", "2026.12.09", true},
		{"2026.12.08", "2026.12.09", true},
		{"2026.12.09", "2026.12.09", false},
		{"2026.12.10", "2026.12.09", false},
		{"2026.12.09", "2026.12.09.1", true},
		{"2026.12.09.1", "2026.12.09", false},
		{"dev", "2026.12.09", false},
		{"pr-build", "2026.12.09", false},
		{"", "2026.12.09", false},
		{"2026.09.24", "", false},
	} {
		if got := VersionOlder(tc.have, tc.want); got != tc.older {
			t.Errorf("VersionOlder(%q, %q) = %v, want %v", tc.have, tc.want, got, tc.older)
		}
	}
}

func TestStartUpdateCheckNotifiesAtMostOncePerDay(t *testing.T) {
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	hits := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/manifest" {
			hits++
			w.Write([]byte(`{"name":"Dobase","dobase_clients":{"cli":"2026.12.09","electron":44}}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()

	now := time.Date(2026, 12, 10, 8, 0, 0, 0, time.UTC)
	oldNow := nowFunc
	nowFunc = func() time.Time { return now }
	t.Cleanup(func() { nowFunc = oldNow })

	// Never checks for dev builds
	if ch := StartUpdateCheck(server.URL, "dev"); ch != nil {
		t.Fatal("dev build should not start an update check")
	}
	if hits != 0 {
		t.Fatalf("dev build hit server %d times", hits)
	}

	// First check on an older release notifies
	ch := StartUpdateCheck(server.URL, "2026.09.24")
	if ch == nil {
		t.Fatal("expected update check channel")
	}
	msg := <-ch
	if !strings.Contains(msg, "2026.12.09") || !strings.Contains(msg, "dobase update") {
		t.Fatalf("unexpected notice: %q", msg)
	}
	if hits != 1 {
		t.Fatalf("expected 1 manifest fetch, got %d", hits)
	}

	// A second call within 24 hours does nothing
	now = now.Add(23 * time.Hour)
	if ch := StartUpdateCheck(server.URL, "2026.09.24"); ch != nil {
		t.Fatal("should not check again within 24 hours")
	}
	if hits != 1 {
		t.Fatalf("expected still 1 manifest fetch, got %d", hits)
	}

	// After 24 hours it checks again; an up-to-date CLI stays quiet
	now = now.Add(2 * time.Hour)
	ch = StartUpdateCheck(server.URL, "2026.12.09")
	if ch == nil {
		t.Fatal("expected check after 24 hours")
	}
	if msg := <-ch; msg != "" {
		t.Fatalf("up-to-date CLI should not warn, got %q", msg)
	}
	if hits != 2 {
		t.Fatalf("expected 2 manifest fetches, got %d", hits)
	}
}

func TestUpdateCLIDownloadsVerifiesAndReplacesBinaryAtomically(t *testing.T) {
	fakeSystem(t, "linux")
	oldArch, oldExe := goarch, currentExecutable
	t.Cleanup(func() { goarch, currentExecutable = oldArch, oldExe })
	goarch = "amd64"

	binDir := t.TempDir()
	target := filepath.Join(binDir, "dobase")
	if err := os.WriteFile(target, []byte("old-binary"), 0o755); err != nil {
		t.Fatal(err)
	}
	currentExecutable = func() (string, error) { return target, nil }

	archive := tarGzOf(t, "dobase", "#!/bin/sh\necho new-binary\n")
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, false)

	var told []string
	res, err := UpdateCLI(UpdateOptions{}, func(s string) { told = append(told, s) })
	if err != nil {
		t.Fatal(err)
	}
	if res.Version != "2026.12.10" || res.Path != target || res.AppUpdated {
		t.Fatalf("unexpected result: %+v", res)
	}
	if got := read(t, target); got != "#!/bin/sh\necho new-binary\n" {
		t.Fatalf("binary contents: %q", got)
	}
	if info, err := os.Stat(target); err != nil || info.Mode().Perm()&0o100 == 0 {
		t.Fatalf("binary not executable: %v", err)
	}
	if leftovers, _ := filepath.Glob(filepath.Join(binDir, ".dobase-update-*")); len(leftovers) != 0 {
		t.Fatalf("temp files left behind: %q", leftovers)
	}
}

func TestUpdateCLIRejectsBadChecksumWithoutTouchingBinary(t *testing.T) {
	fakeSystem(t, "linux")
	oldArch, oldExe := goarch, currentExecutable
	t.Cleanup(func() { goarch, currentExecutable = oldArch, oldExe })
	goarch = "amd64"

	target := filepath.Join(t.TempDir(), "dobase")
	os.WriteFile(target, []byte("keep-me"), 0o755)
	currentExecutable = func() (string, error) { return target, nil }

	archive := tarGzOf(t, "dobase", "corrupted")
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, true)

	if _, err := UpdateCLI(UpdateOptions{}, quiet); err == nil || !strings.Contains(err.Error(), "checksum") {
		t.Fatalf("expected checksum error, got %v", err)
	}
	if got := read(t, target); got != "keep-me" {
		t.Fatalf("binary was modified on checksum mismatch: %q", got)
	}
}

func TestUpdateCLIReinstallsInstalledDesktopAppWithNewBinary(t *testing.T) {
	fakeSystem(t, "linux")
	oldArch, oldExe := goarch, currentExecutable
	t.Cleanup(func() { goarch, currentExecutable = oldArch, oldExe })
	goarch = "amd64"

	// Record an installed desktop app for a server
	home, _ := homeDir()
	server := "https://workspace.dobase.test"
	app := App{
		Server:  server,
		Name:    "Our Tools",
		Path:    filepath.Join(home, ".local", "share", "applications", "dobase.desktop"),
		Program: "/usr/bin/electron",
		Code:    filepath.Join(home, ".local", "share", "dobase", "shell"),
		Data:    filepath.Join(home, ".local", "share", "dobase", "data"),
	}
	os.MkdirAll(filepath.Join(home, ".local", "share", "dobase"), 0o755)
	if err := app.save(); err != nil {
		t.Fatal(err)
	}

	// The downloaded binary logs its arguments, DOBASE_URL, and any other DOBASE_* vars
	binDir := t.TempDir()
	target := filepath.Join(binDir, "dobase")
	logFile := filepath.Join(binDir, "reinstall.log")
	os.WriteFile(target, []byte("old-binary"), 0o755)
	currentExecutable = func() (string, error) { return target, nil }

	t.Setenv("DOBASE_TOKEN", "should-not-leak")
	t.Setenv("DOBASE_APP", "/Applications/Other.app")
	t.Setenv("DOBASE_EXTRA", "leak")

	newBinary := "#!/bin/sh\necho \"$DOBASE_URL|$DOBASE_TOKEN|$DOBASE_APP|$DOBASE_EXTRA|$*\" > " + logFile + "\n"
	archive := tarGzOf(t, "dobase", newBinary)
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, false)

	res, err := UpdateCLI(UpdateOptions{}, quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.AppUpdated || res.AppServer != server || res.AppName != "Our Tools" {
		t.Fatalf("unexpected result: %+v", res)
	}
	if got := strings.TrimSpace(read(t, logFile)); got != server+"||||app install --no-open" {
		t.Fatalf("new binary invoked with %q, want %q", got, server+"||||app install --no-open")
	}
}

func TestStartUpdateCheckThrottlesFailedAttemptsForOneHour(t *testing.T) {
	stateDir := t.TempDir()
	t.Setenv("XDG_STATE_HOME", stateDir)
	stampFile := filepath.Join(stateDir, "dobase", "update-check.json")

	fail := true
	hits := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/manifest" {
			hits++
			if fail {
				http.Error(w, "down", http.StatusServiceUnavailable)
				return
			}
			w.Write([]byte(`{"name":"Dobase","dobase_clients":{"cli":"2026.12.09","electron":44}}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()

	now := time.Date(2026, 12, 10, 8, 0, 0, 0, time.UTC)
	oldNow := nowFunc
	nowFunc = func() time.Time { return now }
	t.Cleanup(func() { nowFunc = oldNow })

	// First check fails -> attempted_at IS written before fetching, checked_at is NOT
	ch := StartUpdateCheck(server.URL, "2026.09.24")
	if ch == nil {
		t.Fatal("expected check channel")
	}
	if msg := <-ch; msg != "" {
		t.Fatalf("failed fetch should stay quiet, got %q", msg)
	}
	stamp := api.MustParse(read(t, stampFile))
	if stamp.Get("attempted_at").S() == "" || stamp.Get("checked_at").S() != "" {
		t.Fatalf("expected attempted_at only after failed fetch, got %s", stamp.JSON())
	}

	// Within one hour, subsequent commands skip immediately without hitting the server
	now = now.Add(59 * time.Minute)
	if ch := StartUpdateCheck(server.URL, "2026.09.24"); ch != nil {
		t.Fatal("should not retry failed check within 1 hour")
	}
	if hits != 1 {
		t.Fatalf("expected still 1 manifest hit within 1 hour, got %d", hits)
	}

	// After 1 hour it tries again and succeeds -> checked_at IS written
	now = now.Add(time.Minute)
	fail = false
	ch = StartUpdateCheck(server.URL, "2026.09.24")
	if ch == nil {
		t.Fatal("expected retry after 1 hour")
	}
	if msg := <-ch; !strings.Contains(msg, "2026.12.09") {
		t.Fatalf("expected update notice, got %q", msg)
	}
	stamp = api.MustParse(read(t, stampFile))
	if stamp.Get("checked_at").S() == "" {
		t.Fatalf("expected checked_at after successful fetch, got %s", stamp.JSON())
	}

	// Subsequent check within 24h is throttled
	now = now.Add(23 * time.Hour)
	if ch := StartUpdateCheck(server.URL, "2026.09.24"); ch != nil {
		t.Fatal("expected throttled check within 24h after success")
	}
	if hits != 2 {
		t.Fatalf("expected 2 manifest hits, got %d", hits)
	}
}

func TestCheckUpdateOnlyChecksWritabilityWhenNewerCLIAvailable(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root bypasses directory permissions")
	}
	fakeSystem(t, "linux")
	oldArch, oldExe, oldVer := goarch, currentExecutable, Version
	t.Cleanup(func() { goarch, currentExecutable, Version = oldArch, oldExe, oldVer })
	goarch = "amd64"

	roDir := t.TempDir()
	target := filepath.Join(roDir, "dobase")
	if err := os.WriteFile(target, []byte("old"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(roDir, 0o555); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(roDir, 0o755) })
	currentExecutable = func() (string, error) { return target, nil }

	downloads := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/latest" {
			http.Redirect(w, r, "/tag/2026.12.10", http.StatusFound)
			return
		}
		downloads++
		http.NotFound(w, r)
	}))
	oldReleases := cliReleases
	cliReleases = server.URL
	t.Cleanup(func() {
		server.Close()
		cliReleases = oldReleases
	})

	// When CLI is already up to date, a read-only CLI directory does NOT fail --check
	Version = "2026.12.10"
	res, err := CheckUpdate()
	if err != nil {
		t.Fatalf("up-to-date --check failed on read-only dir: %v", err)
	}
	if !res.CheckOnly || !res.UpToDate || res.Version != "2026.12.10" || downloads != 0 {
		t.Fatalf("unexpected up-to-date check result: %+v (downloads=%d)", res, downloads)
	}

	// When a newer CLI is available, a read-only CLI directory fails clearly
	Version = "2026.12.01"
	if _, err := CheckUpdate(); err == nil || !strings.Contains(err.Error(), "Cannot write to "+roDir) {
		t.Fatalf("expected clear non-writable error, got %v", err)
	}
	if downloads != 0 {
		t.Fatalf("expected no downloads during --check, got %d", downloads)
	}

	// Making the directory writable lets --check succeed without downloading
	if err := os.Chmod(roDir, 0o755); err != nil {
		t.Fatal(err)
	}
	res, err = CheckUpdate()
	if err != nil {
		t.Fatal(err)
	}
	if !res.CheckOnly || res.UpToDate || res.Version != "2026.12.10" || downloads != 0 {
		t.Fatalf("unexpected check result: %+v (downloads=%d)", res, downloads)
	}
}

func TestUpdateCLIShortCircuitsWhenAlreadyUpToDate(t *testing.T) {
	fakeSystem(t, "linux")
	oldArch, oldExe, oldVer, oldReinstall := goarch, currentExecutable, Version, reinstallApp
	t.Cleanup(func() { goarch, currentExecutable, Version, reinstallApp = oldArch, oldExe, oldVer, oldReinstall })
	goarch, Version = "amd64", "2026.12.10"

	target := filepath.Join(t.TempDir(), "dobase")
	os.WriteFile(target, []byte("current-binary"), 0o755)
	currentExecutable = func() (string, error) { return target, nil }

	// Install an app record to prove it is NOT reinstalled when already up to date
	home, _ := homeDir()
	app := App{
		Server:  "https://workspace.dobase.test",
		Name:    "Our Tools",
		Path:    filepath.Join(home, ".local", "share", "applications", "dobase.desktop"),
		Program: "/usr/bin/electron",
		Code:    filepath.Join(home, ".local", "share", "dobase", "shell"),
		Data:    filepath.Join(home, ".local", "share", "dobase", "data"),
	}
	os.MkdirAll(filepath.Join(home, ".local", "share", "dobase"), 0o755)
	app.save()

	reinstalled := false
	reinstallApp = func(string, string, bool) error {
		reinstalled = true
		return nil
	}

	downloads := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/latest" {
			http.Redirect(w, r, "/tag/2026.12.10", http.StatusFound)
			return
		}
		downloads++
		http.NotFound(w, r)
	}))
	oldReleases := cliReleases
	cliReleases = server.URL
	t.Cleanup(func() {
		server.Close()
		cliReleases = oldReleases
	})

	res, err := UpdateCLI(UpdateOptions{}, quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.UpToDate || res.Version != "2026.12.10" || res.AppUpdated || reinstalled || downloads != 0 {
		t.Fatalf("expected clean up-to-date no-op: res=%+v reinstalled=%v downloads=%d", res, reinstalled, downloads)
	}
	if got := read(t, target); got != "current-binary" {
		t.Fatalf("binary was touched: %q", got)
	}
}

func TestUpdateCLIDefersOpenAppInTerminalAndReopensAppOnFromAppFailures(t *testing.T) {
	started := fakeSystem(t, "linux", "/usr/bin/electron")
	oldArch, oldExe, oldVer, oldReinstall, oldTimeout := goarch, currentExecutable, Version, reinstallApp, waitAppExitTimeout
	t.Cleanup(func() {
		goarch, currentExecutable, Version, reinstallApp, waitAppExitTimeout = oldArch, oldExe, oldVer, oldReinstall, oldTimeout
	})
	goarch, Version = "amd64", "2026.12.01"

	home, _ := homeDir()
	server := "https://workspace.dobase.test"
	app := App{
		Server:  server,
		Name:    "Our Tools",
		Path:    filepath.Join(home, ".local", "share", "applications", "dobase.desktop"),
		Program: "/usr/bin/electron",
		Code:    filepath.Join(home, ".local", "share", "dobase", "shell"),
		Data:    filepath.Join(home, ".local", "share", "dobase", "data"),
	}
	os.MkdirAll(app.Data, 0o755)
	app.save()

	target := filepath.Join(t.TempDir(), "dobase")
	os.WriteFile(target, []byte("old"), 0o755)
	currentExecutable = func() (string, error) { return target, nil }

	archive := tarGzOf(t, "dobase", "new-binary")
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, false)

	// 1. Terminal update while app is open: updates CLI, defers app without writing any marker, exits cleanly
	appRunning = func(data string) bool { return data == app.Data }
	reinstallCalled := false
	reinstallApp = func(string, string, bool) error {
		reinstallCalled = true
		return nil
	}
	res, err := UpdateCLI(UpdateOptions{}, quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.AppDeferred || res.AppUpdated || reinstallCalled {
		t.Fatalf("expected deferred app update: res=%+v reinstallCalled=%v", res, reinstallCalled)
	}
	if got := read(t, target); got != "new-binary" {
		t.Fatalf("CLI binary not updated: %q", got)
	}
	if _, err := os.Stat(filepath.Join(app.Data, "pending-app-update.json")); !os.IsNotExist(err) {
		t.Fatalf("pending-app-update.json should not be created")
	}

	logPath := filepath.Join(app.Data, "update.log")
	fromAppOpts := UpdateOptions{
		FromApp: true,
		AppData: app.Data,
		AppLog:  logPath,
		AppPath: app.Program,
		AppCode: app.Code,
	}

	// 2. App-initiated update failing checksum: records failure + log and reopens app via Show
	appRunning = func(string) bool { return false }
	*started = nil
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, true)
	if _, err := UpdateCLI(fromAppOpts, quiet); err == nil || !strings.Contains(err.Error(), "checksum") {
		t.Fatalf("expected checksum error, got %v", err)
	}
	if len(*started) != 1 || (*started)[0] != "/usr/bin/electron "+app.Code {
		t.Fatalf("expected app to reopen after checksum failure, started=%q", *started)
	}
	failure := api.MustParse(read(t, updateFailurePath(app.Data)))
	if !strings.Contains(failure.Get("error").S(), "checksum") || failure.Get("log").S() != logPath {
		t.Fatalf("unexpected update-failed.json after checksum failure: %s", failure.JSON())
	}

	// 3. App-initiated update where app stays open past timeout: does NOT reinstallApp, records failure, reopens app
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, false)
	waitAppExitTimeout = 50 * time.Millisecond
	appRunning = func(data string) bool { return data == app.Data }
	*started = nil
	if _, err := UpdateCLI(fromAppOpts, quiet); err == nil || !strings.Contains(err.Error(), "still open") {
		t.Fatalf("expected still-open error, got %v", err)
	}
	if reinstallCalled {
		t.Fatal("reinstallApp must not run when the app stays open")
	}
	if len(*started) != 1 || (*started)[0] != "/usr/bin/electron "+app.Code {
		t.Fatalf("expected app to reopen after wait timeout, started=%q", *started)
	}
	failure = api.MustParse(read(t, updateFailurePath(app.Data)))
	if !strings.Contains(failure.Get("error").S(), "still open") || failure.Get("log").S() != logPath {
		t.Fatalf("unexpected update-failed.json: %s", failure.JSON())
	}

	// 4. App-initiated update where reinstallApp fails: records failure and reopens app
	appRunning = func(string) bool { return false }
	reinstallApp = func(string, string, bool) error {
		return api.Failf("app install boom")
	}
	*started = nil
	if _, err := UpdateCLI(fromAppOpts, quiet); err == nil || !strings.Contains(err.Error(), "app install boom") {
		t.Fatalf("expected reinstall failure, got %v", err)
	}
	if len(*started) != 1 || (*started)[0] != "/usr/bin/electron "+app.Code {
		t.Fatalf("expected app to reopen after reinstall failure, started=%q", *started)
	}

	// 5. App-initiated update succeeding: calls reinstallApp with noOpen=false and clears update-failed.json
	gotNoOpen := true
	reinstallApp = func(exe, srv string, noOpen bool) error {
		gotNoOpen = noOpen
		return nil
	}
	*started = nil
	res, err = UpdateCLI(fromAppOpts, quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.AppUpdated || gotNoOpen {
		t.Fatalf("expected app update with noOpen=false: res=%+v noOpen=%v", res, gotNoOpen)
	}
	if len(*started) != 0 {
		t.Fatalf("successful update should not call fallback Show, started=%q", *started)
	}
	if _, err := os.Stat(updateFailurePath(app.Data)); !os.IsNotExist(err) {
		t.Fatalf("update-failed.json was not cleared on success")
	}
}

func TestUpdateCLIFromAppMissingRecordLogsAndReopensViaExplicitPaths(t *testing.T) {
	// Different XDG_DATA_HOME so AnyInstalledApp() finds nothing
	started := fakeSystem(t, "linux", "/usr/bin/electron")
	t.Setenv("XDG_DATA_HOME", t.TempDir())
	oldArch, oldExe, oldVer := goarch, currentExecutable, Version
	t.Cleanup(func() { goarch, currentExecutable, Version = oldArch, oldExe, oldVer })
	goarch, Version = "amd64", "2026.12.10"

	target := filepath.Join(t.TempDir(), "dobase")
	os.WriteFile(target, []byte("current"), 0o755)
	currentExecutable = func() (string, error) { return target, nil }
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", tarGzOf(t, "dobase", "new"), false)

	// Linux: writes update-failed.json in AppData, writes error to AppLog, reopens execPath + code
	appData := filepath.Join(t.TempDir(), "app-data")
	appLog := filepath.Join(appData, "update.log")
	opts := UpdateOptions{
		FromApp: true,
		AppData: appData,
		AppLog:  appLog,
		AppPath: "/usr/bin/electron",
		AppCode: "/opt/dobase/shell",
	}
	if _, err := UpdateCLI(opts, quiet); err == nil || !strings.Contains(err.Error(), "Could not find the installed desktop app") {
		t.Fatalf("expected missing app error on linux, got %v", err)
	}
	if len(*started) != 1 || (*started)[0] != "/usr/bin/electron /opt/dobase/shell" {
		t.Fatalf("expected linux fallback reopen via execPath + code, started=%q", *started)
	}
	if gotLog := read(t, appLog); !strings.Contains(gotLog, "Could not find the installed desktop app") {
		t.Fatalf("expected error written to AppLog, got %q", gotLog)
	}
	failure := api.MustParse(read(t, updateFailurePath(appData)))
	if failure.Get("log").S() != appLog {
		t.Fatalf("expected failure log %q, got %s", appLog, failure.JSON())
	}

	// macOS: reopens .app bundle via `open -a`
	started = fakeSystem(t, "darwin", "open -a")
	t.Setenv("XDG_DATA_HOME", t.TempDir())
	goarch = "arm64"
	fakeCLIReleases(t, "2026.12.10", "dobase-aarch64-apple-darwin.tar.gz", tarGzOf(t, "dobase", "new"), false)

	macData := filepath.Join(t.TempDir(), "mac-data")
	macLog := filepath.Join(macData, "update.log")
	macBundle := "/Users/sem/Applications/Dobase.app"
	if _, err := UpdateCLI(UpdateOptions{
		FromApp: true,
		AppData: macData,
		AppLog:  macLog,
		AppPath: macBundle,
	}, quiet); err == nil {
		t.Fatal("expected missing app error on macOS")
	}
	if len(*started) != 1 || (*started)[0] != "open -a "+macBundle {
		t.Fatalf("expected macOS fallback reopen via open -a bundle, started=%q", *started)
	}
	if gotLog := read(t, macLog); !strings.Contains(gotLog, "Could not find the installed desktop app") {
		t.Fatalf("expected error written to mac AppLog, got %q", gotLog)
	}
}

func TestReplaceBinaryWindowsRenamesRunningExeToOld(t *testing.T) {
	dir := t.TempDir()
	target := filepath.Join(dir, "dobase.exe")
	oldExe := target + ".old"
	tmp := filepath.Join(dir, ".dobase-update-new")

	os.WriteFile(oldExe, []byte("v0-stale"), 0o755)
	os.WriteFile(target, []byte("v1-running"), 0o755)
	os.WriteFile(tmp, []byte("v2-new"), 0o755)

	if err := replaceBinary(tmp, target, true); err != nil {
		t.Fatal(err)
	}
	if got := read(t, target); got != "v2-new" {
		t.Fatalf("target = %q, want v2-new", got)
	}
	if got := read(t, oldExe); got != "v1-running" {
		t.Fatalf("target.old = %q, want v1-running", got)
	}
	if _, err := os.Stat(tmp); !os.IsNotExist(err) {
		t.Fatalf("temp file still exists: %v", err)
	}

	// If moving the new file into place fails, the original binary is restored
	if err := replaceBinary(filepath.Join(dir, "missing"), target, true); err == nil {
		t.Fatal("expected error when new binary is missing")
	}
	if got := read(t, target); got != "v2-new" {
		t.Fatalf("target was not restored on failure: %q", got)
	}

	// Also works end-to-end through replaceBinaryFromArchive with a Windows zip
	fakeSystem(t, "windows")
	zipPath := filepath.Join(dir, "dobase.zip")
	os.WriteFile(zipPath, zipOf(t, packed{name: "dobase.exe", contents: "v3-zip", runs: true}), 0o644)
	if err := replaceBinaryFromArchive(zipPath, "dobase-x86_64-pc-windows-msvc.zip", target); err != nil {
		t.Fatal(err)
	}
	if got := read(t, target); got != "v3-zip" {
		t.Fatalf("target from zip = %q, want v3-zip", got)
	}
	if got := read(t, oldExe); got != "v2-new" {
		t.Fatalf("target.old from zip = %q, want v2-new", got)
	}
}
