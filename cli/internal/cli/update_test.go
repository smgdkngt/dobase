package cli

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCLIUpdateNoticeOnlyPrintsOnTerminalWithoutJSONOrDev(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/manifest" {
			w.Write([]byte(`{"name":"Dobase","dobase_clients":{"cli":"2026.12.09","electron":44}}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()

	oldVersion, oldTTY := Version, stderrIsTerminal
	t.Cleanup(func() {
		Version = oldVersion
		stderrIsTerminal = oldTTY
	})

	runWith := func(ver string, tty bool, args ...string) string {
		t.Setenv("DOBASE_URL", server.URL)
		t.Setenv("XDG_STATE_HOME", t.TempDir())
		t.Setenv("XDG_DATA_HOME", t.TempDir())
		t.Setenv("XDG_CONFIG_HOME", t.TempDir())
		Version = ver
		stderrIsTerminal = func(io.Writer) bool { return tty }
		var out, errOut bytes.Buffer
		Run(args, &out, &errOut)
		return errOut.String()
	}

	// Outdated release on a terminal prints the one-line update notice on stderr
	errText := runWith("2026.09.24", true, "logout")
	if !strings.Contains(errText, "dobase update") || !strings.Contains(errText, "2026.12.09") {
		t.Errorf("expected update notice on terminal stderr, got %q", errText)
	}
	if lines := strings.Count(strings.TrimSpace(errText), "\n"); lines != 0 {
		t.Errorf("expected a single line on stderr, got %q", errText)
	}

	// Non-terminal stderr stays quiet
	if got := runWith("2026.09.24", false, "logout"); strings.Contains(got, "dobase update") {
		t.Errorf("should not print notice when stderr is not a terminal: %q", got)
	}

	// --json stays quiet
	if got := runWith("2026.09.24", true, "logout", "--json"); strings.Contains(got, "dobase update") {
		t.Errorf("should not print notice with --json: %q", got)
	}

	// Version == "dev" stays quiet
	if got := runWith("dev", true, "logout"); strings.Contains(got, "dobase update") {
		t.Errorf("should not print notice for dev builds: %q", got)
	}
}

func TestUpdateAndAppInstallExposeNewFlagsInHelp(t *testing.T) {
	status, out, errOut := run("help", "update")
	if status != 0 || errOut != "" || !strings.Contains(out, "--check") || !strings.Contains(out, "--from-app") ||
		!strings.Contains(out, "--app-data") || !strings.Contains(out, "--app-log") || !strings.Contains(out, "--app-path") {
		t.Fatalf("help update: status=%d out=%q err=%q", status, out, errOut)
	}

	status, out, errOut = run("help", "app", "install")
	if status != 0 || errOut != "" || !strings.Contains(out, "--no-open") || !strings.Contains(out, "default") {
		t.Fatalf("help app install: status=%d out=%q err=%q", status, out, errOut)
	}
}
