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
	res, err := UpdateCLI(func(s string) { told = append(told, s) })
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

	if _, err := UpdateCLI(quiet); err == nil || !strings.Contains(err.Error(), "checksum") {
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

	// The downloaded binary is a shell script that logs its arguments and DOBASE_URL
	binDir := t.TempDir()
	target := filepath.Join(binDir, "dobase")
	logFile := filepath.Join(binDir, "reinstall.log")
	os.WriteFile(target, []byte("old-binary"), 0o755)
	currentExecutable = func() (string, error) { return target, nil }

	newBinary := "#!/bin/sh\necho \"$DOBASE_URL|$*\" > " + logFile + "\n"
	archive := tarGzOf(t, "dobase", newBinary)
	fakeCLIReleases(t, "2026.12.10", "dobase-x86_64-unknown-linux-musl.tar.gz", archive, false)

	res, err := UpdateCLI(quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.AppUpdated || res.AppServer != server || res.AppName != "Our Tools" {
		t.Fatalf("unexpected result: %+v", res)
	}
	if got := strings.TrimSpace(read(t, logFile)); got != server+"|app install --no-open" {
		t.Fatalf("new binary invoked with %q, want %q", got, server+"|app install --no-open")
	}
}

func TestStartUpdateCheckWritesStampOnlyAfterManifestIsRead(t *testing.T) {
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

	// First check fails -> stamp must NOT be written
	ch := StartUpdateCheck(server.URL, "2026.09.24")
	if ch == nil {
		t.Fatal("expected check channel")
	}
	if msg := <-ch; msg != "" {
		t.Fatalf("failed fetch should stay quiet, got %q", msg)
	}
	if _, err := os.Stat(stampFile); !os.IsNotExist(err) {
		t.Fatalf("stamp was written despite failed manifest fetch: %v", err)
	}

	// Next check at the same timestamp tries again and succeeds -> stamp IS written
	fail = false
	ch = StartUpdateCheck(server.URL, "2026.09.24")
	if ch == nil {
		t.Fatal("expected retry after failed fetch")
	}
	if msg := <-ch; !strings.Contains(msg, "2026.12.09") {
		t.Fatalf("expected update notice, got %q", msg)
	}
	if _, err := os.Stat(stampFile); err != nil {
		t.Fatalf("stamp was not written after reading manifest: %v", err)
	}

	// Subsequent check within 24h is throttled
	if ch := StartUpdateCheck(server.URL, "2026.09.24"); ch != nil {
		t.Fatal("expected throttled check after stamp was written")
	}
	if hits != 2 {
		t.Fatalf("expected 2 manifest hits, got %d", hits)
	}
}

func TestCheckUpdateFailsClearlyOnNonWritableDirectory(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root bypasses directory permissions")
	}
	fakeSystem(t, "linux")
	oldArch, oldExe, oldVer := goarch, currentExecutable, Version
	t.Cleanup(func() { goarch, currentExecutable, Version = oldArch, oldExe, oldVer })
	goarch, Version = "amd64", "2026.12.01"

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
	res, err := CheckUpdate()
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

	res, err := UpdateCLI(quiet)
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

func TestUpdateCLIDefersOpenAppInTerminalAndHandlesAppUpdateFailures(t *testing.T) {
	fakeSystem(t, "linux")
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

	// 1. Terminal update while app is open: updates CLI, defers app, exits cleanly
	appRunning = func(data string) bool { return data == app.Data }
	reinstallCalled := false
	reinstallApp = func(string, string, bool) error {
		reinstallCalled = true
		return nil
	}
	res, err := UpdateCLI(quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.AppDeferred || res.AppUpdated || reinstallCalled {
		t.Fatalf("expected deferred app update: res=%+v reinstallCalled=%v", res, reinstallCalled)
	}
	if got := read(t, target); got != "new-binary" {
		t.Fatalf("CLI binary not updated: %q", got)
	}
	if _, err := os.Stat(pendingAppUpdatePath(app.Data)); err != nil {
		t.Fatalf("pending-app-update.json missing: %v", err)
	}

	// 2. App-initiated update where app stays open past timeout: does NOT proceed to reinstallApp
	waitAppExitTimeout = 50 * time.Millisecond
	t.Setenv("DOBASE_APP_UPDATE", "1")
	logPath := filepath.Join(app.Data, "update.log")
	t.Setenv("DOBASE_UPDATE_LOG", logPath)
	if _, err := UpdateCLI(quiet); err == nil || !strings.Contains(err.Error(), "still open") {
		t.Fatalf("expected still-open error, got %v", err)
	}
	if reinstallCalled {
		t.Fatal("reinstallApp must not run when the app stays open")
	}
	failure := api.MustParse(read(t, updateFailurePath(app.Data)))
	if !strings.Contains(failure.Get("error").S(), "still open") || failure.Get("log").S() != logPath {
		t.Fatalf("unexpected update-failed.json: %s", failure.JSON())
	}

	// 3. App-initiated update where app exits cleanly: calls reinstallApp with noOpen=false and clears markers
	appRunning = func(string) bool { return false }
	gotNoOpen := true
	reinstallApp = func(exe, srv string, noOpen bool) error {
		gotNoOpen = noOpen
		return nil
	}
	res, err = UpdateCLI(quiet)
	if err != nil {
		t.Fatal(err)
	}
	if !res.AppUpdated || gotNoOpen {
		t.Fatalf("expected app update with noOpen=false: res=%+v noOpen=%v", res, gotNoOpen)
	}
	if _, err := os.Stat(updateFailurePath(app.Data)); !os.IsNotExist(err) {
		t.Fatalf("update-failed.json was not cleared on success")
	}
	if _, err := os.Stat(pendingAppUpdatePath(app.Data)); !os.IsNotExist(err) {
		t.Fatalf("pending-app-update.json was not cleared on success")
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
