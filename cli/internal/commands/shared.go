package commands

import (
	"errors"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"

	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

// showDetails prints the description, comments and attachments of a card or todo.
func showDetails(ctx *Ctx, record api.Value) {
	if description := record.Get("description").S(); !isBlank(description) {
		ctx.Blank()
		ctx.Say("Description:")
		ctx.Paragraph(description, 2)
	}

	comments := record.Get("comments").Items()
	ctx.Blank()
	ctx.Sayf("Comments (%d):", len(comments))
	for _, comment := range comments {
		ctx.Sayf("  %s · %s%s [comment %s]", Poster(comment, "Former member"), Moment(comment.Get("created_at")),
			If(comment.Get("edited_at").Truthy(), " (edited)"), comment.Get("id").S())
		ctx.Paragraph(comment.Get("body").S(), 4)
	}

	activities := record.Get("activities").Items()
	if len(activities) > 0 {
		ctx.Blank()
		total := record.Get("activities_count").Int()
		if total > int64(len(activities)) {
			ctx.Sayf("Activity (%d of %d):", len(activities), total)
		} else {
			ctx.Sayf("Activity (%d):", len(activities))
		}
		for _, activity := range activities {
			ctx.Sayf("  %s · %s", formatActivity(activity), Moment(activity.Get("created_at")))
		}
	}

	attachments := record.Get("attachments").Items()
	if len(attachments) > 0 {
		ctx.Blank()
		ctx.Sayf("Attachments (%d):", len(attachments))
		var rows [][]string
		for _, attachment := range attachments {
			id := ""
			if !attachment.Get("id").IsNull() {
				id = "[attachment " + attachment.Get("id").S() + "]"
			}
			rows = append(rows, []string{attachment.Get("filename").S(), Bytes(attachment.Get("file_size")), id, attachment.Get("download_url").S()})
		}
		ctx.Table(rows, 2)
	}
}

func formatActivity(activity api.Value) string {
	actor := activity.Get("user", "name").S()
	detail := activity.Get("detail").S()
	switch activity.Get("kind").S() {
	case "created":
		if actor != "" && detail != "" {
			return actor + " created this card in " + detail
		}
		if detail != "" {
			return "Created in " + detail
		}
		if actor != "" {
			return actor + " created this card"
		}
		return "Created"
	case "moved":
		if actor != "" && detail != "" {
			return actor + " moved this to " + detail
		}
		if detail != "" {
			return "Moved to " + detail
		}
		return "Moved"
	case "archived":
		if actor != "" {
			return actor + " archived this card"
		}
		return "Archived"
	case "unarchived":
		if actor != "" {
			return actor + " restored this card"
		}
		return "Restored"
	case "assigned":
		if actor != "" && detail != "" {
			return actor + " assigned this to " + detail
		}
		if detail != "" {
			return "Assigned to " + detail
		}
		return "Assigned"
	case "unassigned":
		if actor != "" {
			return actor + " unassigned this card"
		}
		return "Unassigned"
	default:
		return activity.Get("kind").S()
	}
}

func editComment(ctx *Ctx, tool string, args map[string]any, comment, body, label string) error {
	if !IsDigits(comment) {
		return api.Usagef("Expected a comment id like 77, got %s. `show` prints them as [comment ID].", Quoted(comment))
	}
	id, _ := strconv.ParseInt(comment, 10, 64)
	args["comment_id"] = id
	args["text"] = body
	args["html"] = true
	updated, err := ctx.Call(tool, args)
	if err != nil {
		return err
	}
	return ctx.Output(updated, func() error {
		ctx.Sayf("Edited comment %s on %s.", comment, label)
		return nil
	})
}

// deleteComment deletes a comment, by the id `show` prints, with tool (card_uncomment,
// todo_uncomment) and what it was on in args. label is what it was on: "card 12/104".
func deleteComment(ctx *Ctx, tool string, args map[string]any, comment, label string) error {
	if !IsDigits(comment) {
		return api.Usagef("Expected a comment id like 77, got %s. `show` prints them as [comment ID].", Quoted(comment))
	}
	id, _ := strconv.ParseInt(comment, 10, 64)
	args["comment_id"] = id
	args["confirm"] = true
	if _, err := ctx.Call(tool, args); err != nil {
		return err
	}
	return ctx.Output(api.Null, func() error {
		ctx.Sayf("Deleted comment %s from %s.", comment, label)
		return nil
	})
}

func deleteAttachment(ctx *Ctx, tool string, args map[string]any, attachment, label string) error {
	if !IsDigits(attachment) {
		return api.Usagef("Expected an attachment id like 3, got %s. `show` prints them as [attachment ID].", Quoted(attachment))
	}
	id, _ := strconv.ParseInt(attachment, 10, 64)
	args["attachment_id"] = id
	args["confirm"] = true
	if _, err := ctx.Call(tool, args); err != nil {
		return err
	}
	return ctx.Output(api.Null, func() error {
		ctx.Sayf("Deleted attachment %s from %s.", attachment, label)
		return nil
	})
}

func attachmentFlags() []Flag {
	return []Flag{
		F("save", "DIR", "Download every attachment into DIR"),
		F("name", "FILENAME", "Only this attachment (into the current directory unless --save)"),
		Switch("force", "Overwrite existing files"),
	}
}

func handleAttachments(ctx *Ctx, args *Args, attachments []api.Value, ref, description string) error {
	chosen := attachments

	if name, ok := args.Flag("name"); ok {
		var exact, loose []api.Value
		for _, attachment := range chosen {
			if attachment.Get("filename").S() == name {
				exact = append(exact, attachment)
			}
			if equalFoldASCII(attachment.Get("filename").S(), name) {
				loose = append(loose, attachment)
			}
		}
		chosen = exact
		if len(exact) == 0 {
			chosen = loose
		}
		if len(chosen) == 0 {
			var names []string
			for _, attachment := range attachments {
				names = append(names, Quoted(attachment.Get("filename").S()))
			}
			list := "none"
			if len(names) > 0 {
				list = strings.Join(names, ", ")
			}
			return api.Failf("%s has no attachment called %s. It has: %s.", ref, Quoted(name), list)
		}
	}

	if !args.Any("save", "name") {
		return ctx.Output(api.Of(chosen), func() error {
			if len(chosen) == 0 {
				ctx.Sayf("%s has no attachments.", description)
			}
			var rows [][]string
			for _, attachment := range chosen {
				rows = append(rows, []string{attachment.Get("filename").S(), Bytes(attachment.Get("file_size"))})
			}
			ctx.Table(rows, 0)
			return nil
		})
	}

	if len(chosen) == 0 {
		return api.Failf("%s has no attachments.", description)
	}
	for _, attachment := range chosen {
		if attachment.Get("download_url").IsNull() {
			return api.Failf("%s isn't stored in Dobase (too big when it was synced).", Quoted(attachment.Get("filename").S()))
		}
	}
	directory, ok := args.Flag("save")
	if !ok {
		directory = "."
	}
	if info, err := os.Stat(directory); err != nil || !info.IsDir() {
		return api.Failf("%s is not a directory.", directory)
	}

	force := args.On("force")
	var destinations []string
	for _, attachment := range chosen {
		destination := unusedPath(directory, attachmentFilename(attachment.Get("filename").S()), destinations)
		if _, err := os.Lstat(destination); err == nil && !force {
			return api.Failf("%s already exists. Use --force to overwrite it.", destination)
		}
		destinations = append(destinations, destination)
	}

	server, err := ctx.API()
	if err != nil {
		return err
	}
	var saved []api.Value
	for i, attachment := range chosen {
		if err := saveAttachment(server, attachment.Get("download_url").S(), destinations[i], force); err != nil {
			return err
		}
		saved = append(saved, api.Object("id", attachment.Get("id"), "filename", attachment.Get("filename"),
			"file_size", attachment.Get("file_size"), "path", destinations[i]))
	}
	return ctx.Output(api.Of(saved), func() error {
		for _, file := range saved {
			ctx.Sayf("Saved %s (%s) to %s.", file.Get("filename").S(), Bytes(file.Get("file_size")), file.Get("path").S())
		}
		return nil
	})
}

func saveAttachment(server api.API, url, destination string, force bool) error {
	if force {
		_, err := server.Download(url, destination)
		return err
	}
	file, err := os.OpenFile(destination, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o666)
	if err != nil {
		if errors.Is(err, os.ErrExist) {
			return api.Failf("%s already exists. Use --force to overwrite it.", destination)
		}
		return api.PathError(destination, err)
	}
	_, _, err = server.DownloadTo(url, file)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		os.Remove(destination)
		return err
	}
	return nil
}

func attachmentFilename(name string) string {
	name = strings.TrimSpace(name[strings.LastIndexAny(name, "/\\")+1:])
	if strings.ReplaceAll(name, ".", "") == "" {
		return "attachment"
	}
	return name
}

func unusedPath(directory, name string, taken []string) string {
	stem, extension := name, ""
	if dot := strings.LastIndex(name, "."); dot > 0 {
		stem, extension = name[:dot], name[dot:]
	}
	if !strings.HasSuffix(directory, "/") {
		directory += "/"
	}
	for number := 1; ; number++ {
		candidate := name
		if number > 1 {
			candidate = fmt.Sprintf("%s (%d)%s", stem, number, extension)
		}
		if path := directory + candidate; !slices.Contains(taken, path) {
			return path
		}
	}
}

func positionArg(value string) (int64, error) {
	n, err := strconv.ParseInt(strings.TrimSpace(value), 10, 64)
	if err != nil || n <= 0 {
		return 0, api.Usagef("POSITION expects a positive number (1 = first), got %s.", Quoted(value))
	}
	return n, nil
}

// position turns "3" (1 = top) into a tool's position, which counts the same way.
func position(text string) int64 {
	n, _ := strconv.ParseInt(strings.TrimSpace(text), 10, 64)
	return max(n, 1)
}

func richTextArgs(ctx *Ctx, value string, html, markdown bool) (string, string, error) {
	if html && markdown {
		return "", "", api.Usagef("Use either --html or --markdown, not both.")
	}
	if markdown {
		text, err := ctx.Text(value)
		return text, "markdown", err
	}
	text, err := ctx.RichText(value, html)
	return text, "html", err
}

// asToolArgs turns a card's or todo's attributes, as the API names them, into
// what card_create, card_update, todo_create and todo_update take: the text is
// HTML already, and what clears a field is "none".
func asToolArgs(attributes map[string]any) map[string]any {
	args := map[string]any{}
	none := func(value any) any {
		if v, ok := value.(api.Value); ok {
			if v.IsNull() {
				return "none"
			}
			return v.S()
		}
		if value == nil || value == "" {
			return "none"
		}
		return value
	}
	formatKey := "html"
	if f, ok := attributes["description_format"].(string); ok && f != "" {
		formatKey = f
	}
	for name, value := range attributes {
		switch name {
		case "description":
			args["description"], args[formatKey] = value, true
		case "description_format":
		case "due_date":
			args["due"] = none(value)
		case "assigned_user_id":
			args["assignee"] = none(value)
		case "color", "recurrence_rule":
			key := map[string]string{"color": "color", "recurrence_rule": "repeat"}[name]
			args[key] = none(value)
		default:
			args[name] = value
		}
	}
	return args
}

// toolArgs are a tool's arguments, leaving out what wasn't given (null).
func toolArgs(pairs ...any) map[string]any {
	args := map[string]any{}
	for i := 0; i+1 < len(pairs); i += 2 {
		if value, ok := pairs[i+1].(api.Value); ok && value.IsNull() {
			continue
		}
		if pairs[i+1] == nil {
			continue
		}
		args[pairs[i].(string)] = pairs[i+1]
	}
	return args
}

// attachFiles uploads each file as an attachment to path, one request per file.
func attachFiles(ctx *Ctx, path string, files []string, label string) error {
	var missing []string
	for _, file := range files {
		if info, err := os.Stat(file); err != nil || !info.Mode().IsRegular() {
			missing = append(missing, file)
		}
	}
	if len(missing) > 0 {
		return api.Usagef("No such file: %s", strings.Join(missing, ", "))
	}

	server, err := ctx.API()
	if err != nil {
		return err
	}
	var attachments []api.Value
	for _, file := range files {
		attachment, err := server.Upload(path, []api.FilePart{{Field: "file", Path: file}}, nil)
		if err != nil {
			return err
		}
		attachments = append(attachments, attachment)
	}
	return ctx.Output(api.Of(attachments), func() error {
		for _, attachment := range attachments {
			ctx.Sayf("Attached %s (%s) to %s.", attachment.Get("filename").S(), Bytes(attachment.Get("file_size")), label)
		}
		return nil
	})
}

// filesToAttach are the files --attach names, as parts of a form under field,
// checked before anything is saved or sent.
func filesToAttach(args *Args, field string) ([]api.FilePart, error) {
	var files []api.FilePart
	for _, path := range args.All("attach") {
		info, err := os.Stat(path)
		if err != nil {
			return nil, api.PathError(path, err)
		}
		if info.IsDir() {
			return nil, api.Failf("%s is a directory. Attach files one by one.", path)
		}
		files = append(files, api.FilePart{Field: field, Path: path})
	}
	return files, nil
}

// findNamed finds a column, list or calendar by id, name, or the start of its
// name. Without a reference ("") it's the first one.
func findNamed(items []api.Value, reference, key, what, plural, owner string) (api.Value, error) {
	if reference == "" {
		if len(items) == 0 {
			return api.Null, api.Failf("%s has no %ss.", owner, what)
		}
		return items[0], nil
	}

	lower := strings.ToLower(reference)
	for _, match := range []func(api.Value) bool{
		func(item api.Value) bool { return item.Get("id").S() == reference },
		func(item api.Value) bool { return strings.ToLower(item.Get(key).S()) == lower },
		func(item api.Value) bool { return strings.HasPrefix(strings.ToLower(item.Get(key).S()), lower) },
	} {
		for _, item := range items {
			if match(item) {
				return item, nil
			}
		}
	}
	names := make([]string, len(items))
	for i, item := range items {
		names[i] = item.Get(key).S()
	}
	return api.Null, api.Failf("No %s matches %s. %s: %s", what, Quoted(reference), plural, strings.Join(names, ", "))
}
