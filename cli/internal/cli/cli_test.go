// Tests that need no server: the commands and their help, argument parsing,
// the input helpers commands rely on, and commands against a fake API.
package cli

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/smgdkngt/dobase/cli/internal/api"
	"github.com/smgdkngt/dobase/cli/internal/command"
	"github.com/smgdkngt/dobase/cli/internal/commands"
	"github.com/smgdkngt/dobase/cli/internal/config"
)

func run(args ...string) (int, string, string) {
	var out, errOut bytes.Buffer
	status := Run(args, &out, &errOut)
	return status, out.String(), errOut.String()
}

func TestHelpListsEveryCommand(t *testing.T) {
	status, out, _ := run("help")
	if status != 0 {
		t.Fatalf("status %d", status)
	}
	for _, definition := range commands.Definitions() {
		if !strings.Contains(out, "dobase "+definition.Name) {
			t.Errorf("help misses %s", definition.Name)
		}
	}
}

func TestNounHelpShowsFlags(t *testing.T) {
	status, out, _ := run("help", "chat")
	if status != 0 || !strings.Contains(out, "--reply-to ID") || !strings.Contains(out, "--attach PATH") {
		t.Fatalf("status %d, out %q", status, out)
	}
}

func TestCommandHelpShowsUsage(t *testing.T) {
	status, out, _ := run("chat", "post", "--help")
	if status != 0 || !strings.HasPrefix(out, "Usage: dobase chat post TOOL [TEXT]") {
		t.Fatalf("status %d, out %q", status, out)
	}
}

func TestUnknownCommandsExitWithAUsageError(t *testing.T) {
	status, out, err := run("frobnicate")
	if status != 2 || !strings.Contains(err, "Unknown command") || out != "" {
		t.Fatalf("status %d, out %q, err %q", status, out, err)
	}
	if lines := strings.Count(err, "\n"); lines > 4 {
		t.Fatalf("too many lines on unknown command (%d): %q", lines, err)
	}
}

func TestHelpPerCommandAndDidYouMean(t *testing.T) {
	status, out, errOut := run("help", "events")
	if status != 0 || errOut != "" || !strings.HasPrefix(out, "Usage: dobase events") || !strings.Contains(out, "--follow") || !strings.Contains(out, "--skip-own") {
		t.Fatalf("help events: status %d, out %q, err %q", status, out, errOut)
	}

	status, out, errOut = run("help", "card", "move")
	if status != 0 || errOut != "" || !strings.HasPrefix(out, "Usage: dobase card move TOOL/CARD [COLUMN]") || !strings.Contains(out, "--position N") {
		t.Fatalf("help card move: status %d, out %q, err %q", status, out, errOut)
	}

	status, out, errOut = run("help", "mail", "folder", "create")
	if status != 0 || errOut != "" || !strings.HasPrefix(out, "Usage: dobase mail folder create TOOL NAME") {
		t.Fatalf("help mail folder create: status %d, out %q, err %q", status, out, errOut)
	}

	status, out, errOut = run("help", "bogus")
	if status != 2 || out != "" || !strings.Contains(errOut, "Unknown command: dobase bogus") {
		t.Fatalf("help bogus: status %d, out %q, err %q", status, out, errOut)
	}

	for _, c := range []struct {
		argv []string
		want string
	}{
		{[]string{"evnts"}, "Did you mean `dobase events`?"},
		{[]string{"card", "mve"}, "Did you mean `dobase card move`?"},
		{[]string{"cards", "list"}, "Did you mean `dobase card list`?"},
		{[]string{"mail", "archve"}, "Did you mean `dobase mail archive`?"},
	} {
		status, out, errOut = run(c.argv...)
		if status != 2 || out != "" || !strings.Contains(errOut, c.want) {
			t.Errorf("%v: status %d, out %q, err %q (want %q)", c.argv, status, out, errOut, c.want)
		}
	}
}

func TestWrongArgumentsExitWithAUsageError(t *testing.T) {
	for _, c := range []struct {
		args   []string
		prefix string
	}{
		{[]string{"chat", "post"}, "Usage: dobase chat post TOOL [TEXT]"},
		{[]string{"chat", "post", "team", "hi", "--bogus"}, "invalid option: --bogus"},
		{[]string{"chat", "post", "team", "hi", "--reply-to"}, "missing argument: --reply-to"},
		{[]string{"chat", "post", "team", "hi", "--html=yes"}, "needless argument: --html=yes"},
	} {
		status, _, err := run(c.args...)
		if status != 2 || !strings.HasPrefix(err, c.prefix) {
			t.Errorf("%v: status %d, err %q", c.args, status, err)
		}
	}
}

func TestEveryCommandHasASummaryAndWellFormedArguments(t *testing.T) {
	nouns := map[string]bool{}
	for _, noun := range commands.Nouns() {
		nouns[noun.Name] = true
	}
	wellFormed := regexp.MustCompile(`^[A-Z/]+$`)
	for _, definition := range commands.Definitions() {
		if definition.Summary == "" {
			t.Errorf("%s has no summary", definition.Name)
		}
		for _, arg := range definition.Args {
			bare := strings.TrimSuffix(strings.TrimSuffix(strings.TrimPrefix(arg, "["), "]"), "...")
			if !wellFormed.MatchString(bare) {
				t.Errorf("%s has odd args: %s", definition.Name, arg)
			}
		}
		if noun := definition.Noun(); noun != "" && !nouns[noun] {
			t.Errorf("%s has no noun summary", definition.Name)
		}
	}
}

func TestTheSkillAndReadmesOnlyShowCommandsAndFlagsThatExist(t *testing.T) {
	definitions := commands.Definitions()
	examples := 0
	for _, file := range []string{"../../SKILL.md", "../../README.md", "../../../README.md"} {
		contents, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		for _, line := range strings.Split(string(contents), "\n") {
			line, ok := strings.CutPrefix(line, "dobase ")
			if !ok {
				continue
			}
			line, _, _ = strings.Cut(line, " #")
			line, _, _ = strings.Cut(strings.TrimRight(line, " "), " <<'")
			words := shellWords(line)
			if len(words) == 0 || words[0] == "help" || strings.HasPrefix(words[0], "-") {
				continue
			}
			examples++

			definition, _ := find(definitions, words)
			if definition == nil {
				t.Errorf("%s: unknown command in `%s`", file, line)
				continue
			}
			for _, word := range words {
				flag, ok := strings.CutPrefix(word, "--")
				if !ok || flag == "" {
					continue
				}
				flag, _, _ = strings.Cut(flag, "=")
				known := flag == "json"
				for _, f := range definition.Flags {
					known = known || f.Name == flag
				}
				if !known {
					t.Errorf("%s: `%s` has no --%s (in `%s`)", file, definition.Name, flag, line)
				}
			}
		}
	}
	if examples <= 20 {
		t.Errorf("only %d examples found", examples)
	}
}

func TestPrintedTextLosesControlCharactersButKeepsNewlinesAndTabs(t *testing.T) {
	got := command.Clean("Hi \x1b]52;c;cHduZWQ=\x07\x1b[2Jthere\n\ttabbed\u009b")
	if want := "Hi ]52;c;cHduZWQ=[2Jthere\n\ttabbed"; got != want {
		t.Fatalf("got %q", got)
	}
}

func TestPlainTextBecomesEscapedParagraphs(t *testing.T) {
	got := command.Paragraphs("Hello <b>you</b>\nsecond line\n\n\nNew paragraph\n")
	if want := "<p>Hello &lt;b&gt;you&lt;/b&gt;<br>second line</p><p>New paragraph</p>"; got != want {
		t.Fatalf("got %q", got)
	}
	if got := command.Paragraphs("One\r\n  \r\nTwo  \n\t\nThree"); got != "<p>One</p><p>Two</p><p>Three</p>" {
		t.Fatalf("got %q", got)
	}
}

func TestPlainTextLinksURLs(t *testing.T) {
	for text, want := range map[string]string{
		"see https://example.com": `<p>see <a href="https://example.com">https://example.com</a></p>`,
		"So: https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&x=1 done":        `<p>So: <a href="https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&amp;x=1">https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&amp;x=1</a> done</p>`,
		"Done: https://example.com/a?x=1&y=<2>.":                                      `<p>Done: <a href="https://example.com/a?x=1&amp;y=">https://example.com/a?x=1&amp;y=</a>&lt;2&gt;.</p>`,
		"(https://example.com/wiki/Go_(game)), then":                                  `<p>(<a href="https://example.com/wiki/Go_(game)">https://example.com/wiki/Go_(game)</a>), then</p>`,
		"HTTP://Example.com/x; and http://a.b:8080/c":                                 `<p><a href="HTTP://Example.com/x">HTTP://Example.com/x</a>; and <a href="http://a.b:8080/c">http://a.b:8080/c</a></p>`,
		"say \"https://example.com/it's\"!\nnext":                                     `<p>say &quot;<a href="https://example.com/it&#39;s">https://example.com/it&#39;s</a>&quot;!<br>next</p>`,
		"not a link: ftp://example.com, https://, xhttps://example.com and https://.": `<p>not a link: ftp://example.com, https://, xhttps://example.com and https://.</p>`,
	} {
		if got := command.Paragraphs(text); got != want {
			t.Errorf("%q:\ngot  %s\nwant %s", text, got, want)
		}
	}
}

func TestDatesAcceptKeywordsAndISODatesOnly(t *testing.T) {
	for value, want := range map[string]string{"none": "", "today": command.Today().Format(command.DateLayout), "2026-10-01": "2026-10-01"} {
		if got, err := command.DateParam(value); err != nil || got != want {
			t.Errorf("%s: got %q, %v", value, got, err)
		}
	}
	for _, value := range []string{"friday", "2026-02-30", "2026-1-01"} {
		if _, err := command.DateParam(value); api.KindOf(err) != api.Usage {
			t.Errorf("%s: %v", value, err)
		}
	}
}

func TestToolAndIDReferencesMustEndInANumericID(t *testing.T) {
	ctx := command.NewCtx(&config.Config{}, &bytes.Buffer{}, false, "test")
	for _, reference := range []string{"104", "roadmap/abc", "/104"} {
		if _, _, err := ctx.ToolAndID(reference, "boards", "card"); api.KindOf(err) != api.Usage {
			t.Errorf("%s: %v", reference, err)
		}
	}
}

func TestJSONKeepsTheServersKeyOrderAndDoesNotEscapeHTML(t *testing.T) {
	value := api.MustParse(`{"z": 1, "a": [true, null, 1.50], "html": "<p>&</p>", "empty": {}, "none": []}`)
	want := "{\n  \"z\": 1,\n  \"a\": [\n    true,\n    null,\n    1.50\n  ],\n  \"html\": \"<p>&</p>\",\n  \"empty\": {},\n  \"none\": []\n}"
	if got := value.Pretty(); got != want {
		t.Fatalf("got %s", got)
	}
}

// fakeAPI is a small Dobase MCP server. A tool that reads answers from a
// fixed set of paths, the API path the real tool asks (readTools); every
// other call is recorded as "tool_name" with its arguments in sent, and
// answered with a draft (or chat message). Uploads are recorded as
// "PATH: file, file", the fields that went with them as "name=value", and
// answered with a draft that has those files attached. A tool name or a read
// tool's path in errors fails with that error.
type fakeAPI struct {
	responses api.Value
	sent      *[]api.Value
	paths     []string
	requests  []string
	uploads   []string
	fields    []string
	errors    map[string]error
	filenames map[string]string
}

func newFakeAPI(responses string, sent *[]api.Value) *fakeAPI {
	return &fakeAPI{responses: api.MustParse(responses), sent: sent}
}

// readTools are the paths the server's read tools ask the API, as in app/models/mcp/tools/*.rb
var readTools = map[string]func(a api.Value) string{
	"whoami":            func(api.Value) string { return "/profile" },
	"tool_list":         func(api.Value) string { return "/tools" },
	"tool_show":         func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() },
	"assigned_list":     func(api.Value) string { return "/assigned" },
	"search":            func(api.Value) string { return "/search" },
	"notification_list": func(api.Value) string { return "/notifications" },
	"event_list":        func(api.Value) string { return "/events" },
	"appearance_show":   func(api.Value) string { return "/appearance" },
	"card_list":         func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/board" },
	"card_show": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/board/cards/" + a.Get("card_id").S()
	},
	"todo_list": func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/todo" },
	"todo_show": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/todo/items/" + a.Get("todo_id").S()
	},
	"doc_list": func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/docs" },
	"doc_show": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/docs/documents/" + a.Get("document_id").S()
	},
	"chat_list":   func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/chat" },
	"mail_list":   func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/mails" },
	"mail_search": func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/mails" },
	"mail_show":   func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/mails/" + a.Get("mail_id").S() },
	"mail_original": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/mails/" + a.Get("mail_id").S() + "/original"
	},
	"mail_notes": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/mails/" + a.Get("mail_id").S() + "/notes"
	},
	"mail_contacts":    func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/mails_contacts" },
	"mail_sync_status": func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/sync" },
	"appointment_list": func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/calendar" },
	"appointment_show": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/calendar/events/" + a.Get("appointment_id").S()
	},
	"calendar_sync_status": func(a api.Value) string { return "/tools/" + a.Get("tool_id").S() + "/calendar/sync" },
	"file_list": func(a api.Value) string {
		base := "/tools/" + a.Get("tool_id").S() + "/files"
		var params []string
		if !a.Get("folder_id").IsNull() {
			params = append(params, "folder_id="+a.Get("folder_id").S())
		}
		if !a.Get("query").IsNull() {
			params = append(params, "q="+a.Get("query").S())
		}
		if !a.Get("sort").IsNull() {
			params = append(params, "sort="+a.Get("sort").S())
		}
		if !a.Get("dir").IsNull() {
			params = append(params, "dir="+a.Get("dir").S())
		}
		if len(params) > 0 {
			return base + "?" + strings.Join(params, "&")
		}
		return base
	},
	"file_show": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/files/items/" + a.Get("file_id").S()
	},
	"file_read": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/file_previews/" + a.Get("preview_id").S()
	},
	"folder_share": func(a api.Value) string {
		return "/tools/" + a.Get("tool_id").S() + "/files/folders/" + a.Get("folder_id").S() + "/share"
	},
}

func (f *fakeAPI) Call(tool string, args map[string]any) (api.Value, error) {
	arguments := api.Of(args)
	if path, reads := readTools[tool]; reads {
		key := path(arguments)
		if err := f.errors[key]; err != nil {
			return api.Null, err
		}
		response := f.responses.Get(key)
		if response.IsNull() {
			if base, _, ok := strings.Cut(key, "?"); ok {
				response = f.responses.Get(base)
			}
		}
		return response, nil
	}
	if err := f.errors[tool]; err != nil {
		return api.Null, err
	}
	*f.sent = append(*f.sent, arguments)
	f.requests = append(f.requests, tool)
	// A draft has the attachments it forwards
	attachments := []api.Value{}
	for _, id := range arguments.Get("forward_attachment_ids").Items() {
		attachments = append(attachments, api.Object("id", id))
	}
	return api.Object("id", 400, "subject", arguments.Get("subject"), "to", []string{"ann@example.com"}, "cc", []string{},
		"attachments", attachments, "url", "https://dobase.test/tools/8/mails/new?draft_id=400"), nil
}

func (f *fakeAPI) Upload(path string, files []api.FilePart, fields []api.Param) (api.Value, error) {
	if err := f.errors[path]; err != nil {
		return api.Null, err
	}
	names := make([]string, len(files))
	attachments := make([]api.Value, len(files))
	for i, file := range files {
		names[i] = file.Field + "=" + filepath.Base(file.Path)
		attachments[i] = api.Object("id", 900+i, "filename", filepath.Base(file.Path))
	}
	f.uploads = append(f.uploads, path+": "+strings.Join(names, ", "))
	for _, field := range fields {
		f.fields = append(f.fields, field.Name+"="+field.Value)
	}
	return api.Object("id", 400, "subject", "Plans", "to", []string{"ann@example.com"}, "cc", []string{},
		"attachments", attachments, "files", attachments, "url", "https://dobase.test/tools/8/mails/new?draft_id=400"), nil
}

func (f *fakeAPI) Download(path, destination string) (string, error) {
	f.paths = append(f.paths, path)
	if err := os.WriteFile(destination, []byte("data from "+path), 0o644); err != nil {
		panic(err)
	}
	return f.filenames[path], nil
}

func (f *fakeAPI) DownloadTo(path string, dst io.Writer) (string, int64, error) {
	f.paths = append(f.paths, path)
	n, err := dst.Write([]byte("data from " + path))
	return "", int64(n), err
}

// invoke runs one command in ctx.
func invoke(ctx *command.Ctx, name string, argv ...string) error {
	for _, definition := range commands.Definitions() {
		if definition.Name == name {
			args, err := definition.Parse(argv)
			if err != nil {
				return err
			}
			return definition.Run(ctx, args)
		}
	}
	panic(fmt.Sprintf("no command %s", name))
}

func TestChatPostsParagraphsAndRepliesToTheMessageGiven(t *testing.T) {
	var sent []api.Value
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(newFakeAPI(`{"/tools": [{"id": 12, "name": "Team", "type": "chat"}, {"id": 13, "name": "Team board", "type": "boards"}]}`, &sent))

	if err := invoke(ctx, "chat post", "team", "Hi <you>\n\nBye", "--reply-to", "12/77"); err != nil {
		t.Fatal(err)
	}
	if got := sent[0].JSON(); got != `{"html":true,"reply_to_id":77,"text":"<p>Hi &lt;you&gt;</p><p>Bye</p>","tool_id":12}` {
		t.Errorf("sent %s", got)
	}
	if err := invoke(ctx, "chat post", "team", "see https://example.com", "--html"); err != nil {
		t.Fatal(err)
	}
	if got := sent[1].JSON(); got != `{"html":true,"text":"see https://example.com","tool_id":12}` {
		t.Errorf("sent %s", got)
	}
	if err := invoke(ctx, "chat post", "board", "Hi"); err == nil || !strings.Contains(err.Error(), "Team board (13) is a boards tool, not chat.") {
		t.Errorf("got %v", err)
	}
	if !strings.Contains(out.String(), "Posted message 12/400 to Team.") {
		t.Errorf("out %q", out.String())
	}
}

func TestChatPostsFilesWithItsTextInOneForm(t *testing.T) {
	var sent []api.Value
	var out bytes.Buffer
	fake := newFakeAPI(`{"/tools": [{"id": 12, "name": "Team", "type": "chat"}]}`, &sent)
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	directory := t.TempDir()
	front, back := filepath.Join(directory, "front.jpg"), filepath.Join(directory, "back.jpg")
	for _, path := range []string{front, back} {
		if err := os.WriteFile(path, []byte("jpg"), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	// The text from stdin, the way a script posts it
	ctx.Stdin = strings.NewReader("For sale\n\nhttps://example.com/ad\n")
	if err := invoke(ctx, "chat post", "team", "--attach", front, "--attach="+back, "--reply-to", "12/77", "-"); err != nil {
		t.Fatal(err)
	}
	// Files alone are a message too
	if err := invoke(ctx, "chat post", "team", "--attach", front); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "chat post", "team", "", "--attach", back); err != nil {
		t.Fatal(err)
	}

	if len(sent) != 0 {
		t.Errorf("sent as JSON: %v", fake.requests)
	}
	if want := []string{
		"/tools/12/chat/messages: message[files][]=front.jpg, message[files][]=back.jpg",
		"/tools/12/chat/messages: message[files][]=front.jpg",
		"/tools/12/chat/messages: message[files][]=back.jpg",
	}; !slices.Equal(fake.uploads, want) {
		t.Errorf("uploads %v", fake.uploads)
	}
	if want := []string{
		`message[body]=<p>For sale</p><p><a href="https://example.com/ad">https://example.com/ad</a></p>`,
		"message[reply_to_id]=77",
	}; !slices.Equal(fake.fields, want) {
		t.Errorf("fields %v", fake.fields)
	}
	for _, want := range []string{"Posted message 12/400 to Team with 2 files.", "Posted message 12/400 to Team with 1 file."} {
		if !strings.Contains(out.String(), want) {
			t.Errorf("no %q in %q", want, out.String())
		}
	}
}

func TestChatPostSendsNothingWithoutTextOrWithAFileThatIsNotThere(t *testing.T) {
	var sent []api.Value
	var out bytes.Buffer
	fake := newFakeAPI(`{"/tools": [{"id": 12, "name": "Team", "type": "chat"}]}`, &sent)
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	directory := t.TempDir()
	photo := filepath.Join(directory, "photo.jpg")
	if err := os.WriteFile(photo, []byte("jpg"), 0o644); err != nil {
		t.Fatal(err)
	}
	missing := filepath.Join(directory, "missing.jpg")

	if err := invoke(ctx, "chat post", "team"); api.KindOf(err) != api.Usage || !strings.Contains(err.Error(), "--attach") {
		t.Errorf("without text or files: %v", err)
	}
	if err := invoke(ctx, "chat post", "team", "Look", "--attach", photo, "--attach", missing); err == nil || !strings.Contains(err.Error(), "missing.jpg: no such file or directory") {
		t.Errorf("a missing file: %v", err)
	}
	if err := invoke(ctx, "chat post", "team", "Look", "--attach", directory); err == nil || !strings.Contains(err.Error(), "is a directory") {
		t.Errorf("a directory: %v", err)
	}
	// What the server refuses (too many files, a type it doesn't take) is the error
	fake.errors = map[string]error{"/tools/12/chat/messages": api.Failf("Files must be images, documents, archives, audio or video")}
	if err := invoke(ctx, "chat post", "team", "Look", "--attach", photo); err == nil || !strings.Contains(err.Error(), "Files must be") {
		t.Errorf("refused by the server: %v", err)
	}
	if len(sent) != 0 || len(fake.uploads) != 0 || out.Len() != 0 {
		t.Errorf("sent %v, uploads %v, out %q", fake.requests, fake.uploads, out.String())
	}
}

func TestChatListShowsAMessageOfFilesAloneWithoutAnEmptyLineForItsText(t *testing.T) {
	var sent []api.Value
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(newFakeAPI(`{
		"/tools": [{"id": 12, "name": "Team", "type": "chat"}],
		"/tools/12/chat": {"url": "https://dobase.test/tools/12/chat", "has_more": false, "messages": [
			{"id": 77, "body": "", "user": {"name": "Ann"}, "created_at": "2026-10-05T07:03:02Z",
			 "files": [{"filename": "front.jpg", "byte_size": 2048, "download_url": "https://dobase.test/blobs/1"}], "reactions": []}
		]}
	}`, &sent))

	if err := invoke(ctx, "chat list", "team"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "[message 12/77]\n  File: front.jpg (2.0 KB) https://dobase.test/blobs/1\n") {
		t.Errorf("out %q", out.String())
	}
}

// shellWords splits a command line like a shell: spaces separate words, quotes group them.
func shellWords(line string) []string {
	var words []string
	var word strings.Builder
	var quote rune
	started := false
	for _, char := range line {
		switch {
		case quote == 0 && (char == '"' || char == '\''):
			quote, started = char, true
		case quote != 0 && char == quote:
			quote = 0
		case quote == 0 && char == ' ':
			if started {
				words = append(words, word.String())
				word.Reset()
				started = false
			}
		default:
			word.WriteRune(char)
			started = true
		}
	}
	if started {
		words = append(words, word.String())
	}
	return words
}

func TestTextThatStartsWithADashIsTextNotAnOption(t *testing.T) {
	var sent []api.Value
	ctx, _ := newBoardsCtx(&sent)

	texts := []string{"- first point", "-5 degrees", "-x", "--- cut here ---", "-- Sem", "--force didn't help", "-"}
	ctx.Stdin = strings.NewReader("from stdin")
	for _, text := range texts {
		if err := invoke(ctx, "card comment", "13/104", text); err != nil {
			t.Fatalf("%q: %v", text, err)
		}
	}
	for i, want := range []string{"- first point", "-5 degrees", "-x", "--- cut here ---", "-- Sem", "--force didn&#39;t help", "from stdin"} {
		if got := sent[i].Get("text").S(); got != "<p>"+want+"</p>" {
			t.Errorf("%q was sent as %q", texts[i], got)
		}
	}

	// A flag's value may start with a dash too, and flags still work around the text
	if err := invoke(ctx, "card create", "roadmap", "-1 day", "--description", "- one\n- two", "--column=Doing"); err != nil {
		t.Fatal(err)
	}
	if got := sent[len(sent)-1].JSON(); got != `{"column":"31","description":"<p>- one<br>- two</p>","html":true,"title":"-1 day","tool_id":13}` {
		t.Errorf("sent %s", got)
	}

	// What looks like an option the command doesn't have is still a mistake, unless it comes after --
	for _, option := range []string{"--bogus", "--bogus=1", "--no-verify"} {
		if err := invoke(ctx, "card comment", "13/104", option); api.KindOf(err) != api.Usage || !strings.HasPrefix(err.Error(), "invalid option: "+option) {
			t.Errorf("%s: %v", option, err)
		}
	}
	if err := invoke(ctx, "card comment", "13/104", "--", "--html"); err != nil {
		t.Fatal(err)
	}
	if got := sent[len(sent)-1].Get("text").S(); got != "<p>--html</p>" {
		t.Errorf("after --, --html was sent as %q", got)
	}
}

func TestJSONIsOnlyAnOptionBeforeTheDoubleDash(t *testing.T) {
	for _, c := range []struct {
		argv []string
		rest []string
		json bool
	}{
		{[]string{"tool", "list", "--json"}, []string{"tool", "list"}, true},
		{[]string{"--json", "chat", "post", "team", "--", "hi"}, []string{"chat", "post", "team", "--", "hi"}, true},
		{[]string{"chat", "post", "team", "--", "--json"}, []string{"chat", "post", "team", "--", "--json"}, false},
		{[]string{"chat", "post", "--json", "team", "--", "--json", "--"}, []string{"chat", "post", "team", "--", "--json", "--"}, true},
	} {
		rest, json := withoutJSON(c.argv)
		if !slices.Equal(rest, c.rest) || json != c.json {
			t.Errorf("%v: got %v, %v", c.argv, rest, json)
		}
	}

	// Nothing is signed in here, so the command stops before it reaches a server
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	t.Setenv("DOBASE_URL", "")
	t.Setenv("DOBASE_TOKEN", "")
	status, _, err := run("chat", "post", "team", "--", "--json")
	if status != 1 || !strings.Contains(err, "Not signed in") {
		t.Errorf("status %d, err %q", status, err)
	}
}

// Each command of docs, files, chat, notifications and search calls its MCP
// tool with the ids it resolved, HTML it made, and confirm for what deletes.
func TestCommandsCallTheirTools(t *testing.T) {
	responses := `{
  "/tools": [{"id": 12, "name": "Team", "type": "chat"}, {"id": 15, "name": "Notes", "type": "docs"}, {"id": 19, "name": "Stuff", "type": "files"}, {"id": 21, "name": "Roadmap", "type": "boards"}, {"id": 22, "name": "Tasks", "type": "todos"}, {"id": 8, "name": "Inbox", "type": "mail"}],
  "/tools/19/files": {"folder": {"id": 5, "name": "Photos"}, "folders": [], "files": [], "breadcrumbs": []},
  "/tools/15/docs": {"documents": []},
  "/tools/12/chat": {"messages": []},
  "/search": {"results": []},
  "/assigned": {"today": "2026-12-04", "counts": {"overdue": 0, "today": 0, "next_7_days": 0, "later": 0, "total": 0}, "groups": {"overdue": [], "today": [], "next_7_days": [], "later": []}},
  "/notifications": []
}`
	for _, c := range []struct {
		argv []string
		tool string
		want string
	}{
		{[]string{"doc create", "notes", "Plan", "--content", "Step"}, "doc_create", `{"content":"<p>Step</p>","html":true,"title":"Plan","tool_id":15}`},
		{[]string{"doc create", "notes", "Spec", "--markdown", "--content", "# Spec\n\n**Bold**"}, "doc_create", `{"content":"# Spec\n\n**Bold**","markdown":true,"title":"Spec","tool_id":15}`},
		{[]string{"doc update", "15/3", "--title", "Plans"}, "doc_update", `{"document_id":3,"html":true,"title":"Plans","tool_id":15}`},
		{[]string{"doc update", "15/3", "--markdown", "--content", "## New", "--if-updated-at", "2026-10-01T12:00:00.000Z"}, "doc_update", `{"content":"## New","document_id":3,"if_updated_at":"2026-10-01T12:00:00.000Z","markdown":true,"tool_id":15}`},
		{[]string{"doc append", "15/3", "- Item", "--markdown", "--if-updated-at", "2026-10-01T12:00:00.000Z"}, "doc_append", `{"content":"- Item","document_id":3,"if_updated_at":"2026-10-01T12:00:00.000Z","markdown":true,"tool_id":15}`},
		{[]string{"doc append", "15/3", "Plain line"}, "doc_append", `{"content":"<p>Plain line</p>","document_id":3,"html":true,"tool_id":15}`},
		{[]string{"doc edit", "15/3", "--replace", "old", "--with", "new"}, "doc_edit", `{"document_id":3,"replace":"old","tool_id":15,"with":"new"}`},
		{[]string{"doc edit", "15/3", "--markdown", "--replace", "old", "--with", "**new**", "--if-updated-at", "2026-10-01T12:00:00.000Z"}, "doc_edit", `{"document_id":3,"if_updated_at":"2026-10-01T12:00:00.000Z","markdown":true,"replace":"old","tool_id":15,"with":"**new**"}`},
		{[]string{"doc edit", "15/3", "--replace", "old", "--with", ""}, "doc_edit", `{"document_id":3,"replace":"old","tool_id":15,"with":""}`},
		{[]string{"doc delete", "15/3"}, "doc_delete", `{"confirm":true,"document_id":3,"tool_id":15}`},
		{[]string{"file rename", "19/7", "b.txt"}, "file_rename", `{"file_id":7,"name":"b.txt","tool_id":19}`},
		{[]string{"file move", "19/7", "5"}, "file_move", `{"file_id":7,"to_folder_id":5,"tool_id":19}`},
		{[]string{"file move", "19/7", "root"}, "file_move", `{"file_id":7,"tool_id":19}`},
		{[]string{"file delete", "19/7"}, "file_delete", `{"confirm":true,"file_id":7,"tool_id":19}`},
		{[]string{"folder create", "stuff", "Old", "--parent", "5"}, "folder_create", `{"name":"Old","parent_id":5,"tool_id":19}`},
		{[]string{"folder rename", "19/5", "Pics"}, "folder_rename", `{"folder_id":5,"name":"Pics","tool_id":19}`},
		{[]string{"folder move", "19/5", "root"}, "folder_move", `{"folder_id":5,"tool_id":19}`},
		{[]string{"folder delete", "19/5"}, "folder_delete", `{"confirm":true,"folder_id":5,"tool_id":19}`},
		{[]string{"chat edit", "12/9", "Better"}, "chat_edit", `{"html":true,"message_id":9,"text":"<p>Better</p>","tool_id":12}`},
		{[]string{"chat delete", "12/9"}, "chat_delete", `{"confirm":true,"message_id":9,"tool_id":12}`},
		{[]string{"mail contact update", "8/41", "--name", "Anna de Vries"}, "mail_contact_update", `{"contact_id":41,"name":"Anna de Vries","tool_id":8}`},
		{[]string{"mail contact update", "8/41", "--name", ""}, "mail_contact_update", `{"contact_id":41,"name":"","tool_id":8}`},
		{[]string{"mail contact delete", "8/41"}, "mail_contact_delete", `{"confirm":true,"contact_id":41,"tool_id":8}`},
		{[]string{"chat react", "12/9", "👍"}, "chat_react", `{"emoji":"👍","message_id":9,"remove":false,"tool_id":12}`},
		{[]string{"chat react", "12/9", "👍", "--remove"}, "chat_react", `{"emoji":"👍","message_id":9,"remove":true,"tool_id":12}`},
		{[]string{"chat read", "team"}, "chat_read", `{"tool_id":12}`},
		{[]string{"card edit-comment", "21/4", "77", "Fixed typo"}, "card_edit_comment", `{"card_id":4,"comment_id":77,"html":true,"text":"<p>Fixed typo</p>","tool_id":21}`},
		{[]string{"todo edit-comment", "22/8", "88", "<b>Fixed</b>", "--html"}, "todo_edit_comment", `{"comment_id":88,"html":true,"text":"<b>Fixed</b>","todo_id":8,"tool_id":22}`},
		{[]string{"notification read", "41"}, "notification_read", `{"notification_id":41}`},
		{[]string{"notification read", "--all"}, "notification_read", `{}`},
	} {
		var sent []api.Value
		fake := newFakeAPI(responses, &sent)
		ctx := command.NewCtx(&config.Config{}, &bytes.Buffer{}, false, "test")
		ctx.SetAPI(fake)
		if err := invoke(ctx, c.argv[0], c.argv[1:]...); err != nil {
			t.Errorf("%v: %v", c.argv, err)
			continue
		}
		if len(fake.requests) != 1 || fake.requests[0] != c.tool || sent[0].JSON() != c.want {
			t.Errorf("%v: %v %v", c.argv, fake.requests, sent)
		}
	}

	// What only reads sends nothing, and --limit is made what the server would make of it
	var sent []api.Value
	ctx := command.NewCtx(&config.Config{}, &bytes.Buffer{}, false, "test")
	ctx.SetAPI(newFakeAPI(responses, &sent))
	for _, argv := range [][]string{{"doc list", "notes"}, {"file list", "stuff"}, {"chat list", "team", "--limit", "500"},
		{"notification list", "--limit", "x"}, {"search", "launch"}, {"assigned"}, {"assigned", "--due", "week", "--kind", "card", "--mine"}} {
		if err := invoke(ctx, argv[0], argv[1:]...); err != nil {
			t.Errorf("%v: %v", argv, err)
		}
	}
	if len(sent) != 0 {
		t.Errorf("sent %v", sent)
	}
}

func TestCardShowPrintsEditedCommentsAndActivity(t *testing.T) {
	responses := `{
  "/tools": [{"id": 21, "name": "Roadmap", "type": "boards"}],
  "/tools/21/board/cards/4": {
    "id": 4,
    "title": "Launch",
    "column": {"name": "Review"},
    "comments": [
      {"id": 77, "body": "Fixed", "user": {"name": "Alice"}, "edited_at": "2026-10-12T10:00:00Z", "created_at": "2026-10-12T09:00:00Z"}
    ],
    "activities": [
      {"id": 1, "kind": "moved", "detail": "Review", "user": {"name": "Alice"}, "created_at": "2026-10-12T08:00:00Z"}
    ],
    "attachments": []
  }
}`
	var sent []api.Value
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(newFakeAPI(responses, &sent))

	if err := invoke(ctx, "card show", "21/4"); err != nil {
		t.Fatal(err)
	}
	text := out.String()
	for _, want := range []string{"(edited) [comment 77]", "Activity (1):", "Alice moved this to Review"} {
		if !strings.Contains(text, want) {
			t.Errorf("missing %q in:\n%s", want, text)
		}
	}
}

func TestCardShowPrintsTotalActivitiesCountWhenTruncated(t *testing.T) {
	responses := `{
  "/tools": [{"id": 21, "name": "Roadmap", "type": "boards"}],
  "/tools/21/board/cards/4": {
    "id": 4,
    "title": "Launch",
    "column": {"name": "Review"},
    "comments": [],
    "activities": [
      {"id": 105, "kind": "moved", "detail": "Review", "user": {"name": "Alice"}, "created_at": "2026-10-12T08:00:00Z"}
    ],
    "activities_count": 105,
    "attachments": []
  }
}`
	var sent []api.Value
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(newFakeAPI(responses, &sent))

	if err := invoke(ctx, "card show", "21/4"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "Activity (1 of 105):") {
		t.Errorf("missing total count in:\n%s", out.String())
	}
}

func TestAssignedPrintsGroupsAndValidatesFlags(t *testing.T) {
	responses := `{
  "/assigned": {
    "today": "2026-12-04",
    "counts": {"overdue": 4, "today": 1, "next_7_days": 1, "later": 0, "total": 6},
    "groups": {
      "overdue": [{"kind": "card", "id": 4, "ref": "1/4", "title": "Fix login", "due_date": "2026-12-02", "tool_name": "Roadmap", "container": "In Progress", "assignee": {"name": "Alice"}}],
      "today": [{"kind": "card", "id": 5, "ref": "1/5", "title": "Ship release", "due_date": "2026-12-04", "tool_name": "Roadmap", "container": "In Progress"}],
      "next_7_days": [{"kind": "todo", "id": 9, "ref": "3/9", "title": "Renew passport", "due_date": "2026-12-06", "tool_name": "Personal", "container": "Main", "recurrence_rule": "monthly"}],
      "later": []
    }
  }
}`
	var out bytes.Buffer
	var sent []api.Value
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(newFakeAPI(responses, &sent))
	if err := invoke(ctx, "assigned", "--due", "week"); err != nil {
		t.Fatal(err)
	}
	got := out.String()
	for _, want := range []string{"Overdue", "1/4", "card", "Fix login", "Roadmap › In Progress", "due 2026-12-02", "@Alice", "and 3 more", "Today", "1/5", "Ship release", "Next 7 days", "3/9", "todo", "Renew passport", "repeats monthly"} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %q in:\n%s", want, got)
		}
	}
	if strings.Contains(got, "Later") {
		t.Errorf("empty group Later should not be printed:\n%s", got)
	}

	if err := invoke(ctx, "assigned", "--due", "bogus"); api.KindOf(err) != api.Usage {
		t.Errorf("expected usage error for --due bogus, got %v", err)
	}
	if err := invoke(ctx, "assigned", "--kind", "bogus"); api.KindOf(err) != api.Usage {
		t.Errorf("expected usage error for --kind bogus, got %v", err)
	}
}

func TestDocListPassesSearchAndPage(t *testing.T) {
	var sent []api.Value
	var out bytes.Buffer
	fake := &askedFake{fakeAPI: newFakeAPI(`{
		"/tools": [{ "id": 5, "name": "Notes", "type": "docs" }],
		"/tools/5/docs": { "url": "https://dobase.example/tools/5/docs", "page": 2, "total_pages": 3, "total_count": 72, "documents": [] }
	}`, &sent)}
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	if err := invoke(ctx, "doc list", "5", "--search", "standup", "--page", "2"); err != nil {
		t.Fatal(err)
	}
	want := []string{
		`tool_list {}`,
		`doc_list {"page":2,"query":"standup","tool_id":5}`,
	}
	if !slices.Equal(fake.asked, want) {
		t.Errorf("asked %v", fake.asked)
	}
	if !strings.Contains(out.String(), `72 documents matching "standup", page 2 of 3`) {
		t.Errorf("out %q", out.String())
	}
}

func TestMarkdownFlagsAndDocShowMarkdown(t *testing.T) {
	responses := `{
  "/tools": [
    {"id": 12, "name": "Team", "type": "chat"},
    {"id": 13, "name": "Roadmap", "type": "boards"},
    {"id": 14, "name": "Chores", "type": "todos"},
    {"id": 15, "name": "Notes", "type": "docs"},
    {"id": 16, "name": "Inbox", "type": "mail"}
  ],
  "/tools/13/board": {"columns": [{"id": 31, "name": "To Do"}]},
  "/tools/14/todo": {"lists": [{"id": 41, "name": "Main"}]},
  "/tools/15/docs/documents/3": {
    "id": 3, "title": "Minutes", "content": "Decisions\n\nShip",
    "content_html": "<h2>Decisions</h2><p>Ship</p>",
    "content_markdown": "## Decisions\n\nShip",
    "url": "https://dobase.test/tools/15/docs/documents/3"
  }
}`
	var sent []api.Value
	var out bytes.Buffer
	fake := newFakeAPI(responses, &sent)
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	if err := invoke(ctx, "doc show", "15/3", "--markdown"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "## Decisions\n\nShip") {
		t.Errorf("doc show --markdown out: %q", out.String())
	}

	for _, c := range []struct {
		argv []string
		tool string
		want string
	}{
		{[]string{"card create", "roadmap", "Spec", "--markdown", "--description", "- **One**"}, "card_create", `{"column":"31","description":"- **One**","markdown":true,"title":"Spec","tool_id":13}`},
		{[]string{"card comment", "13/10", "Looks **good**", "--markdown"}, "card_comment", `{"card_id":10,"markdown":true,"text":"Looks **good**","tool_id":13}`},
		{[]string{"todo comment", "14/20", "Done *now*", "--markdown"}, "todo_comment", `{"markdown":true,"text":"Done *now*","todo_id":20,"tool_id":14}`},
		{[]string{"chat post", "team", "Ship `v2`", "--markdown"}, "chat_post", `{"markdown":true,"text":"Ship ` + "`v2`" + `","tool_id":12}`},
		{[]string{"chat edit", "12/9", "Ship **v2**", "--markdown"}, "chat_edit", `{"markdown":true,"message_id":9,"text":"Ship **v2**","tool_id":12}`},
		{[]string{"mail draft", "inbox", "--to", "a@b.com", "--subject", "Hi", "--body", "**Bold**", "--markdown"}, "mail_draft", `{"body":"**Bold**","markdown":true,"subject":"Hi","to":"a@b.com","tool_id":16}`},
	} {
		sent = nil
		fake.requests = nil
		if err := invoke(ctx, c.argv[0], c.argv[1:]...); err != nil {
			t.Errorf("%v: %v", c.argv, err)
			continue
		}
		if len(fake.requests) != 1 || fake.requests[0] != c.tool || sent[0].JSON() != c.want {
			t.Errorf("%v: got %v %v, want %s %s", c.argv, fake.requests, sent, c.tool, c.want)
		}
	}

	directory := t.TempDir()
	photo := filepath.Join(directory, "photo.jpg")
	if err := os.WriteFile(photo, []byte("jpg"), 0o644); err != nil {
		t.Fatal(err)
	}
	fake.fields = nil
	if err := invoke(ctx, "chat post", "team", "**Look**", "--markdown", "--attach", photo); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(fake.fields, []string{"message[body]=**Look**", "message[body_format]=markdown"}) {
		t.Errorf("upload fields %v", fake.fields)
	}

	for _, argv := range [][]string{
		{"doc show", "15/3", "--html", "--markdown"},
		{"doc create", "notes", "X", "--content", "Y", "--html", "--markdown"},
		{"doc edit", "15/3", "--replace", "a"},
		{"doc edit", "15/3", "--replace", "-", "--with", "-"},
		{"doc edit", "15/3", "--html", "--replace", "old", "--with", "new"},
		{"chat post", "team", "Hi", "--html", "--markdown"},
	} {
		if err := invoke(ctx, argv[0], argv[1:]...); api.KindOf(err) != api.Usage {
			t.Errorf("%v: expected usage error, got %v", argv, err)
		}
	}
}

func TestResolveFolderFallsBackToNameWhenNoFolderHasThatID(t *testing.T) {
	responses := `{
  "/tools": [{"id": 19, "name": "Stuff", "type": "files"}],
  "/tools/19/files": {"folders": [{"id": 77, "name": "2024"}, {"id": 5, "name": "Photos"}], "files": [], "breadcrumbs": []},
  "/tools/19/files?folder_id=5": {"folder": {"id": 5, "name": "Photos"}, "folders": [], "files": [], "breadcrumbs": []}
}`
	var sent []api.Value
	fake := newFakeAPI(responses, &sent)
	fake.errors = map[string]error{
		"/tools/19/files?folder_id=2024": &api.Error{Kind: api.Failed, Status: 404, Message: "Not found (HTTP 404)"},
		"/tools/19/files?folder_id=9999": &api.Error{Kind: api.Failed, Status: 404, Message: "Not found (HTTP 404)"},
	}
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	// Upload with --folder 2024 resolves by name to folder id 77
	dir := t.TempDir()
	doc := filepath.Join(dir, "report.txt")
	if err := os.WriteFile(doc, []byte("hi"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "file upload", "stuff", doc, "--folder", "2024"); err != nil {
		t.Fatalf("file upload --folder 2024: %v", err)
	}
	if !slices.Equal(fake.fields, []string{"folder_id=77"}) {
		t.Errorf("upload fields = %v, want [folder_id=77]", fake.fields)
	}

	// Move to 2024 resolves by name to folder id 77; move to 5 resolves by existing id 5
	if err := invoke(ctx, "file move", "19/7", "2024"); err != nil {
		t.Fatalf("file move 2024: %v", err)
	}
	if err := invoke(ctx, "file move", "19/7", "5"); err != nil {
		t.Fatalf("file move 5: %v", err)
	}
	if got := sent[0].JSON(); got != `{"file_id":7,"to_folder_id":77,"tool_id":19}` {
		t.Errorf("sent[0] = %s", got)
	}
	if got := sent[1].JSON(); got != `{"file_id":7,"to_folder_id":5,"tool_id":19}` {
		t.Errorf("sent[1] = %s", got)
	}

	// Numeric value matching neither an id nor a folder name fails clearly
	if err := invoke(ctx, "file move", "19/7", "9999"); err == nil || !strings.Contains(err.Error(), `No folder matches "9999"`) {
		t.Errorf("file move 9999: got %v", err)
	}
}

func TestFileSearchSortAndUploadOnConflict(t *testing.T) {
	responses := `{
  "/tools": [{"id": 19, "name": "Stuff", "type": "files"}],
  "/tools/19/files?q=budget&sort=date&dir=desc": {
    "url": "https://dobase.test/tools/19/files?q=budget",
    "query": "budget",
    "sort": "date",
    "dir": "desc",
    "folder": null,
    "breadcrumbs": [],
    "folders": [{"id": 7, "name": "Budgets", "shared": false}],
    "files": [
      {"id": 41, "name": "overleg.md", "folder_path": "Acme", "excerpt": "…approved budget for Q3…", "file_size": 1200, "created_at": "2026-10-01T10:00:00Z", "shared": false}
    ]
  }
}`
	var sent []api.Value
	fake := newFakeAPI(responses, &sent)
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	if err := invoke(ctx, "file list", "stuff", "--search", "budget", "--sort", "date", "--dir", "desc"); err != nil {
		t.Fatalf("file list --search: %v", err)
	}
	got := out.String()
	if !strings.Contains(got, "Acme/overleg.md") || !strings.Contains(got, "approved budget for Q3") {
		t.Errorf("unexpected search output:\n%s", got)
	}

	dir := t.TempDir()
	doc := filepath.Join(dir, "report.txt")
	if err := os.WriteFile(doc, []byte("hi"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "file upload", "stuff", doc, "--on-conflict", "replace"); err != nil {
		t.Fatalf("file upload --on-conflict: %v", err)
	}
	if !slices.Equal(fake.fields, []string{"on_conflict=replace"}) {
		t.Errorf("upload fields = %v, want [on_conflict=replace]", fake.fields)
	}
}

func TestMailOriginal(t *testing.T) {
	raw := "From: alice@example.com\r\nSubject: Hello\r\n\r\nBody text\r\n"
	responses := `{
  "/tools": [{"id": 8, "name": "Mail", "type": "mail"}],
  "/tools/8/mails/310/original": {
    "id": 310,
    "message_id": "<310@example.com>",
    "subject": "Hello",
    "filename": "Hello.eml",
    "download_url": "https://dobase.test/tools/8/mails/310/original.eml",
    "raw": "From: alice@example.com\r\nSubject: Hello\r\n\r\nBody text\r\n"
  }
}`
	var sent []api.Value
	fake := newFakeAPI(responses, &sent)
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	if err := invoke(ctx, "mail original", "8/310"); err != nil {
		t.Fatalf("mail original: %v", err)
	}
	if out.String() != raw {
		t.Errorf("got %q, want %q", out.String(), raw)
	}

	fake.errors = map[string]error{"/tools/8/mails/310/original": api.Failf("not asked")}
	fake.filenames = map[string]string{"/tools/8/mails/310/original.eml": "Hello.eml"}
	dir := t.TempDir()
	out.Reset()
	if err := invoke(ctx, "mail original", "8/310", "--save", dir); err != nil {
		t.Fatalf("mail original --save dir: %v", err)
	}
	saved, err := os.ReadFile(filepath.Join(dir, "Hello.eml"))
	if err != nil {
		t.Fatal(err)
	}
	if string(saved) != "data from /tools/8/mails/310/original.eml" {
		t.Errorf("saved %q, want the .eml download", string(saved))
	}
	if err := invoke(ctx, "mail original", "8/310", "--save", dir); err == nil {
		t.Errorf("expected error without --force on existing file")
	}
	if err := invoke(ctx, "mail original", "8/310", "--save", dir, "--force"); err != nil {
		t.Fatalf("mail original --save --force: %v", err)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 1 {
		t.Errorf("left %d files in %s, want only Hello.eml", len(entries), dir)
	}

	file := filepath.Join(t.TempDir(), "kept.eml")
	if err := invoke(ctx, "mail original", "8/310", "--save", file); err != nil {
		t.Fatalf("mail original --save file: %v", err)
	}
	if saved, _ := os.ReadFile(file); string(saved) != "data from /tools/8/mails/310/original.eml" {
		t.Errorf("saved %q, want the .eml download", string(saved))
	}
	if err := invoke(ctx, "mail original", "8/310", "--save", file); err == nil {
		t.Errorf("expected error without --force on existing file")
	}
}

func TestMailNoteNotesShowAndList(t *testing.T) {
	responses := `{
  "/tools": [{"id": 8, "name": "Mail", "type": "mail"}],
  "/tools/8/mails": {
    "account": {"email_address": "sem@example.com"},
    "folder": "inbox",
    "page": 1,
    "total_pages": 1,
    "total_count": 1,
    "counts": {"inbox_unread": 1, "drafts": 0, "trash": 0},
    "folders": ["inbox"],
    "custom_folders": [],
    "conversations": [
      {
        "id": 310,
        "thread_id": "<310@example.com>",
        "subject": "Fix DNS",
        "from": "Ann",
        "sent_at": "2026-10-05T09:00:00Z",
        "read": false,
        "starred": false,
        "draft": false,
        "has_attachments": false,
        "messages_count": 1,
        "status": "picked_up",
        "latest_note": {"id": 9, "text": "Opgepakt door Domein Eilers", "status": "picked_up", "by": "Claude for Sem", "created_at": "2026-10-05T09:05:00Z"}
      }
    ]
  },
  "/tools/8/mails/310": {
    "id": 310,
    "thread_id": "<310@example.com>",
    "subject": "Fix DNS",
    "status": "picked_up",
    "account": {"email_address": "sem@example.com"},
    "messages": [
      {
        "id": 310,
        "subject": "Fix DNS",
        "from_name": "Ann",
        "from_address": "ann@example.com",
        "to": ["sem@example.com"],
        "cc": [],
        "sent_at": "2026-10-05T09:00:00Z",
        "read": true,
        "folder": "INBOX",
        "body": "Please check DNS.",
        "attachments": [],
        "calendar_invites": [],
        "url": "https://dobase.test/tools/8/mails/310"
      }
    ],
    "notes": [
      {"id": 9, "body": "Opgepakt door Domein Eilers · fix in review", "status": "picked_up", "by": "Claude for Sem", "via": "Claude", "agent": true, "created_at": "2026-10-05T09:05:00Z"}
    ]
  },
  "/tools/8/mails/310/notes": {
    "mail_id": 310,
    "thread_key": "<310@example.com>",
    "status": "waiting_on_other",
    "notes": [
      {"id": 9, "body": "Opgepakt door Domein Eilers · fix in review", "status": "picked_up", "by": "Claude for Sem", "via": "Claude", "agent": true, "created_at": "2026-10-05T09:05:00Z"},
      {"id": 10, "body": "", "status": "waiting_on_other", "by": "Sem", "created_at": "2026-10-05T09:10:00Z"}
    ]
  }
}`
	var sent []api.Value
	fake := newFakeAPI(responses, &sent)
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	// Dutch and English status values are both accepted and normalized to API values
	cases := [][2]string{
		{"opgepakt", "picked_up"},
		{"picked-up", "picked_up"},
		{"wacht-op-ons", "waiting_on_us"},
		{"waiting-on-us", "waiting_on_us"},
		{"wacht-op-ander", "waiting_on_other"},
		{"waiting-on-other", "waiting_on_other"},
		{"klaar", "done"},
		{"done", "done"},
		{"none", "none"},
		{"geen", "none"},
		{"clear", "none"},
	}
	for i, tc := range cases {
		if err := invoke(ctx, "mail note", "8/310", "Status update", "--status", tc[0]); err != nil {
			t.Fatalf("mail note --status %s: %v", tc[0], err)
		}
		if got := sent[i].Get("status").S(); got != tc[1] {
			t.Errorf("status %q sent as %q, want %q", tc[0], got, tc[1])
		}
		if got := fake.requests[i]; got != "mail_note" {
			t.Errorf("request = %q, want mail_note", got)
		}
	}

	// Note without status omits status
	if err := invoke(ctx, "mail note", "8/310", "Just a note"); err != nil {
		t.Fatalf("mail note without status: %v", err)
	}
	if !sent[len(sent)-1].Get("status").IsNull() {
		t.Errorf("expected null status, got %v", sent[len(sent)-1].Get("status"))
	}

	// Unknown status returns usage error
	if err := invoke(ctx, "mail note", "8/310", "Bad", "--status", "bogus"); api.KindOf(err) != api.Usage {
		t.Errorf("unknown status: got %v, want usage error", err)
	}

	// mail notes lists status and notes (including status-only notes without blank body lines)
	out.Reset()
	if err := invoke(ctx, "mail notes", "8/310"); err != nil {
		t.Fatalf("mail notes: %v", err)
	}
	gotNotes := out.String()
	if !strings.Contains(gotNotes, "Status: waiting on other") || !strings.Contains(gotNotes, "Opgepakt door Domein Eilers") || !strings.Contains(gotNotes, "Claude for Sem") || !strings.Contains(gotNotes, "[waiting on other] [note 10]") {
		t.Errorf("mail notes output:\n%s", gotNotes)
	}
	if strings.HasSuffix(gotNotes, "\n\n") {
		t.Errorf("status-only note should not print a trailing blank line:\n%q", gotNotes)
	}

	// mail notes --json outputs API JSON directly
	out.Reset()
	jsonCtx := command.NewCtx(&config.Config{}, &out, true, "test")
	jsonCtx.SetAPI(fake)
	if err := invoke(jsonCtx, "mail notes", "8/310"); err != nil {
		t.Fatalf("mail notes --json: %v", err)
	}
	if !strings.Contains(out.String(), `"thread_key": "<310@example.com>"`) {
		t.Errorf("mail notes --json output:\n%s", out.String())
	}

	// mail show prints status at top and notes at bottom
	out.Reset()
	if err := invoke(ctx, "mail show", "8/310"); err != nil {
		t.Fatalf("mail show: %v", err)
	}
	shown := out.String()
	statusIdx := strings.Index(shown, "picked up")
	notesIdx := strings.Index(shown, "Notes (1):")
	if statusIdx < 0 || notesIdx < 0 || statusIdx > notesIdx {
		t.Errorf("mail show missing status at top or notes at bottom:\n%s", shown)
	}

	// mail list prints status chip in the conversation row
	out.Reset()
	if err := invoke(ctx, "mail list", "8"); err != nil {
		t.Fatalf("mail list: %v", err)
	}
	if !strings.Contains(out.String(), "[picked up]") {
		t.Errorf("mail list missing status chip:\n%s", out.String())
	}

	// Stale status shows "(new reply)" in mail list, mail show and mail notes
	staleResponses := `{
  "/tools": [{"id": 8, "name": "Mail", "type": "mail"}],
  "/tools/8/mails": {
    "account": {"email_address": "sem@example.com"},
    "folder": "inbox",
    "page": 1,
    "total_pages": 1,
    "total_count": 1,
    "counts": {"inbox_unread": 1, "drafts": 0, "trash": 0},
    "folders": ["inbox"],
    "custom_folders": [],
    "conversations": [
      {
        "id": 310,
        "from": "Ann",
        "subject": "Fix DNS",
        "sent_at": "2026-10-05T09:15:00Z",
        "read": false,
        "messages_count": 2,
        "status": "waiting_on_other",
        "status_stale": true
      }
    ]
  },
  "/tools/8/mails/310": {
    "id": 310,
    "thread_id": "<310@example.com>",
    "subject": "Fix DNS",
    "status": "waiting_on_other",
    "status_stale": true,
    "account": {"email_address": "sem@example.com"},
    "messages": [
      {
        "id": 310,
        "subject": "Fix DNS",
        "from_name": "Ann",
        "from_address": "ann@example.com",
        "to": ["sem@example.com"],
        "cc": [],
        "sent_at": "2026-10-05T09:15:00Z",
        "read": false,
        "folder": "INBOX",
        "body": "Follow-up reply.",
        "attachments": [],
        "calendar_invites": [],
        "url": "https://dobase.test/tools/8/mails/310"
      }
    ],
    "notes": [
      {"id": 9, "body": "Waiting on Ann", "status": "waiting_on_other", "by": "Claude for Sem", "created_at": "2026-10-05T09:05:00Z"}
    ]
  },
  "/tools/8/mails/310/notes": {
    "mail_id": 310,
    "thread_key": "<310@example.com>",
    "status": "waiting_on_other",
    "status_stale": true,
    "notes": [
      {"id": 9, "body": "Waiting on Ann", "status": "waiting_on_other", "by": "Claude for Sem", "created_at": "2026-10-05T09:05:00Z"}
    ]
  }
}`
	staleFake := newFakeAPI(staleResponses, nil)
	staleCtx := command.NewCtx(&config.Config{}, &out, false, "test")
	staleCtx.SetAPI(staleFake)

	out.Reset()
	if err := invoke(staleCtx, "mail list", "8"); err != nil {
		t.Fatalf("mail list stale: %v", err)
	}
	if !strings.Contains(out.String(), "[waiting on other (new reply)]") {
		t.Errorf("mail list stale missing (new reply):\n%s", out.String())
	}

	out.Reset()
	if err := invoke(staleCtx, "mail show", "8/310"); err != nil {
		t.Fatalf("mail show stale: %v", err)
	}
	if !strings.Contains(out.String(), "waiting on other (new reply)") {
		t.Errorf("mail show stale missing (new reply):\n%s", out.String())
	}

	out.Reset()
	if err := invoke(staleCtx, "mail notes", "8/310"); err != nil {
		t.Fatalf("mail notes stale: %v", err)
	}
	if !strings.Contains(out.String(), "Status: waiting on other (new reply)") {
		t.Errorf("mail notes stale missing (new reply):\n%s", out.String())
	}
}
