package commands

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

// mailViews are the views `mail list` shows, with their names.
var mailViews = [][2]string{
	{"inbox", "Inbox"}, {"drafts", "Drafts"}, {"starred", "Starred"}, {"sent", "Sent"}, {"archive", "Archive"}, {"junk", "Junk"}, {"trash", "Trash"},
}

const (
	mailTo   = "Recipients, comma-separated"
	mailCc   = "Cc recipients, comma-separated"
	mailBcc  = "Bcc recipients, comma-separated"
	mailBody = "Message (plain text, HTML with --html, or Markdown with --markdown)"
	mailOpen = "Open the saved draft in the Dobase app or your browser, ready to edit and send"
	// The server takes this much per draft
	mailAttach  = "Attach this file; repeat for more (25 MB together)"
	mailQuote   = "The quoted mail as it should go out, not as it was written: HTML with its header line, as a draft's quote_html in `mail show --json` (- reads stdin)"
	mailNoQuote = "Quote nothing below your text"
)

func mail() []*Definition {
	views := make([]string, len(mailViews))
	for i, view := range mailViews {
		views[i] = view[0]
	}
	return []*Definition{
		New("mail list", "List the conversations in a folder (inbox unless --folder)", []string{"TOOL"},
			[]Flag{
				F("folder", "FOLDER", strings.Join(views, ", ")+" or a custom folder"),
				F("search", "QUERY", "Only conversations in this folder that match (mail search looks in every folder)"),
				F("label", "LABEL", "Only conversations in this folder with this label"),
				F("page", "N", "Page (30 conversations per page)"),
			}, listMail),
		New("mail search", "Find conversations in every folder (not the trash or junk unless --folder), best match first; supports from:, to:, label:, has:attachment, is:unread, is:read, is:starred, before:, after:", []string{"TOOL", "[QUERY...]"},
			[]Flag{
				F("folder", "FOLDER", "Only this folder: "+strings.Join(views, ", ")+" or a custom folder"),
				F("from", "SENDER", "Only mail from this name or address"),
				F("to", "RECIPIENT", "Only mail to, cc or bcc this name or address"),
				F("label", "LABEL", "Only conversations with this label"),
				Switch("has-attachment", "Only mail with attachments"),
				Switch("unread", "Only unread mail"),
				Switch("read", "Only read mail"),
				Switch("starred", "Only starred mail"),
				F("before", "DATE", "Only mail sent before DATE (YYYY-MM-DD)"),
				F("after", "DATE", "Only mail sent on or after DATE (YYYY-MM-DD)"),
				Switch("newest", "Newest first instead of best match first"),
				F("page", "N", "Page (30 conversations per page)"),
			}, searchMail),
		New("mail show", "Show a conversation: every message in it, oldest first", []string{"TOOL/MESSAGE"},
			[]Flag{Switch("html", "Print the HTML of each message instead of its text")}, showMail),
		New("mail original", "Fetch the raw RFC 5322 source of a message from the mail server", []string{"TOOL/MESSAGE"},
			[]Flag{
				F("save", "PATH", "Write the .eml file to PATH (a directory uses the message's filename)"),
				Switch("force", "Overwrite an existing file"),
			}, originalMail),
		New("mail note", "Add an internal note (and optional status) to a conversation; note text never leaves Dobase, status syncs as an IMAP keyword when supported",
			[]string{"TOOL/MESSAGE", "TEXT"},
			[]Flag{
				F("status", "STATUS", "Conversation status: picked-up, waiting-on-us, waiting-on-other, done, none (or opgepakt, wacht-op-ons, wacht-op-ander, klaar, geen, clear)"),
			}, addMailNote),
		New("mail notes", "List the internal notes on a conversation", []string{"TOOL/MESSAGE"}, nil, listMailNotes),
		New("mail label", "Add or remove a label (IMAP keyword) on a conversation", []string{"TOOL/MESSAGE", "ACTION", "LABEL"}, nil, labelMail),
		New("mail read", "Mark messages as read, here and on the mail server", []string{"TOOL/MESSAGE..."}, nil, readMail),
		New("mail unread", "Mark messages as unread, here and on the mail server", []string{"TOOL/MESSAGE..."}, nil, unreadMail),
		New("mail star", "Star messages (flagged on the mail server)", []string{"TOOL/MESSAGE..."}, nil, starMail),
		New("mail unstar", "Remove the star from messages", []string{"TOOL/MESSAGE..."}, nil, unstarMail),
		New("mail archive", "Archive messages (moved to the account's archive folder on the server, if it has one)",
			[]string{"TOOL/MESSAGE..."}, []Flag{F("folder", "FOLDER", "The folder the conversations are in, when it isn't the inbox")}, archiveMail),
		New("mail unarchive", "Move archived messages back to the inbox", []string{"TOOL/MESSAGE..."}, nil, unarchiveMail),
		New("mail move", "Move messages to another folder on the mail server: INBOX, Sent or a custom folder",
			[]string{"TOOL/MESSAGE...", "FOLDER"}, []Flag{F("folder", "FOLDER", "The folder the conversations are in, when it isn't the inbox")}, moveMail),
		New("mail trash", "Move messages, with their conversations in the inbox, to the trash on the mail server (nothing is deleted)",
			[]string{"TOOL/MESSAGE..."}, []Flag{F("folder", "FOLDER", "The folder the conversations are in, when it isn't the inbox")}, trashMail),
		New("mail junk", "Move messages, with their conversations, to the junk folder on the mail server",
			[]string{"TOOL/MESSAGE..."}, []Flag{F("folder", "FOLDER", "The folder the conversations are in, when it isn't the inbox")}, junkMail),
		New("mail not-junk", "Move messages in junk, with their conversations there, back to the inbox", []string{"TOOL/MESSAGE..."}, nil, notJunkMail),
		New("mail restore", "Bring messages back from the trash: to the inbox, or to Drafts when it is a draft", []string{"TOOL/MESSAGE..."}, nil, restoreMail),
		New("mail folder create", "Create a folder on the mail server", []string{"TOOL", "NAME"}, nil, createMailFolder),
		New("mail discard", "Discard a saved draft: it moves to the trash, and `mail restore` brings it back", []string{"TOOL/DRAFT"}, nil, discardMailDraft),
		New("mail draft", "Save a new draft (nothing is sent; it is copied to the server's Drafts folder)", []string{"TOOL"},
			[]Flag{
				F("to", "ADDRS", mailTo),
				F("cc", "ADDRS", mailCc),
				F("bcc", "ADDRS", mailBcc),
				F("subject", "TEXT", "Subject"),
				F("body", "TEXT", mailBody),
				Switch("html", "The body is HTML"),
				Switch("markdown", "The body is Markdown"),
				Each("attach", "PATH", mailAttach),
				Switch("open", mailOpen),
			}, draftMail),
		New("mail update", "Change a saved draft: only what you pass changes (attachments are added to the ones it has), and nothing is sent", []string{"TOOL/DRAFT"},
			[]Flag{
				F("to", "ADDRS", mailTo),
				F("cc", "ADDRS", mailCc),
				F("bcc", "ADDRS", mailBcc),
				F("subject", "TEXT", "Subject"),
				F("body", "TEXT", mailBody),
				Switch("html", "The body is HTML"),
				Switch("markdown", "The body is Markdown"),
				F("quote", "HTML", mailQuote),
				Switch("no-quote", mailNoQuote),
				Each("attach", "PATH", mailAttach),
				Switch("open", mailOpen),
			}, updateMailDraft),
		New("mail reply", "Reply to a message, quoting it below your text: saves a draft, or sends real email right away with --send", []string{"TOOL/MESSAGE"},
			[]Flag{
				F("body", "TEXT", "Your reply (plain text, HTML with --html, or Markdown with --markdown)"),
				Switch("all", "Reply to all: cc everyone else on the message"),
				Switch("html", "The body is HTML"),
				Switch("markdown", "The body is Markdown"),
				F("quote", "HTML", mailQuote),
				Switch("no-quote", "Leave the original out of the reply"),
				Each("attach", "PATH", mailAttach),
				Switch("send", "Send it now through the mail server instead of saving a draft"),
				Switch("open", mailOpen),
			}, replyMail),
		New("mail forward", "Forward a message with its attachments: saves a draft, or sends real email right away with --send",
			[]string{"TOOL/MESSAGE"},
			[]Flag{
				F("to", "ADDRS", mailTo),
				F("cc", "ADDRS", mailCc),
				F("body", "TEXT", "A note above the forwarded message (plain text, HTML with --html, or Markdown with --markdown)"),
				Switch("html", "The body is HTML"),
				Switch("markdown", "The body is Markdown"),
				F("quote", "HTML", mailQuote),
				Switch("no-quote", "Leave the original's text out: only your note and the attachments go"),
				Each("attach", "PATH", "Attach this file too, next to the original's; repeat for more (25 MB together)"),
				Switch("send", "Send it now through the mail server instead of saving a draft"),
				Switch("open", mailOpen),
			}, forwardMail),
		New("mail attachments", "List a message's attachments, or download them with --save or --name", []string{"TOOL/MESSAGE"},
			attachmentFlags(), mailAttachments),
		New("mail send", "Send real email now through the mail server; --draft ID sends a saved draft as it is", []string{"TOOL"},
			[]Flag{
				F("to", "ADDRS", mailTo),
				F("cc", "ADDRS", mailCc),
				F("bcc", "ADDRS", mailBcc),
				F("subject", "TEXT", "Subject"),
				F("body", "TEXT", mailBody),
				Switch("html", "The body is HTML"),
				Switch("markdown", "The body is Markdown"),
				F("draft", "ID", "Send this saved draft instead (it leaves Drafts)"),
			}, sendMail),
		New("mail sync", "Fetch new mail from the mail server now (runs in the background)", []string{"TOOL"}, nil, syncMail),
		New("mail contacts", "List remembered contacts, or find addresses matching QUERY", []string{"TOOL", "[QUERY]"}, nil, mailContacts),
		New("mail contact update", "Update a remembered contact's name", []string{"TOOL/CONTACT"},
			[]Flag{F("name", "NAME", "New name (empty to clear)")}, updateMailContact),
		New("mail contact delete", "Delete a remembered contact", []string{"TOOL/CONTACT"}, nil, deleteMailContact),
	}
}

func listMail(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}
	folder, hasFolder := args.Flag("folder")
	search, hasSearch := args.Flag("search")
	label, hasLabel := args.Flag("label")
	page, hasPage := args.Flag("page")

	// Given flags are sent even when empty
	params := map[string]any{"tool_id": tool.Get("id")}
	if hasFolder {
		params["folder"] = folder
	}
	if hasSearch {
		params["query"] = search
	}
	if hasLabel {
		params["label"] = label
	}
	if hasPage {
		if n, err := strconv.ParseInt(strings.TrimSpace(page), 10, 64); err == nil {
			params["page"] = n
		} else {
			params["page"] = page
		}
	}
	mailbox, err := ctx.Call("mail_list", params)
	if err != nil {
		return err
	}

	return ctx.Output(mailbox, func() error {
		ctx.Sayf("%s (mail %s) %s", tool.Get("name").S(), tool.Get("id").S(), mailbox.Get("account", "email_address").S())
		view := mailbox.Get("folder").S()
		for _, known := range mailViews {
			if known[0] == view {
				view = known[1]
				break
			}
		}
		matching := If(hasSearch, " matching "+Quoted(search)) + If(hasLabel, " with label "+Quoted(label))
		ctx.Sayf("%s%s: %s, page %s of %d", view, matching, Count(mailbox.Get("total_count").Int(), "conversation"),
			mailbox.Get("page").S(), max(mailbox.Get("total_pages").Int(), 1))
		ctx.Blank()

		conversations := mailbox.Get("conversations").Items()
		if len(conversations) == 0 {
			ctx.Say("  (no conversations)")
		}
		var rows [][]string
		for _, conversation := range conversations {
			from := conversation.Get("from").S()
			if conversation.Get("draft").Truthy() {
				from = "Draft"
			}
			rows = append(rows, []string{
				tool.Get("id").S() + "/" + conversation.Get("id").S(),
				Moment(conversation.Get("sent_at")),
				from,
				conversation.Get("subject").S(),
				mailConversationSummary(conversation),
			})
		}
		ctx.Table(rows, 2)

		if mailbox.Get("page").Int() < mailbox.Get("total_pages").Int() {
			ctx.Blank()
			next := strconv.FormatInt(mailbox.Get("page").Int()+1, 10)
			var options []string
			if hasFolder {
				options = append(options, "--folder "+shellEscape(folder))
			}
			if hasSearch {
				options = append(options, "--search "+shellEscape(search))
			}
			if hasLabel {
				options = append(options, "--label "+shellEscape(label))
			}
			options = append(options, "--page "+shellEscape(next))
			ctx.Sayf("More: dobase mail list %s %s", tool.Get("id").S(), strings.Join(options, " "))
		}
		ctx.Blank()
		ctx.Sayf("Folders: %s", mailFolderSummary(mailbox))
		return nil
	})
}

func searchMail(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}
	query := strings.TrimSpace(strings.Join(args.Rest(1), " "))
	from, hasFrom := args.Flag("from")
	to, hasTo := args.Flag("to")
	label, hasLabel := args.Flag("label")
	hasAttachment := args.On("has-attachment")
	unread := args.On("unread")
	read := args.On("read")
	starred := args.On("starred")
	before, hasBefore := args.Flag("before")
	after, hasAfter := args.Flag("after")

	hasFilters := hasFrom || hasTo || hasLabel || hasAttachment || unread || read || starred || hasBefore || hasAfter
	if query == "" && !hasFilters {
		return fmt.Errorf("Say what to look for: dobase mail search %s WORDS (or filters like --from, --label, --has-attachment, --unread)", args.At(0))
	}
	folder, hasFolder := args.Flag("folder")
	page, hasPage := args.Flag("page")
	newest := args.On("newest")

	params := map[string]any{"tool_id": tool.Get("id")}
	if query != "" {
		params["query"] = query
	}
	if hasFrom {
		params["from"] = from
	}
	if hasTo {
		params["to"] = to
	}
	if hasLabel {
		params["label"] = label
	}
	if hasAttachment {
		params["has_attachment"] = true
	}
	if unread {
		params["unread"] = true
	}
	if read {
		params["read"] = true
	}
	if starred {
		params["starred"] = true
	}
	if hasBefore {
		params["before"] = before
	}
	if hasAfter {
		params["after"] = after
	}
	if hasFolder {
		params["folder"] = folder
	}
	if newest {
		params["sort"] = "date"
	}
	if hasPage {
		if n, err := strconv.ParseInt(strings.TrimSpace(page), 10, 64); err == nil {
			params["page"] = n
		} else {
			params["page"] = page
		}
	}
	found, err := ctx.Call("mail_search", params)
	if err != nil {
		return err
	}

	return ctx.Output(found, func() error {
		ctx.Sayf("%s (mail %s) %s", tool.Get("name").S(), tool.Get("id").S(), found.Get("account", "email_address").S())
		where := "every folder"
		if hasFolder {
			where = mailViewName(folder)
		}
		shownQuery := query
		if shownQuery == "" {
			shownQuery = found.Get("search", "query").S()
		}
		ctx.Sayf("%s in %s: %s, page %s of %d", Quoted(shownQuery), where, Count(found.Get("total_count").Int(), "conversation"),
			found.Get("page").S(), max(found.Get("total_pages").Int(), 1))
		ctx.Blank()

		conversations := found.Get("conversations").Items()
		if len(conversations) == 0 {
			ctx.Say("  (nothing found)")
		}
		var rows [][]string
		for _, conversation := range conversations {
			from := conversation.Get("from").S()
			if conversation.Get("draft").Truthy() {
				from = "Draft"
			}
			rows = append(rows, []string{
				tool.Get("id").S() + "/" + conversation.Get("id").S(),
				Moment(conversation.Get("sent_at")),
				mailViewName(conversation.Get("folder").S()),
				from,
				conversation.Get("subject").S(),
				mailConversationSummary(conversation),
			})
		}
		ctx.Table(rows, 2)

		if found.Get("page").Int() < found.Get("total_pages").Int() {
			ctx.Blank()
			var options []string
			if query != "" {
				options = append(options, shellEscape(query))
			}
			if hasFrom {
				options = append(options, "--from "+shellEscape(from))
			}
			if hasTo {
				options = append(options, "--to "+shellEscape(to))
			}
			if hasLabel {
				options = append(options, "--label "+shellEscape(label))
			}
			if hasAttachment {
				options = append(options, "--has-attachment")
			}
			if unread {
				options = append(options, "--unread")
			}
			if read {
				options = append(options, "--read")
			}
			if starred {
				options = append(options, "--starred")
			}
			if hasBefore {
				options = append(options, "--before "+shellEscape(before))
			}
			if hasAfter {
				options = append(options, "--after "+shellEscape(after))
			}
			if hasFolder {
				options = append(options, "--folder "+shellEscape(folder))
			}
			if newest {
				options = append(options, "--newest")
			}
			options = append(options, "--page "+strconv.FormatInt(found.Get("page").Int()+1, 10))
			ctx.Sayf("More: dobase mail search %s %s", tool.Get("id").S(), strings.Join(options, " "))
		}
		return nil
	})
}

// A view by the name the mail page gives it (inbox is Inbox), a folder of the account's own as it is
func mailViewName(view string) string {
	for _, known := range mailViews {
		if known[0] == view {
			return known[1]
		}
	}
	return view
}

func showMail(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	html := args.On("html")
	conversation, err := mailConversation(ctx, tool, id)
	if err != nil {
		return err
	}

	return ctx.Output(conversation, func() error {
		messages := conversation.Get("messages").Items()
		ctx.Sayf("%s (%s)", conversation.Get("subject").S(), Count(int64(len(messages)), "message"))
		if status := mailNoteStatusDisplay(conversation); status != "" {
			ctx.Field("Status", status)
		}
		if labels := mailLabelList(conversation.Get("labels")); labels != "" {
			ctx.Field("Labels", labels)
		}

		for _, message := range messages {
			ctx.Blank()
			ctx.Sayf("[%s/%s] %s · %s", tool.Get("id").S(), message.Get("id").S(),
				mailAddress(message.Get("from_name"), message.Get("from_address")), Moment(message.Get("sent_at")))
			ctx.Field("To", mailList(message.Get("to")))
			ctx.Field("Cc", mailList(message.Get("cc")))
			ctx.Field("Subject", message.Get("subject").S())
			ctx.Field("Status", mailStatus(message))
			ctx.Field("URL", message.Get("url").S())
			ctx.Blank()

			body, kind := message.Get("body").S(), "text"
			if html {
				body, kind = message.Get("body_html").S(), "HTML"
			}
			if isBlank(body) {
				ctx.Sayf("  (no %s)", kind)
			} else {
				ctx.Paragraph(body, 2)
			}
			// What a draft goes out with below its text: as written, or as it was changed
			quote := message.Get("quote").S()
			if html {
				quote = message.Get("quote_html").S()
			}
			if !isBlank(quote) {
				ctx.Blank()
				ctx.Say("  Quoted below it:")
				ctx.Paragraph(quote, 4)
			}

			attachments := message.Get("attachments").Items()
			if len(attachments) > 0 {
				ctx.Blank()
				ctx.Say("  Attachments:")
				var rows [][]string
				for _, attachment := range attachments {
					rows = append(rows, []string{attachment.Get("filename").S(), Bytes(attachment.Get("file_size")), attachment.Get("download_url").S()})
				}
				ctx.Table(rows, 4)
			}

			for _, invite := range message.Get("calendar_invites").Items() {
				ctx.Blank()
				location := invite.Get("location").S()
				inviteID := ""
				if !invite.Get("id").IsNull() {
					inviteID = " [invite " + invite.Get("id").S() + "]"
				}
				ctx.Sayf("  Invitation: %s, %s to %s%s (%s)%s", invite.Get("summary").S(), Moment(invite.Get("starts_at")),
					Moment(invite.Get("ends_at")), If(location != "", ", "+location), invite.Get("status").S(), inviteID)
			}
		}
		if notes := conversation.Get("notes").Items(); len(notes) > 0 {
			ctx.Blank()
			ctx.Sayf("Notes (%d):", len(notes))
			printMailNotes(ctx, notes)
		}
		return nil
	})
}

func addMailNote(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	text, err := ctx.Text(args.At(1))
	if err != nil {
		return err
	}
	if isBlank(text) {
		return api.Usagef("The note text is empty.")
	}
	params := map[string]any{
		"tool_id": tool.Get("id"),
		"mail_id": id,
		"text":    text,
	}
	if rawStatus, ok := args.Flag("status"); ok && strings.TrimSpace(rawStatus) != "" {
		status, err := parseMailNoteStatus(rawStatus)
		if err != nil {
			return err
		}
		params["status"] = status
	}
	note, err := ctx.Call("mail_note", params)
	if err != nil {
		return err
	}
	return ctx.Output(note, func() error {
		status := mailNoteStatusLabel(note.Get("status").S())
		ctx.Sayf("Added note %s to %s/%d%s.", note.Get("id").S(), tool.Get("id").S(), id, If(status != "", " ["+status+"]"))
		return nil
	})
}

func listMailNotes(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	result, err := ctx.Call("mail_notes", toolArgs("tool_id", tool.Get("id"), "mail_id", id))
	if err != nil {
		return err
	}
	return ctx.Output(result, func() error {
		if status := mailNoteStatusDisplay(result); status != "" {
			ctx.Sayf("Status: %s", status)
		}
		notes := result.Get("notes").Items()
		if len(notes) == 0 {
			ctx.Say("  (no notes)")
			return nil
		}
		printMailNotes(ctx, notes)
		return nil
	})
}

func labelMail(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	action := strings.ToLower(strings.TrimSpace(args.At(1)))
	if action != "add" && action != "remove" {
		return api.Usagef("Action must be add or remove (got %s).", Quoted(args.At(1)))
	}
	label := strings.TrimSpace(args.At(2))
	if label == "" {
		return api.Usagef("The label name is empty.")
	}
	result, err := ctx.Call("mail_label", toolArgs(
		"tool_id", tool.Get("id"),
		"mail_id", id,
		"action", action,
		"label", label,
	))
	if err != nil {
		return err
	}
	return ctx.Output(result, func() error {
		if action == "remove" {
			ctx.Sayf("Removed label %s from %s/%d.", Quoted(label), tool.Get("id").S(), id)
		} else {
			ctx.Sayf("Added label %s to %s/%d.", Quoted(result.Get("label").Or(label)), tool.Get("id").S(), id)
		}
		return nil
	})
}

func printMailNotes(ctx *Ctx, notes []api.Value) {
	for _, note := range notes {
		author := note.Get("by").S()
		if author == "" {
			author = Poster(note, "Former member")
		}
		status := mailNoteStatusLabel(note.Get("status").S())
		ctx.Sayf("  %s · %s%s [note %s]", author, Moment(note.Get("created_at")),
			If(status != "", " ["+status+"]"), note.Get("id").S())
		if body := strings.TrimSpace(note.Get("body").S()); body != "" {
			ctx.Paragraph(body, 4)
		}
	}
}

func parseMailNoteStatus(raw string) (string, error) {
	key := strings.ToLower(strings.TrimSpace(raw))
	key = strings.ReplaceAll(key, "_", "-")
	key = strings.ReplaceAll(key, " ", "-")
	switch key {
	case "picked-up", "opgepakt":
		return "picked_up", nil
	case "waiting-on-us", "wacht-op-ons":
		return "waiting_on_us", nil
	case "waiting-on-other", "wacht-op-ander":
		return "waiting_on_other", nil
	case "done", "klaar":
		return "done", nil
	case "none", "geen", "clear":
		return "none", nil
	default:
		return "", api.Usagef("Unknown status %s. Use picked-up, waiting-on-us, waiting-on-other, done or none (or opgepakt, wacht-op-ons, wacht-op-ander, klaar, geen, clear).", Quoted(raw))
	}
}

func mailNoteStatusLabel(status string) string {
	switch status {
	case "picked_up":
		return "picked up"
	case "waiting_on_us":
		return "waiting on us"
	case "waiting_on_other":
		return "waiting on other"
	case "done":
		return "done"
	case "none":
		return "status cleared"
	default:
		return status
	}
}

func mailNoteStatusDisplay(v api.Value) string {
	status := mailNoteStatusLabel(v.Get("status").S())
	if status != "" && v.Get("status_stale").Truthy() {
		return status + " (new reply)"
	}
	return status
}

func originalMail(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	target, save := args.Flag("save")
	if save {
		return saveOriginalMail(ctx, args, fmt.Sprintf("/tools/%s/mails/%d/original.eml", tool.Get("id").S(), id), target, id)
	}

	original, err := ctx.Call("mail_original", toolArgs("tool_id", tool.Get("id"), "mail_id", id))
	if err != nil {
		return err
	}
	return ctx.Output(original, func() error {
		if _, err := fmt.Fprint(ctx.Out, original.Get("raw").S()); err != nil {
			return err
		}
		if original.Get("truncated").Truthy() {
			fmt.Fprintf(ctx.Err, "Only the first part of %s is shown. Use --save to get the whole message.\n", Bytes(original.Get("size")))
		}
		return nil
	})
}

func saveOriginalMail(ctx *Ctx, args *Args, path, target string, id int64) error {
	server, err := ctx.API()
	if err != nil {
		return err
	}
	if info, err := os.Stat(target); err != nil || !info.IsDir() {
		if _, err := os.Lstat(target); err == nil && !args.On("force") {
			return api.Failf("%s already exists. Use --force to overwrite it.", target)
		}
		name, err := server.Download(path, target)
		if err != nil {
			return err
		}
		return savedOriginal(ctx, id, name, target)
	}

	partial, err := os.CreateTemp(target, ".dobase-original-*.eml")
	if err != nil {
		return api.PathError(target, err)
	}
	partial.Close()
	defer os.Remove(partial.Name())
	name, err := server.Download(path, partial.Name())
	if err != nil {
		return err
	}
	if name == "" {
		name = fmt.Sprintf("message-%d.eml", id)
	}
	destination := filepath.Join(target, attachmentFilename(name))
	if _, err := os.Lstat(destination); err == nil && !args.On("force") {
		return api.Failf("%s already exists. Use --force to overwrite it.", destination)
	}
	if err := os.Rename(partial.Name(), destination); err != nil {
		return api.PathError(destination, err)
	}
	return savedOriginal(ctx, id, name, destination)
}

func savedOriginal(ctx *Ctx, id int64, name, destination string) error {
	saved := api.Object("id", id, "filename", name, "path", destination)
	return ctx.Output(saved, func() error {
		ctx.Sayf("Saved %s.", destination)
		return nil
	})
}

func readMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, true, "read",
		func(message string) string { return "Marked " + message + " as read." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Marked %s as read in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func unreadMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, false, "read",
		func(message string) string { return "Marked " + message + " as unread." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Marked %s as unread in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func starMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, true, "star",
		func(message string) string { return "Starred " + message + "." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Starred %s in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func unstarMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, false, "star",
		func(message string) string { return "Unstarred " + message + "." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Unstarred %s in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func archiveMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, true, "archive",
		func(message string) string { return "Archived " + message + "." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Archived %s in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func unarchiveMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, false, "archive",
		func(message string) string { return "Unarchived " + message + "." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Unarchived %s in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func moveMail(ctx *Ctx, args *Args) error {
	// `mail list` shows views in lowercase; moving needs the folder names the server uses.
	folder := args.At(len(args.Positional) - 1)
	if equalFoldASCII(folder, "inbox") {
		folder = "INBOX"
	}
	if folder == "sent" {
		folder = "Sent"
	}
	if slices.Contains([]string{"drafts", "starred", "archive", "junk", "trash"}, folder) {
		hint := ""
		switch folder {
		case "junk":
			hint = "; use `dobase mail junk`"
		case "starred":
			hint = "; use `dobase mail star`"
		case "archive":
			hint = "; use `dobase mail archive`"
		case "trash":
			hint = "; use `dobase mail trash`"
		case "drafts":
			hint = "; a discarded draft comes back with `dobase mail restore`"
		}
		return api.Usagef("%s is a view, not a folder%s. Move to INBOX, Sent or a custom folder (see `dobase mail list`).", folder, hint)
	}

	refs := args.Positional[:len(args.Positional)-1]
	if len(refs) == 1 {
		tool, id, err := ctx.ToolAndID(refs[0], "mail", "message")
		if err != nil {
			return err
		}
		message, err := ctx.Call("mail_move", toolArgs("tool_id", tool.Get("id"), "mail_id", id, "folder", folder, "current_folder", optionalMailFlag(args, "folder")))
		if api.StatusOf(err) == 422 {
			// The server's trash ("Deleted Messages", "Bin", ...) is no folder to move to: it is the trash here
			return api.Failf("%s has no folder %s to move mail to. Move to INBOX, Sent or a custom folder (see `dobase mail list`), or trash it with `dobase mail trash`.",
				tool.Get("name").S(), Quoted(folder))
		}
		if err != nil {
			return err
		}
		return ctx.Output(message, func() error {
			ctx.Sayf("Moved %s to %s.", mailDescribe(tool, message), message.Get("folder").S())
			return nil
		})
	}

	return bulkMail(ctx, refs, "move", optionalMailFlag(args, "folder"), folder,
		func(count int64, tool, result api.Value) string {
			return fmt.Sprintf("Moved %s to %s in %s (%s).", Count(count, "message"), result.Get("folder").Or(folder), tool.Get("name").S(), tool.Get("id").S())
		},
		func(tool api.Value, err error) error {
			if api.StatusOf(err) == 422 {
				return api.Failf("%s has no folder %s to move mail to. Move to INBOX, Sent or a custom folder (see `dobase mail list`), or trash it with `dobase mail trash`.",
					tool.Get("name").S(), Quoted(folder))
			}
			return err
		})
}

func trashMail(ctx *Ctx, args *Args) error {
	if len(args.Positional) == 1 {
		tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
		if err != nil {
			return err
		}
		message, err := ctx.Call("mail_trash", toolArgs("tool_id", tool.Get("id"), "mail_id", id, "folder", optionalMailFlag(args, "folder")))
		if err != nil {
			return err
		}
		return ctx.Output(message, func() error {
			ctx.Sayf("Moved %s to the trash. Bring it back with: dobase mail restore %s/%s", mailDescribe(tool, message), tool.Get("id").S(), message.Get("id").S())
			return nil
		})
	}

	return bulkMail(ctx, args.Positional, "trash", optionalMailFlag(args, "folder"), "",
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Moved %s to the trash in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		}, nil)
}

func junkMail(ctx *Ctx, args *Args) error {
	if len(args.Positional) == 1 {
		tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
		if err != nil {
			return err
		}
		message, err := ctx.Call("mail_junk", toolArgs("tool_id", tool.Get("id"), "mail_id", id, "folder", optionalMailFlag(args, "folder")))
		if err != nil {
			return err
		}
		return ctx.Output(message, func() error {
			ctx.Sayf("Moved %s to junk. Bring it back with: dobase mail not-junk %s/%s", mailDescribe(tool, message), tool.Get("id").S(), message.Get("id").S())
			return nil
		})
	}

	return bulkMail(ctx, args.Positional, "junk", optionalMailFlag(args, "folder"), "",
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Moved %s to junk in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		}, nil)
}

func notJunkMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, false, "junk",
		func(message string) string { return "Moved " + message + " to the inbox." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Moved %s to the inbox in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func restoreMail(ctx *Ctx, args *Args) error {
	return changeMail(ctx, args, false, "trash",
		func(message string) string { return "Restored " + message + " from the trash." },
		func(count int64, tool, _ api.Value) string {
			return fmt.Sprintf("Restored %s from the trash in %s (%s).", Count(count, "message"), tool.Get("name").S(), tool.Get("id").S())
		})
}

func createMailFolder(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}
	created, err := ctx.Call("mail_folder_create", toolArgs("tool_id", tool.Get("id"), "name", args.At(1)))
	if err != nil {
		return err
	}
	name := created.Get("name").Or(created.Get("folder").Or(args.At(1)))
	return ctx.Output(created, func() error {
		ctx.Sayf("Created folder %s in %s (%s).", Quoted(name), tool.Get("name").S(), tool.Get("id").S())
		return nil
	})
}

func discardMailDraft(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "draft")
	if err != nil {
		return err
	}
	saved, err := messageInConversation(ctx, tool, id)
	if err != nil {
		return err
	}
	if !saved.Get("draft").Truthy() {
		return api.Failf("%[1]s/%[2]d is not a draft. Trash mail with: dobase mail trash %[1]s/%[2]d", tool.Get("id").S(), id)
	}
	if saved.Get("trashed").Truthy() {
		return api.Failf("Draft %s/%d is in the trash already.", tool.Get("id").S(), id)
	}
	draft, err := ctx.Call("mail_discard", toolArgs("tool_id", tool.Get("id"), "draft_id", id))
	if err != nil {
		return err
	}
	return ctx.Output(draft, func() error {
		ctx.Sayf("Discarded draft %s: it is in the trash. Bring it back with: dobase mail restore %s/%s",
			mailDescribe(tool, draft), tool.Get("id").S(), draft.Get("id").S())
		return nil
	})
}

func draftMail(ctx *Ctx, args *Args) error {
	if err := requireMailFlags(args, "to", "subject", "body"); err != nil {
		return err
	}
	files, err := filesToAttach(args, "files[]")
	if err != nil {
		return err
	}
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}

	subject, err := ctx.Text(args.Value("subject"))
	if err != nil {
		return err
	}
	body, formatKey, err := richTextArgs(ctx, args.Value("body"), args.On("html"), args.On("markdown"))
	if err != nil {
		return err
	}
	draft, err := ctx.Call("mail_draft", toolArgs("tool_id", tool.Get("id"), "to", args.Value("to"), "cc", optionalMailFlag(args, "cc"),
		"bcc", optionalMailFlag(args, "bcc"), "subject", subject, "body", body, formatKey, true))
	if err != nil {
		return err
	}
	if draft, err = attachToDraft(ctx, tool, draft, files); err != nil {
		return err
	}
	err = ctx.Output(draft, func() error {
		ctx.Sayf("Saved draft %s to %s%s. Send it with: dobase mail send %s --draft %s",
			mailDescribe(tool, draft), mailList(draft.Get("to")), mailAttached(draft), tool.Get("id").S(), draft.Get("id").S())
		return nil
	})
	if err != nil {
		return err
	}
	return openMailDraft(ctx, args, draft)
}

func updateMailDraft(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "draft")
	if err != nil {
		return err
	}

	// Only what was given is sent; an empty --cc or --bcc clears it.
	fields := map[string]any{}
	for _, name := range []string{"to", "cc", "bcc"} {
		if value, ok := args.Flag(name); ok {
			fields[name] = value
		}
	}
	if subject, ok := args.Flag("subject"); ok {
		if fields["subject"], err = ctx.Text(subject); err != nil {
			return err
		}
	}
	if args.On("html") && args.On("markdown") {
		return api.Usagef("Use either --html or --markdown, not both.")
	}
	if body, ok := args.Flag("body"); ok {
		var formatKey string
		if fields["body"], formatKey, err = richTextArgs(ctx, body, args.On("html"), args.On("markdown")); err != nil {
			return err
		}
		fields[formatKey] = true
	}
	quote, err := mailQuoteArgs(ctx, args)
	if err != nil {
		return err
	}
	for name, value := range quote {
		fields[name] = value
	}
	files, err := filesToAttach(args, "files[]")
	if err != nil {
		return err
	}
	if len(fields) == 0 && len(files) == 0 {
		return api.Usagef("Nothing to update. See `dobase help mail`.")
	}

	// Attaching alone changes nothing else: the files go onto the draft as it is
	draft := api.Object("id", id)
	if len(fields) > 0 {
		fields["tool_id"], fields["draft_id"] = tool.Get("id"), id
		if draft, err = ctx.Call("mail_update", fields); err != nil {
			return err
		}
	}
	if draft, err = attachToDraft(ctx, tool, draft, files); err != nil {
		return err
	}
	err = ctx.Output(draft, func() error {
		ctx.Sayf("Updated draft %s to %s%s. Send it with: dobase mail send %s --draft %s",
			mailDescribe(tool, draft), mailRecipients(draft), mailAttached(draft), tool.Get("id").S(), draft.Get("id").S())
		return nil
	})
	if err != nil {
		return err
	}
	return openMailDraft(ctx, args, draft)
}

func replyMail(ctx *Ctx, args *Args) error {
	if err := requireMailFlags(args, "body"); err != nil {
		return err
	}
	if err := refuseOpenWithSend(args); err != nil {
		return err
	}
	files, err := filesToAttach(args, "files[]")
	if err != nil {
		return err
	}
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	conversation, err := mailConversation(ctx, tool, id)
	if err != nil {
		return err
	}
	original, found := mailMessage(conversation, id)
	if !found {
		return api.Failf("%s/%d is not in its conversation.", tool.Get("id").S(), id)
	}
	if original.Get("draft").Truthy() {
		return api.Failf("%[1]s/%[2]d is a draft. Send it with: dobase mail send %[1]s --draft %[2]d", tool.Get("id").S(), id)
	}

	// Checked here so the answer is the CLI's own; mail_reply works the addresses out the same way
	if to, _ := replyRecipients(original, conversation.Get("account", "email_address").S(), args.On("all")); len(to) == 0 {
		return api.Failf("%s/%d has no address to reply to.", tool.Get("id").S(), id)
	}

	body, formatKey, err := richTextArgs(ctx, args.Value("body"), args.On("html"), args.On("markdown"))
	if err != nil {
		return err
	}
	// mail_reply saves the reply in the conversation with the message quoted below it
	reply := toolArgs("tool_id", tool.Get("id"), "mail_id", id, "body", body, formatKey, true, "all", args.On("all"))
	quote, err := mailQuoteArgs(ctx, args)
	if err != nil {
		return err
	}
	for name, value := range quote {
		reply[name] = value
	}
	draft, err := ctx.Call("mail_reply", reply)
	if err != nil {
		return err
	}
	if draft, err = attachToDraft(ctx, tool, draft, files); err != nil {
		return err
	}
	if args.On("send") {
		sent, err := sendMailDraft(ctx, tool, draft)
		if err != nil {
			return err
		}
		return ctx.Output(sent, func() error {
			ctx.Sayf("Sent %s to %s%s.", Quoted(sent.Get("subject").S()), mailRecipients(sent), mailAttached(draft))
			return nil
		})
	}
	err = ctx.Output(draft, func() error {
		ctx.Sayf("Saved reply draft %s to %s%s. Send it with: dobase mail send %s --draft %s",
			mailDescribe(tool, draft), mailRecipients(draft), mailAttached(draft), tool.Get("id").S(), draft.Get("id").S())
		return nil
	})
	if err != nil {
		return err
	}
	return openMailDraft(ctx, args, draft)
}

func forwardMail(ctx *Ctx, args *Args) error {
	if err := requireMailFlags(args, "to"); err != nil {
		return err
	}
	if err := refuseOpenWithSend(args); err != nil {
		return err
	}
	files, err := filesToAttach(args, "files[]")
	if err != nil {
		return err
	}
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	original, err := messageInConversation(ctx, tool, id)
	if err != nil {
		return err
	}
	if original.Get("draft").Truthy() {
		return api.Failf("%s/%d is a draft; only sent or received mail can be forwarded.", tool.Get("id").S(), id)
	}

	if args.On("html") && args.On("markdown") {
		return api.Usagef("Use either --html or --markdown, not both.")
	}
	note := ""
	formatKey := "html"
	if body, ok := args.Flag("body"); ok {
		if note, formatKey, err = richTextArgs(ctx, body, args.On("html"), args.On("markdown")); err != nil {
			return err
		}
	}
	// mail_forward takes along the attachments that are stored here, as counted here
	forwarded := 0
	for _, attachment := range original.Get("attachments").Items() {
		if !attachment.Get("download_url").IsNull() {
			forwarded++
		}
	}

	// mail_forward saves the forward with the message below the note, as it was written
	email := toolArgs("tool_id", tool.Get("id"), "mail_id", id, "to", args.Value("to"), "cc", optionalMailFlag(args, "cc"),
		"body", note, formatKey, true)
	quote, err := mailQuoteArgs(ctx, args)
	if err != nil {
		return err
	}
	for name, value := range quote {
		email[name] = value
	}
	attached := Count(int64(forwarded+len(files)), "attachment")
	draft, err := ctx.Call("mail_forward", email)
	if err != nil {
		return err
	}
	if draft, err = attachToDraft(ctx, tool, draft, files); err != nil {
		return err
	}
	if args.On("send") {
		sent, err := sendMailDraft(ctx, tool, draft)
		if err != nil {
			return err
		}
		return ctx.Output(sent, func() error {
			ctx.Sayf("Forwarded %s to %s with %s.", Quoted(sent.Get("subject").S()), mailRecipients(sent), attached)
			return nil
		})
	}
	err = ctx.Output(draft, func() error {
		ctx.Sayf("Saved forward draft %s to %s with %s. Send it with: dobase mail send %s --draft %s",
			mailDescribe(tool, draft), mailRecipients(draft), attached, tool.Get("id").S(), draft.Get("id").S())
		return nil
	})
	if err != nil {
		return err
	}
	return openMailDraft(ctx, args, draft)
}

func mailAttachments(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	message, err := messageInConversation(ctx, tool, id)
	if err != nil {
		return err
	}
	return handleAttachments(ctx, args, message.Get("attachments").Items(), fmt.Sprintf("%s/%d", tool.Get("id").S(), id), mailDescribe(tool, message))
}

func sendMail(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}

	if draft, ok := args.Flag("draft"); ok {
		if args.Any("to", "cc", "bcc", "subject", "body", "html", "markdown") {
			return api.Usagef("--draft sends the draft as it is saved; leave out --to, --cc, --bcc, --subject, --body, --html and --markdown.")
		}
		// An id, or TOOL/ID as other commands print it
		id := draft[strings.LastIndex(draft, "/")+1:]
		if !IsDigits(id) || (draft != id && len(draft) <= len(id)+1) {
			return api.Usagef("--draft expects a draft id like 21, got %s.", Quoted(draft))
		}
		draftID, _ := strconv.ParseInt(id, 10, 64)

		conversation, err := mailConversation(ctx, tool, draftID)
		if err != nil {
			return err
		}
		saved, _ := mailMessage(conversation, draftID)
		if !saved.Get("draft").Truthy() {
			return api.Failf("%s/%d is not a draft.", tool.Get("id").S(), draftID)
		}
		if len(saved.Get("to").Items()) == 0 {
			return api.Failf("Draft %s/%d has no recipients.", tool.Get("id").S(), draftID)
		}
	}

	var sent api.Value
	if draft, ok := args.Flag("draft"); ok {
		// mail_send sends the draft as it is saved, with its attachments; saying --draft is saying yes
		draftID, _ := strconv.ParseInt(draft[strings.LastIndex(draft, "/")+1:], 10, 64)
		if sent, err = ctx.Call("mail_send", toolArgs("tool_id", tool.Get("id"), "draft_id", draftID, "confirm", true)); err != nil {
			return err
		}
	} else {
		if err := requireMailFlags(args, "to", "subject", "body"); err != nil {
			return err
		}
		subject, err := ctx.Text(args.Value("subject"))
		if err != nil {
			return err
		}
		body, formatKey, err := richTextArgs(ctx, args.Value("body"), args.On("html"), args.On("markdown"))
		if err != nil {
			return err
		}
		// Mail goes out as a draft that is sent at once, which is what mail_send sends
		draft, err := ctx.Call("mail_draft", toolArgs("tool_id", tool.Get("id"), "to", args.Value("to"), "cc", optionalMailFlag(args, "cc"),
			"bcc", optionalMailFlag(args, "bcc"), "subject", subject, "body", body, formatKey, true))
		if err != nil {
			return err
		}
		if sent, err = sendMailDraft(ctx, tool, draft); err != nil {
			return err
		}
	}

	return ctx.Output(sent, func() error {
		ctx.Sayf("Sent %s to %s.", Quoted(sent.Get("subject").S()), mailRecipients(sent))
		return nil
	})
}

func syncMail(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}
	status, err := ctx.Call("mail_sync", toolArgs("tool_id", tool.Get("id")))
	if err != nil {
		return err
	}
	return ctx.Output(status, func() error {
		synced := "never"
		if !status.Get("last_synced_at").IsNull() {
			synced = Moment(status.Get("last_synced_at"))
		}
		ctx.Sayf("Syncing %s (mail %s) in the background. Last synced: %s.", tool.Get("name").S(), tool.Get("id").S(), synced)
		return nil
	})
}

func mailContacts(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "mail")
	if err != nil {
		return err
	}
	params := toolArgs("tool_id", tool.Get("id"))
	if len(args.Positional) > 1 {
		query := strings.TrimSpace(args.At(1))
		if utf8.RuneCountInString(query) < 2 {
			return api.Usagef("QUERY needs at least 2 characters.")
		}
		params["query"] = query
	}
	contacts, err := ctx.Call("mail_contacts", params)
	if err != nil {
		return err
	}
	return ctx.Output(contacts, func() error {
		items := contacts.Items()
		if len(items) == 0 {
			if len(args.Positional) > 1 {
				ctx.Sayf("Nobody matches %s.", Quoted(args.At(1)))
			} else {
				ctx.Say("No contacts yet.")
			}
			return nil
		}
		if len(args.Positional) > 1 {
			for _, contact := range items {
				ctx.Say(mailAddress(contact.Get("name"), contact.Get("email_address")))
			}
			return nil
		}
		var rows [][]string
		for _, contact := range items {
			rows = append(rows, []string{
				tool.Get("id").S() + "/" + contact.Get("id").S(),
				contact.Get("name").S(),
				contact.Get("email_address").S(),
			})
		}
		ctx.Table(rows, 2)
		return nil
	})
}

func updateMailContact(ctx *Ctx, args *Args) error {
	name, ok := args.Flag("name")
	if !ok {
		return api.Usagef("Pass --name NAME.")
	}
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "contact")
	if err != nil {
		return err
	}
	contact, err := ctx.Call("mail_contact_update", toolArgs("tool_id", tool.Get("id"), "contact_id", id, "name", name))
	if err != nil {
		return err
	}
	return ctx.Output(contact, func() error {
		ctx.Sayf("Updated contact %s/%s: %s.", tool.Get("id").S(), contact.Get("id").S(), mailAddress(contact.Get("name"), contact.Get("email_address")))
		return nil
	})
}

func deleteMailContact(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "contact")
	if err != nil {
		return err
	}
	if _, err := ctx.Call("mail_contact_delete", toolArgs("tool_id", tool.Get("id"), "contact_id", id, "confirm", true)); err != nil {
		return err
	}
	return ctx.Output(api.Null, func() error {
		ctx.Sayf("Deleted contact %s/%d.", tool.Get("id").S(), id)
		return nil
	})
}

type mailBatch struct {
	tool api.Value
	ids  []int64
}

func resolveMailRefs(ctx *Ctx, refs []string) ([]mailBatch, error) {
	var batches []mailBatch
	for _, ref := range refs {
		tool, id, err := ctx.ToolAndID(ref, "mail", "message")
		if err != nil {
			return nil, err
		}
		index := slices.IndexFunc(batches, func(b mailBatch) bool { return b.tool.Get("id").Int() == tool.Get("id").Int() })
		if index < 0 {
			batches = append(batches, mailBatch{tool: tool, ids: []int64{id}})
		} else {
			batches[index].ids = append(batches[index].ids, id)
		}
	}
	return batches, nil
}

func bulkMail(ctx *Ctx, refs []string, action string, folder any, targetFolder string, describe func(int64, api.Value, api.Value) string, onErr func(api.Value, error) error) error {
	batches, err := resolveMailRefs(ctx, refs)
	if err != nil {
		return err
	}
	var results []api.Value
	var lines []string
	for _, batch := range batches {
		callArgs := toolArgs("tool_id", batch.tool.Get("id"), "action", action, "mail_ids", batch.ids, "folder", folder)
		if targetFolder != "" {
			callArgs["target_folder"] = targetFolder
		}
		result, err := ctx.Call("mail_bulk", callArgs)
		if err != nil {
			if !ctx.JSON {
				for _, line := range lines {
					ctx.Say(line)
				}
			}
			if onErr != nil {
				return onErr(batch.tool, err)
			}
			return err
		}
		count := result.Get("count").Int()
		if result.Get("count").IsNull() {
			count = int64(len(batch.ids))
		}
		results = append(results, result)
		lines = append(lines, describe(count, batch.tool, result))
	}
	payload := api.Of(results)
	if len(results) == 1 {
		payload = results[0]
	}
	return ctx.Output(payload, func() error {
		for _, line := range lines {
			ctx.Say(line)
		}
		return nil
	})
}

func changeMail(ctx *Ctx, args *Args, add bool, action string, done func(string) string, bulkDone func(int64, api.Value, api.Value) string) error {
	// The tool for adding a flag or undoing it: mail_read and mail_unread, mail_trash and mail_restore
	undo := map[string]string{"read": "mail_unread", "star": "mail_unstar", "archive": "mail_unarchive", "junk": "mail_not_junk", "trash": "mail_restore"}
	bulkUndo := map[string]string{"read": "unread", "star": "unstar", "archive": "unarchive", "junk": "not_junk", "trash": "restore"}
	if len(args.Positional) > 1 {
		bulkAction := action
		if !add {
			bulkAction = bulkUndo[action]
		}
		return bulkMail(ctx, args.Positional, bulkAction, optionalMailFlag(args, "folder"), "", bulkDone, nil)
	}

	tool, id, err := ctx.ToolAndID(args.At(0), "mail", "message")
	if err != nil {
		return err
	}
	name := "mail_" + action
	if !add {
		name = undo[action]
	}
	callArgs := toolArgs("tool_id", tool.Get("id"), "mail_id", id)
	if action == "archive" && add {
		if folder := optionalMailFlag(args, "folder"); folder != api.Null {
			callArgs["folder"] = folder
		}
	}
	message, err := ctx.Call(name, callArgs)
	if err != nil {
		return err
	}
	return ctx.Output(message, func() error {
		ctx.Say(done(mailDescribe(tool, message)))
		return nil
	})
}

// mailMessage is the message with this id in a conversation.
func mailMessage(conversation api.Value, id int64) (api.Value, bool) {
	for _, message := range conversation.Get("messages").Items() {
		if message.Get("id").Int() == id {
			return message, true
		}
	}
	return api.Null, false
}

// mailConversation is the conversation a message is in, with each message's HTML as it arrived.
func mailConversation(ctx *Ctx, tool api.Value, id int64) (api.Value, error) {
	return ctx.Call("mail_show", toolArgs("tool_id", tool.Get("id"), "mail_id", id, "include_html", true))
}

func messageInConversation(ctx *Ctx, tool api.Value, id int64) (api.Value, error) {
	conversation, err := mailConversation(ctx, tool, id)
	if err != nil {
		return api.Null, err
	}
	message, found := mailMessage(conversation, id)
	if !found {
		return api.Null, api.Failf("%s/%d is not in its conversation.", tool.Get("id").S(), id)
	}
	return message, nil
}

// attachToDraft uploads files onto a saved draft, and is the draft with them on it.
func attachToDraft(ctx *Ctx, tool, draft api.Value, files []api.FilePart) (api.Value, error) {
	if len(files) == 0 {
		return draft, nil
	}
	server, err := ctx.API()
	if err != nil {
		return draft, err
	}
	attached, err := server.Upload(fmt.Sprintf("/tools/%s/mails/drafts/%s/attachments", tool.Get("id").S(), draft.Get("id").S()), files, nil)
	if err != nil {
		return draft, api.Failf("Draft %s/%s is saved, but nothing was attached to it: %v", tool.Get("id").S(), draft.Get("id").S(), err)
	}
	return attached, nil
}

// mailAttached is " with 2 attachments" for a draft that has them.
func mailAttached(draft api.Value) string {
	count := int64(len(draft.Get("attachments").Items()))
	return If(count > 0, " with "+Count(count, "attachment"))
}

// sendMailDraft sends a saved draft as it is, with everything attached to it. The command
// that gets here was told to send, which is the confirmation mail_send asks for.
func sendMailDraft(ctx *Ctx, tool, draft api.Value) (api.Value, error) {
	sent, err := ctx.Call("mail_send", toolArgs("tool_id", tool.Get("id"), "draft_id", draft.Get("id"), "confirm", true))
	if err != nil {
		return api.Null, api.Failf("Nothing was sent, and the mail is saved as draft %s/%s: %v", tool.Get("id").S(), draft.Get("id").S(), err)
	}
	return sent, nil
}

func refuseOpenWithSend(args *Args) error {
	if args.On("open") && args.On("send") {
		return api.Usagef("--open opens a saved draft; with --send nothing is saved to open.")
	}
	return nil
}

// openMailDraft shows the saved draft with --open, in the installed app or the browser, on the page where it is edited and sent.
func openMailDraft(ctx *Ctx, args *Args, draft api.Value) error {
	if !args.On("open") {
		return nil
	}
	url := draft.Get("url").S()
	if err := ctx.Browser(url); err != nil {
		return api.Failf("The draft is saved, but it didn't open (%v). It is at %s", err, url)
	}
	return nil
}

func requireMailFlags(args *Args, names ...string) error {
	var missing []string
	for _, name := range names {
		if _, ok := args.Flag(name); !ok {
			missing = append(missing, "--"+name)
		}
	}
	if len(missing) > 0 {
		return api.Usagef("Missing %s. See `dobase help mail`.", strings.Join(missing, ", "))
	}
	return nil
}

// mailQuoteArgs is what --quote and --no-quote say about the mail quoted below the text:
// the quote as given, no quote at all, or nothing (the server quotes the mail as it was written).
func mailQuoteArgs(ctx *Ctx, args *Args) (map[string]any, error) {
	quote, changed := args.Flag("quote")
	if !changed {
		if args.On("no-quote") {
			return map[string]any{"no_quote": true}, nil
		}
		return nil, nil
	}
	if args.On("no-quote") {
		return nil, api.Usagef("--quote changes the quoted mail and --no-quote leaves it out; pass one of them.")
	}
	if quote == "-" && args.Value("body") == "-" {
		return nil, api.Usagef("Only one of --body and --quote can be read from stdin.")
	}
	html, err := ctx.Text(quote)
	if err != nil {
		return nil, err
	}
	if isBlank(html) {
		return nil, api.Usagef("--quote is empty. To quote nothing, pass --no-quote.")
	}
	return map[string]any{"quote_html": html}, nil
}

// optionalMailFlag is the flag's value, or null when it wasn't given.
func optionalMailFlag(args *Args, name string) any {
	if value, ok := args.Flag(name); ok {
		return value
	}
	return api.Null
}

// replyRecipients are the to and cc addresses of a reply. Like other mail
// clients, a reply to a message you sent goes to its recipients.
func replyRecipients(message api.Value, ownAddress string, all bool) ([]string, []string) {
	own := func(address string) bool { return equalFoldASCII(address, ownAddress) }
	addresses := func(value api.Value) []string {
		var list []string
		for _, item := range value.Items() {
			list = append(list, item.S())
		}
		return list
	}
	contains := func(list []string, address string) bool {
		return slices.ContainsFunc(list, func(recipient string) bool { return equalFoldASCII(recipient, address) })
	}

	var to []string
	if from := message.Get("from_address"); !from.IsNull() {
		if own(from.S()) {
			to = addresses(message.Get("to"))
		} else {
			to = []string{from.S()}
		}
	}

	var cc []string
	if all {
		for _, address := range append(addresses(message.Get("to")), addresses(message.Get("cc"))...) {
			if !own(address) && !contains(to, address) && !contains(cc, address) {
				cc = append(cc, address)
			}
		}
	}
	return to, cc
}

func stripReplyPrefix(subject string) string {
	for _, prefix := range []string{"re:", "fwd:", "fw:"} {
		if len(subject) >= len(prefix) && equalFoldASCII(subject[:len(prefix)], prefix) {
			return strings.TrimSpace(subject[len(prefix):])
		}
	}
	return strings.TrimSpace(subject)
}

// equalFoldASCII compares ignoring the case of ASCII letters only.
func equalFoldASCII(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i++ {
		x, y := a[i], b[i]
		if 'A' <= x && x <= 'Z' {
			x += 'a' - 'A'
		}
		if 'A' <= y && y <= 'Z' {
			y += 'a' - 'A'
		}
		if x != y {
			return false
		}
	}
	return true
}

func mailDescribe(tool, message api.Value) string {
	subject := message.Get("subject").S()
	if subject == "" {
		subject = "(no subject)"
	} else {
		subject = Quoted(subject)
	}
	return fmt.Sprintf("%s/%s %s", tool.Get("id").S(), message.Get("id").S(), subject)
}

func mailAddress(name, email api.Value) string {
	if name.S() == "" {
		return email.S()
	}
	return fmt.Sprintf("%s <%s>", name.S(), email.S())
}

func mailList(addresses api.Value) string {
	var list []string
	for _, address := range addresses.Items() {
		list = append(list, address.S())
	}
	return strings.Join(list, ", ")
}

func mailRecipients(email api.Value) string {
	return Join("; ",
		mailList(email.Get("to")),
		If(len(email.Get("cc").Items()) > 0, "cc "+mailList(email.Get("cc"))),
		If(len(email.Get("bcc").Items()) > 0, "bcc "+mailList(email.Get("bcc"))),
	)
}

func mailLabelList(labels api.Value) string {
	var names []string
	for _, label := range labels.Items() {
		if name := label.S(); name != "" {
			names = append(names, name)
		}
	}
	return strings.Join(names, ", ")
}

func mailConversationSummary(conversation api.Value) string {
	messages := conversation.Get("messages_count").Int()
	status := mailNoteStatusDisplay(conversation)
	labels := mailLabelList(conversation.Get("labels"))
	return Join("  ",
		If(status != "", "["+status+"]"),
		If(labels != "", "labels: "+labels),
		If(!conversation.Get("read").Truthy(), "unread"),
		If(conversation.Get("starred").Truthy(), "starred"),
		If(messages > 1, Count(messages, "message")),
		If(conversation.Get("has_attachments").Truthy(), "attachments"),
	)
}

func mailStatus(message api.Value) string {
	read := "unread"
	if message.Get("read").Truthy() {
		read = "read"
	}
	return Join(", ",
		If(message.Get("draft").Truthy(), "draft"),
		read,
		If(message.Get("starred").Truthy(), "starred"),
		If(message.Get("archived").Truthy(), "archived"),
		If(message.Get("trashed").Truthy(), "in trash"),
		If(!message.Get("draft").Truthy(), "folder "+message.Get("folder").S()),
	)
}

func mailFolderSummary(mailbox api.Value) string {
	counts := mailbox.Get("counts")
	var names []string
	for _, folder := range mailbox.Get("folders").Items() {
		name := folder.S()
		var number int64
		label := ""
		switch name {
		case "inbox":
			number, label = counts.Get("inbox_unread").Int(), " unread"
		case "drafts":
			number = counts.Get("drafts").Int()
		case "junk":
			number, label = counts.Get("junk_unread").Int(), " unread"
		case "trash":
			number = counts.Get("trash").Int()
		}
		if number > 0 {
			name = fmt.Sprintf("%s (%d%s)", name, number, label)
		}
		names = append(names, name)
	}
	for _, folder := range mailbox.Get("custom_folders").Items() {
		name := folder.S()
		if unread := counts.Get("folders", name).Int(); unread > 0 {
			name = fmt.Sprintf("%s (%d unread)", name, unread)
		}
		names = append(names, name)
	}
	return strings.Join(names, ", ")
}

// shellEscape quotes a value for a shell command line, like Ruby's Shellwords.escape.
func shellEscape(value string) string {
	if value == "" {
		return "''"
	}
	var escaped strings.Builder
	for _, char := range value {
		switch {
		case char < 0x80 && (('a' <= char && char <= 'z') || ('A' <= char && char <= 'Z') || ('0' <= char && char <= '9')),
			strings.ContainsRune("_-.,:+/@", char), char >= 0x80:
			escaped.WriteRune(char)
		case char == '\n':
			escaped.WriteString("'\n'")
		default:
			escaped.WriteString("\\" + string(char))
		}
	}
	return escaped.String()
}
