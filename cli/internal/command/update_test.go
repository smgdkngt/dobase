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
	if got := strings.TrimSpace(read(t, logFile)); got != server+"|app install" {
		t.Fatalf("new binary invoked with %q, want %q", got, server+"|app install")
	}
}
