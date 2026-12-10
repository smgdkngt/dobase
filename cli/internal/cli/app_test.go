package cli

import (
	"bytes"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/smgdkngt/dobase/cli/internal/command"
	"github.com/smgdkngt/dobase/cli/internal/config"
)

func TestTheAppCommandsSayWhatIsMissing(t *testing.T) {
	t.Setenv("XDG_DATA_HOME", t.TempDir())
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")

	t.Setenv("DOBASE_URL", "")
	if err := invoke(ctx, "app install"); err == nil || !strings.Contains(err.Error(), "dobase login") {
		t.Errorf("without a server: %v", err)
	}

	t.Setenv("DOBASE_URL", "https://dobase.test/")
	for _, name := range []string{"app open", "app remove"} {
		if err := invoke(ctx, name); err == nil || !strings.Contains(err.Error(), "No app for https://dobase.test here") {
			t.Errorf("%s without an app: %v", name, err)
		}
	}
	if out.Len() > 0 {
		t.Errorf("out %q", out.String())
	}
}

func TestAppInstallEmptyElectronFlagResetsCustomElectron(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("uses fake system electron script on linux")
	}
	dataHome := t.TempDir()
	t.Setenv("XDG_DATA_HOME", dataHome)
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())

	binDir := t.TempDir()
	systemElectron := filepath.Join(binDir, "electron")
	customElectron := filepath.Join(binDir, "custom-electron")
	for _, p := range []string{systemElectron, customElectron} {
		if err := os.WriteFile(p, []byte("#!/bin/sh\necho v44.6.0\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", binDir+":"+os.Getenv("PATH"))

	var iconBuf bytes.Buffer
	if err := png.Encode(&iconBuf, image.NewRGBA(image.Rect(0, 0, 16, 16))); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/manifest.json":
			w.Write([]byte(`{"name":"Dobase","start_url":"/","icons":[{"src":"/icon.png","type":"image/png","sizes":"512x512"}]}`))
		case "/icon.png":
			w.Write(iconBuf.Bytes())
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	t.Setenv("DOBASE_URL", server.URL)

	// Install with custom --electron
	var out, errOut bytes.Buffer
	if status := Run([]string{"app", "install", "--no-open", "--electron", customElectron}, &out, &errOut); status != 0 {
		t.Fatalf("custom install failed (%d): %s %s", status, out.String(), errOut.String())
	}
	app, ok := command.InstalledApp(server.URL)
	if !ok || app.CustomElectron != customElectron || app.Program != customElectron {
		t.Fatalf("expected custom electron %q, got %+v", customElectron, app)
	}

	// Reset with explicit empty value `--electron ""`
	out.Reset()
	errOut.Reset()
	if status := Run([]string{"app", "install", "--no-open", "--electron", ""}, &out, &errOut); status != 0 {
		t.Fatalf("empty reset failed (%d): %s %s", status, out.String(), errOut.String())
	}
	app, ok = command.InstalledApp(server.URL)
	if !ok || app.CustomElectron != "" || app.Program != systemElectron {
		t.Fatalf("expected reset to system electron %q, got %+v", systemElectron, app)
	}
}
