package commands

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
	"github.com/smgdkngt/dobase/cli/internal/config"
)

func TestLoginDeviceAgentDefault(t *testing.T) {
	origTerm := stdinIsTerminal
	origSleep := loginSleep
	stdinIsTerminal = func() bool { return true }
	loginSleep = func(time.Duration) {}
	t.Cleanup(func() {
		stdinIsTerminal = origTerm
		loginSleep = origSleep
	})

	runLogin := func(t *testing.T, claudeCode string, argv ...string) url.Values {
		t.Helper()
		t.Setenv("CLAUDECODE", claudeCode)

		var gotForm url.Values
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			switch r.URL.Path {
			case "/oauth/register":
				w.WriteHeader(http.StatusCreated)
				w.Write([]byte(`{"client_id":"cli-1"}`))
			case "/oauth/device_authorization":
				if err := r.ParseForm(); err != nil {
					t.Errorf("ParseForm: %v", err)
				}
				gotForm = r.PostForm
				w.Write([]byte(`{"device_code":"dev-1","user_code":"BCDF-GHJK","verification_uri":"https://dobase.test/oauth/device","verification_uri_complete":"https://dobase.test/oauth/device?user_code=BCDF-GHJK","expires_in":60,"interval":1}`))
			case "/oauth/token":
				w.Write([]byte(`{"error":"access_denied"}`))
			default:
				http.NotFound(w, r)
			}
		}))
		defer server.Close()

		var loginDef *Definition
		for _, def := range account() {
			if def.Name == "login" {
				loginDef = def
				break
			}
		}
		args, err := loginDef.Parse(append(argv, server.URL))
		if err != nil {
			t.Fatalf("Parse(%v): %v", argv, err)
		}
		ctx := NewCtx(&config.Config{}, &bytes.Buffer{}, false, "test")
		err = loginDef.Run(ctx, args)
		if err == nil || !strings.Contains(err.Error(), "denied") {
			t.Fatalf("Run(%v) = %v, want access_denied", argv, err)
		}
		return gotForm
	}

	if form := runLogin(t, ""); form.Get("agent") != "" {
		t.Errorf("plain login sent agent=%q, want empty", form.Get("agent"))
	}
	if form := runLogin(t, "", "--agent"); form.Get("agent") != "true" {
		t.Errorf("login --agent sent agent=%q, want true", form.Get("agent"))
	}
	if form := runLogin(t, "1"); form.Get("agent") != "true" {
		t.Errorf("CLAUDECODE=1 login sent agent=%q, want true", form.Get("agent"))
	}

	// --agent works even when stdin is not a terminal
	stdinIsTerminal = func() bool { return false }
	if form := runLogin(t, "", "--agent"); form.Get("agent") != "true" {
		t.Errorf("non-tty login --agent sent agent=%q, want true", form.Get("agent"))
	}

	// --token and --agent together are rejected
	var loginDef *Definition
	for _, def := range account() {
		if def.Name == "login" {
			loginDef = def
			break
		}
	}
	args, err := loginDef.Parse([]string{"--token", "--agent", "https://dobase.test"})
	if err != nil {
		t.Fatal(err)
	}
	ctx := NewCtx(&config.Config{}, &bytes.Buffer{}, false, "test")
	if err := loginDef.Run(ctx, args); api.KindOf(err) != api.Usage {
		t.Errorf("--token --agent: got %v, want Usage error", err)
	}
}
