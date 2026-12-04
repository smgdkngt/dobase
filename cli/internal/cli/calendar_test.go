package cli

import (
	"bytes"
	"os"
	"strings"
	"testing"

	"github.com/smgdkngt/dobase/cli/internal/api"
	"github.com/smgdkngt/dobase/cli/internal/command"
	"github.com/smgdkngt/dobase/cli/internal/config"
)

const calendarResponses = `{
	"/tools": [{"id": 22, "name": "Family", "type": "calendar"}, {"id": 19, "name": "Stuff", "type": "files"}],
	"/tools/22/calendar": {"calendars": [{"id": 3, "name": "Work"}, {"id": 4, "name": "Home"}]},
	"/tools/22/calendar/events/5": {"id": 5, "all_day": false, "recurring": false,
		"starts_at": "2026-10-01T09:00:00+02:00", "ends_at": "2026-10-01T09:45:00+02:00"},
	"/tools/22/calendar/events/6": {"id": 6, "all_day": true, "recurring": true,
		"starts_at": "2026-10-03T00:00:00+02:00", "ends_at": "2026-10-05T23:59:59+02:00"},
	"/tools/19/files/items/7": {"id": 7, "name": "../../etc/report.pdf", "file_size": 42},
	"/tools/19/files/items/8": {"id": 8, "name": "film.mov", "file_size": 2048},
	"/tools/19/files": {"url": "https://dobase.test/tools/19/files?folder_id=5", "folder": {"id": 5, "name": "Photos", "parent_id": 1},
		"breadcrumbs": [{"id": 1, "name": "Brand", "parent_id": null}], "folders": [{"id": 6, "name": "Launch"}],
		"files": [{"id": 7, "name": "a.png"}, {"id": 8, "name": "b.png"}]},
	"/tools/19/files/folders/5/share": {"url": "https://dobase.test/s/abc", "expires_at": "2026-10-01T00:00:00.000Z",
		"password_protected": true, "download_count": 1}
}`

func calendarCtx(sent *[]api.Value) (*command.Ctx, *bytes.Buffer) {
	var out bytes.Buffer
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(newFakeAPI(calendarResponses, sent))
	return ctx, &out
}

func TestEventTimesAreSentAsWallClockTimes(t *testing.T) {
	for _, c := range []struct {
		args []string
		want string
	}{
		{[]string{"--start", "2026-10-01 14:30"},
			`{"all_day":false,"ends":"2026-10-01 15:30","starts":"2026-10-01 14:30","title":"Meet","tool_id":22}`},
		{[]string{"--start", "2026-10-01T9:05", "--duration", "1H30m"},
			`{"all_day":false,"ends":"2026-10-01 10:35","starts":"2026-10-01 09:05","title":"Meet","tool_id":22}`},
		// The night the clocks go back in Europe still has three hours in three hours.
		{[]string{"--start", "2026-10-25 01:30", "--duration", "3h"},
			`{"all_day":false,"ends":"2026-10-25 04:30","starts":"2026-10-25 01:30","title":"Meet","tool_id":22}`},
		{[]string{"--start", "2026-10-31 23:30", "--end", "2026-11-01 00:15"},
			`{"all_day":false,"ends":"2026-11-01 00:15","starts":"2026-10-31 23:30","title":"Meet","tool_id":22}`},
		{[]string{"--start", "2026-10-01", "--all-day"},
			`{"all_day":true,"ends":"2026-10-01 23:59:59","starts":"2026-10-01 00:00","title":"Meet","tool_id":22}`},
		{[]string{"--start", "2026-12-30", "--end", "2027-01-02", "--all-day", "--calendar", "home"},
			`{"all_day":true,"calendar":"4","ends":"2027-01-02 23:59:59","starts":"2026-12-30 00:00","title":"Meet","tool_id":22}`},
	} {
		var sent []api.Value
		ctx, _ := calendarCtx(&sent)
		if err := invoke(ctx, "event create", append([]string{"22", "Meet"}, c.args...)...); err != nil {
			t.Errorf("%v: %v", c.args, err)
			continue
		}
		if got := sent[0].JSON(); got != c.want {
			t.Errorf("%v: sent %s", c.args, got)
		}
	}
}

func TestEventUpdatesKeepWhatIsNotGiven(t *testing.T) {
	for _, c := range []struct {
		args []string
		want string
	}{
		// A new start keeps the length; a new end or duration keeps the start.
		{[]string{"22/5", "--start", "2026-10-02 11:00"}, `{"all_day":false,"appointment_id":5,"ends":"2026-10-02 11:45","starts":"2026-10-02 11:00","tool_id":22}`},
		{[]string{"22/5", "--duration", "2h"}, `{"all_day":false,"appointment_id":5,"ends":"2026-10-01 11:00","tool_id":22}`},
		{[]string{"22/5", "--all-day"}, `{"all_day":true,"appointment_id":5,"ends":"2026-10-01 23:59:59","starts":"2026-10-01 00:00","tool_id":22}`},
		// An all-day event stays all day when only dates are given, and keeps its days.
		{[]string{"22/6", "--start", "2026-10-10"}, `{"all_day":true,"appointment_id":6,"ends":"2026-10-12 23:59:59","starts":"2026-10-10 00:00","tool_id":22}`},
		{[]string{"22/6", "--end", "2026-10-10"}, `{"all_day":true,"appointment_id":6,"ends":"2026-10-10 23:59:59","tool_id":22}`},
		{[]string{"22/6", "--start", "2026-10-10 10:00"}, `{"all_day":false,"appointment_id":6,"ends":"2026-10-10 11:00","starts":"2026-10-10 10:00","tool_id":22}`},
		{[]string{"22/6", "--repeat-count", "4"}, `{"appointment_id":6,"repeat_count":4,"repeat_ends":"count","tool_id":22}`},
		{[]string{"22/5", "--repeat", "weekly", "--repeat-until", "2026-12-01"},
			`{"appointment_id":5,"repeat":"weekly","repeat_ends":"until","repeat_until":"2026-12-01","tool_id":22}`},
		{[]string{"22/5", "--repeat", "daily"}, `{"appointment_id":5,"repeat":"daily","repeat_ends":"never","tool_id":22}`},
		{[]string{"22/6", "--repeat", "none"}, `{"appointment_id":6,"repeat":"none","tool_id":22}`},
		// Alerts are sent as they were written, for the server to read against the start; none takes them away.
		{[]string{"22/5", "--reminder", "1d@17:00", "--reminder", "75m"}, `{"appointment_id":5,"reminders":["1d@17:00","75m"],"tool_id":22}`},
		{[]string{"22/5", "--no-reminders"}, `{"appointment_id":5,"reminders":[],"tool_id":22}`},
		{[]string{"22/6", "--occurrence", "2026-10-10", "--title", "Only this"}, `{"appointment_id":6,"occurrence":"2026-10-10","title":"Only this","tool_id":22}`},
	} {
		var sent []api.Value
		ctx, _ := calendarCtx(&sent)
		if err := invoke(ctx, "event update", c.args...); err != nil {
			t.Errorf("%v: %v", c.args, err)
			continue
		}
		if got := sent[0].JSON(); got != c.want {
			t.Errorf("%v: sent %s", c.args, got)
		}
	}
}

func TestEventInputIsCheckedBeforeAnythingIsSent(t *testing.T) {
	for _, c := range []struct {
		args []string
		want string
	}{
		{[]string{"event create", "22", "Meet"}, "--start is required. See `dobase help event`."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01"}, `--start needs a time, like "2026-10-01 14:30", or add --all-day.`},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 24:00"}, `--start has an invalid time: "2026-10-01 24:00".`},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 12:5"}, `--start expects "YYYY-MM-DD HH:MM", got "2026-10-01 12:5".`},
		{[]string{"event create", "22", "Meet", "--start", "Friday 10:00"}, `--start expects "YYYY-MM-DD HH:MM", got "Friday 10:00".`},
		{[]string{"event create", "22", "Meet", "--start", "2026-02-30 10:00"}, `Expected a date like 2026-10-01, today or tomorrow; got "2026-02-30".`},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--end", "2026-10-01 09:00"}, "--end is before the start."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--end", "2026-10-01 11:00", "--duration", "1h"}, "Use --end or --duration, not both."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01", "--all-day", "--duration", "1h"}, "--duration doesn't work for all-day events. Use --end DATE."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-05", "--all-day", "--end", "2026-10-01"}, "--end is before the start."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--repeat", "hourly"}, "--repeat must be one of: daily, weekly, monthly, yearly, none"},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--repeat-count", "3"}, "--repeat-until and --repeat-count need --repeat."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--repeat", "none", "--repeat-count", "3"}, "--repeat none can't have --repeat-until or --repeat-count."},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--repeat", "daily", "--repeat-count", "0"}, `--repeat-count expects a positive number, got "0".`},
		{[]string{"event create", "22", "Meet", "--start", "2026-10-01 10:00", "--repeat", "daily", "--repeat-until", "2026-11-01", "--repeat-count", "2"}, "Use --repeat-until or --repeat-count, not both."},
		{[]string{"event update", "22/5", "--repeat-count", "3"}, "Event 22/5 doesn't repeat. Add --repeat FREQUENCY."},
		{[]string{"event update", "22/5"}, "Nothing to update. See `dobase help event`."},
		{[]string{"event list", "22", "--to", "2026-10-01", "--days", "3"}, "Use --to or --days, not both."},
		{[]string{"event list", "22", "--days", "-1"}, `--days expects a positive number, got "-1".`},
	} {
		var sent []api.Value
		ctx, _ := calendarCtx(&sent)
		err := invoke(ctx, c.args[0], c.args[1:]...)
		if api.KindOf(err) != api.Usage || err.Error() != c.want {
			t.Errorf("%v: got %v", c.args, err)
		}
		if len(sent) > 0 {
			t.Errorf("%v: sent %v", c.args, sent)
		}
	}
}

func TestDurationsAreHoursAndMinutes(t *testing.T) {
	for duration, end := range map[string]string{"30m": "10:30", "1h": "11:00", "1h30m": "11:30", " 2H ": "12:00", "1h0m": "11:00", "90m": "11:30"} {
		var sent []api.Value
		ctx, _ := calendarCtx(&sent)
		if err := invoke(ctx, "event create", "22", "Meet", "--start", "2026-10-01 10:00", "--duration", duration); err != nil {
			t.Errorf("%q: %v", duration, err)
		} else if got := sent[0].Get("ends").S(); got != "2026-10-01 "+end {
			t.Errorf("%q: ends %s", duration, got)
		}
	}
	for _, duration := range []string{"90", "0m", "h30m", "1h2h", "m", "-1h", "1.5h", ""} {
		var sent []api.Value
		ctx, _ := calendarCtx(&sent)
		err := invoke(ctx, "event create", "22", "Meet", "--start", "2026-10-01 10:00", "--duration", duration)
		if err == nil || !strings.HasPrefix(err.Error(), "--duration expects a length like 30m, 1h or 1h30m, got ") {
			t.Errorf("%q: got %v", duration, err)
		}
	}
}

func TestFileDownloadsKeepOnlyTheLastPartOfTheName(t *testing.T) {
	t.Chdir(t.TempDir())
	var sent []api.Value
	ctx, out := calendarCtx(&sent)

	if err := invoke(ctx, "file download", "19/7"); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile("report.pdf"); err != nil || string(data) != "data from /tools/19/files/items/7/download" {
		t.Errorf("saved %q, %v", data, err)
	}
	if want := "Downloaded ../../etc/report.pdf (42 B) to report.pdf.\n"; out.String() != want {
		t.Errorf("out %q", out.String())
	}

	err := invoke(ctx, "file download", "19/7")
	if err == nil || err.Error() != "report.pdf already exists. Use --force to overwrite it." {
		t.Errorf("got %v", err)
	}
	if err := invoke(ctx, "file download", "19/7", "--force"); err != nil {
		t.Error(err)
	}

	if err := os.Mkdir("saved", 0o755); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	if err := invoke(ctx, "file download", "19/7", "--output", "./saved"); err != nil || !strings.HasSuffix(out.String(), "to ./saved/report.pdf.\n") {
		t.Errorf("out %q, %v", out.String(), err)
	}
	if err := invoke(ctx, "file download", "19/7", "--output", "missing/x.pdf"); err == nil || err.Error() != "missing is not a directory." {
		t.Errorf("got %v", err)
	}
}

func TestADownloadThatCameUpShortFailsAndLeavesNoFile(t *testing.T) {
	t.Chdir(t.TempDir())
	var sent []api.Value
	ctx, out := calendarCtx(&sent)

	// The fake sends 42 bytes of a file the API says is 2048 bytes long
	err := invoke(ctx, "file download", "19/8")
	if err == nil || err.Error() != "Download failed: film.mov came in at 42 of 2048 bytes. Try again." {
		t.Errorf("got %v, out %q", err, out.String())
	}
	if _, err := os.Stat("film.mov"); !os.IsNotExist(err) {
		t.Errorf("the cut-off file is still there: %v", err)
	}
}

func TestAFailedCalendarSyncFailsWithJSONToo(t *testing.T) {
	for _, json := range []bool{false, true} {
		var sent []api.Value
		var out bytes.Buffer
		ctx := command.NewCtx(&config.Config{}, &out, json, "test")
		// The fake answers the sync with something that isn't "synced" or "syncing"
		ctx.SetAPI(newFakeAPI(calendarResponses, &sent))

		err := invoke(ctx, "calendar sync", "family")
		if err == nil || api.KindOf(err) != api.Failed || !strings.Contains(err.Error(), "Syncing Family (calendar 22) failed") {
			t.Errorf("json %v: %v", json, err)
		}
		if json && !strings.Contains(out.String(), `"id": 400`) {
			t.Errorf("the status wasn't printed: %q", out.String())
		}
	}
}

func TestFolderShowSaysWhatIsInItAndWhetherItIsShared(t *testing.T) {
	var sent []api.Value
	var out bytes.Buffer
	fake := newFakeAPI(calendarResponses, &sent)
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	if err := invoke(ctx, "folder show", "stuff/5"); err != nil {
		t.Fatal(err)
	}
	want := `Photos (folder 19/5)
Inside:     Stuff / Brand
Holds:      1 folder, 2 files
URL:        https://dobase.test/tools/19/files?folder_id=5
Shared:     https://dobase.test/s/abc (expires 2026-10-01, password protected, downloaded 1 time)
`
	if out.String() != want {
		t.Errorf("out %q", out.String())
	}

	// A folder without a link: folder_share answers nothing for it
	out.Reset()
	ctx.JSON = true
	fake.responses = fake.responses.With("/tools/19/files/folders/5/share", nil)
	if err := invoke(ctx, "folder show", "19/5"); err != nil {
		t.Fatal(err)
	}
	if shown := api.MustParse(out.String()); shown.Get("name").S() != "Photos" || !shown.Has("share") || !shown.Get("share").IsNull() || shown.Get("shared").Truthy() {
		t.Errorf("out %s", out.String())
	}

	fake.errors = map[string]error{"/tools/19/files/folders/5/share": api.Failf("Could not reach the server")}
	if err := invoke(ctx, "folder show", "19/5"); err == nil || err.Error() != "Could not reach the server" {
		t.Errorf("got %v", err)
	}
}

func TestEventDeleteOccurrenceSendsOccurrence(t *testing.T) {
	var sent []api.Value
	ctx, _ := calendarCtx(&sent)
	if err := invoke(ctx, "event delete", "22/6", "--occurrence", "2026-10-10"); err != nil {
		t.Fatal(err)
	}
	want := `{"appointment_id":6,"confirm":true,"occurrence":"2026-10-10","tool_id":22}`
	if got := sent[0].JSON(); got != want {
		t.Errorf("sent %s, want %s", got, want)
	}
}

func TestEventRespondAcceptsAndDeclinesInvitations(t *testing.T) {
	var sent []api.Value
	ctx, out := calendarCtx(&sent)

	if err := invoke(ctx, "event respond", "family", "42", "accept", "--calendar", "work"); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "event respond", "family", "43", "decline"); err != nil {
		t.Fatal(err)
	}
	if got := sent[0].JSON(); got != `{"calendar":"3","invite_id":42,"response":"accept","tool_id":22}` {
		t.Errorf("accept sent %s", got)
	}
	if got := sent[1].JSON(); got != `{"invite_id":43,"response":"decline","tool_id":22}` {
		t.Errorf("decline sent %s", got)
	}
	if !strings.Contains(out.String(), "Accepted invitation 42") || !strings.Contains(out.String(), "Declined invitation 43") {
		t.Errorf("out %q", out.String())
	}

	if err := invoke(ctx, "event respond", "family", "nope", "accept"); api.KindOf(err) != api.Usage {
		t.Errorf("bad invite: %v", err)
	}
	if err := invoke(ctx, "event respond", "family", "42", "maybe"); api.KindOf(err) != api.Usage {
		t.Errorf("bad response: %v", err)
	}
	if err := invoke(ctx, "event respond", "family", "42", "decline", "--calendar", "work"); api.KindOf(err) != api.Usage {
		t.Errorf("calendar with decline: %v", err)
	}
}

func TestFileDownloadOutputDashWritesToStdout(t *testing.T) {
	t.Chdir(t.TempDir())
	var sent []api.Value
	ctx, out := calendarCtx(&sent)

	if err := invoke(ctx, "file download", "19/7", "--output", "-"); err != nil {
		t.Fatal(err)
	}
	if got := out.String(); got != "data from /tools/19/files/items/7/download" {
		t.Errorf("stdout %q", got)
	}
	if _, err := os.Stat("-"); !os.IsNotExist(err) {
		t.Errorf("created a file named -: %v", err)
	}

	out.Reset()
	if err := invoke(ctx, "folder download", "19/5", "--output", "-"); err != nil {
		t.Fatal(err)
	}
	if got := out.String(); got != "data from /tools/19/files/folders/5/download" {
		t.Errorf("folder stdout %q", got)
	}
	if _, err := os.Stat("-"); !os.IsNotExist(err) {
		t.Errorf("folder download created a file named -: %v", err)
	}

	ctx.JSON = true
	if err := invoke(ctx, "file download", "19/7", "--output", "-"); api.KindOf(err) != api.Usage {
		t.Errorf("--json with --output -: %v", err)
	}

	ctx.JSON = false
	out.Reset()
	if err := invoke(ctx, "file download", "19/8", "--output", "-"); err == nil || !strings.Contains(err.Error(), "came in at 42 of 2048 bytes") {
		t.Errorf("short stdout download: %v", err)
	}
}

func TestFileCommandsResolveFolderNamesAndPaths(t *testing.T) {
	responses := `{
  "/tools": [{"id": 19, "name": "Stuff", "type": "files"}],
  "/tools/19/files": {
    "url": "https://dobase.test/tools/19/files",
    "folders": [
      {"id": 5, "name": "Photos"},
      {"id": 6, "name": "Documents"},
      {"id": 7, "name": "Project A"},
      {"id": 8, "name": "Project B"}
    ],
    "files": []
  },
  "/tools/19/files?folder_id=6": {
    "url": "https://dobase.test/tools/19/files?folder_id=6",
    "folder": {"id": 6, "name": "Documents"},
    "breadcrumbs": [],
    "folders": [{"id": 9, "name": "Receipts"}],
    "files": []
  }
}`
	var sent []api.Value
	var out bytes.Buffer
	fake := newFakeAPI(responses, &sent)
	ctx := command.NewCtx(&config.Config{}, &out, false, "test")
	ctx.SetAPI(fake)

	if err := invoke(ctx, "file move", "19/7", "Photos"); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "file move", "19/7", "Documents/Receipts"); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "folder create", "stuff", "2026", "--parent", "doc"); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "folder move", "19/5", "Documents"); err != nil {
		t.Fatal(err)
	}
	if err := invoke(ctx, "file list", "stuff", "Documents/Receipts"); err != nil {
		t.Fatal(err)
	}

	want := []string{
		`{"file_id":7,"to_folder_id":5,"tool_id":19}`,
		`{"file_id":7,"to_folder_id":9,"tool_id":19}`,
		`{"name":"2026","parent_id":6,"tool_id":19}`,
		`{"folder_id":5,"to_folder_id":6,"tool_id":19}`,
	}
	for i, w := range want {
		if got := sent[i].JSON(); got != w {
			t.Errorf("sent[%d] = %s, want %s", i, got, w)
		}
	}

	if err := invoke(ctx, "file move", "19/7", "Project"); err == nil || !strings.Contains(err.Error(), "matches several folders") {
		t.Errorf("ambiguous folder: %v", err)
	}
	if err := invoke(ctx, "file move", "19/7", "Nope"); err == nil || !strings.Contains(err.Error(), `No folder matches "Nope"`) {
		t.Errorf("missing folder: %v", err)
	}
}
