package commands

import (
	"strconv"
	"strings"

	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

func contentFlags() []Flag {
	return []Flag{
		F("content", "TEXT", "Content (plain text, HTML with --html, or Markdown with --markdown)"),
		Switch("html", "The content is HTML"),
		Switch("markdown", "The content is Markdown"),
	}
}

func ifUpdatedAtFlag() Flag {
	return F("if-updated-at", "TIME", "Only write if the document's updated_at still matches this ISO 8601 timestamp")
}

func docs() []*Definition {
	return []*Definition{
		New("doc list", "List the documents in a docs tool, last edited first", []string{"TOOL"},
			[]Flag{
				F("search", "QUERY", "Only documents whose title or text matches"),
				F("page", "N", "Page (30 documents per page)"),
			}, listDocs),
		New("doc show", "Show a document with its content", []string{"TOOL/DOC"},
			[]Flag{
				Switch("html", "Print the content as HTML instead of plain text"),
				Switch("markdown", "Print the content as Markdown instead of plain text"),
			}, showDoc),
		New("doc create", "Create a document", []string{"TOOL", "TITLE"}, contentFlags(), createDoc),
		New("doc update", "Rename a document or replace its content (refused while someone else is editing it)", []string{"TOOL/DOC"},
			append(append([]Flag{F("title", "TEXT", "New title")}, contentFlags()...), ifUpdatedAtFlag()), updateDoc),
		New("doc append", "Append text to the end of a document (refused while someone else is editing it)", []string{"TOOL/DOC", "TEXT"},
			[]Flag{
				Switch("html", "TEXT is HTML"),
				Switch("markdown", "TEXT is Markdown"),
				ifUpdatedAtFlag(),
			}, appendDoc),
		New("doc edit", "Replace a passage that appears once in a document (refused while someone else is editing it)", []string{"TOOL/DOC"},
			[]Flag{
				F("replace", "OLD", "Exact plain text to replace (must appear once; - reads stdin)"),
				F("with", "NEW", "Replacement text (- reads stdin; empty removes the match)"),
				Switch("markdown", "Format the replacement text as inline Markdown"),
				ifUpdatedAtFlag(),
			}, editDoc),
		New("doc delete", "Delete a document permanently", []string{"TOOL/DOC"}, nil, deleteDoc),
	}
}

func listDocs(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "docs")
	if err != nil {
		return err
	}
	search, hasSearch := args.Flag("search")
	page, hasPage := args.Flag("page")

	params := map[string]any{"tool_id": tool.Get("id")}
	if hasSearch {
		params["query"] = search
	}
	if hasPage {
		if n, err := strconv.ParseInt(strings.TrimSpace(page), 10, 64); err == nil {
			params["page"] = n
		} else {
			params["page"] = page
		}
	}
	docs, err := ctx.Call("doc_list", params)
	if err != nil {
		return err
	}

	return ctx.Output(docs, func() error {
		ctx.Sayf("%s (docs %s) %s", tool.Get("name").S(), tool.Get("id").S(), docs.Get("url").S())
		if totalPages := docs.Get("total_pages").Int(); totalPages > 1 || hasSearch {
			matching := If(hasSearch, " matching "+Quoted(search))
			ctx.Sayf("%s%s, page %d of %d", Count(docs.Get("total_count").Int(), "document"), matching,
				max(docs.Get("page").Int(), 1), max(totalPages, 1))
		}
		ctx.Blank()
		documents := docs.Get("documents").Items()
		if len(documents) == 0 {
			ctx.Say("  (no documents)")
		}
		var rows [][]string
		for _, document := range documents {
			rows = append(rows, []string{tool.Get("id").S() + "/" + document.Get("id").S(), document.Get("title").S(), documentSummary(document)})
		}
		ctx.Table(rows, 2)
		return nil
	})
}

func showDoc(ctx *Ctx, args *Args) error {
	if args.On("html") && args.On("markdown") {
		return api.Usagef("Use either --html or --markdown, not both.")
	}
	tool, id, err := ctx.ToolAndID(args.At(0), "docs", "doc")
	if err != nil {
		return err
	}
	document, err := ctx.Call("doc_show", toolArgs("tool_id", tool.Get("id"), "document_id", id))
	if err != nil {
		return err
	}

	return ctx.Output(document, func() error {
		ctx.Sayf("%s (doc %s/%s)", document.Get("title").S(), tool.Get("id").S(), document.Get("id").S())
		ctx.Field("Docs", tool.Get("name").S())
		ctx.Field("Editing", If(document.Get("locked").Truthy(), document.Get("locked_by", "name").S()+" has it open in the editor"))
		ctx.Field("Created", Join(" by ", Moment(document.Get("created_at")), document.Get("creator", "name").S()))
		ctx.Field("Updated", Join(" by ", Moment(document.Get("updated_at")), document.Get("updated_by", "name").S()))
		ctx.Field("URL", document.Get("url").S())
		ctx.Blank()

		content := document.Get("content").S()
		if args.On("html") {
			content = document.Get("content_html").S()
		} else if args.On("markdown") {
			content = document.Get("content_markdown").S()
		}
		if isBlank(content) {
			content = "(empty)"
		}
		ctx.Say(content)
		return nil
	})
}

func createDoc(ctx *Ctx, args *Args) error {
	if args.On("html") && args.On("markdown") {
		return api.Usagef("Use either --html or --markdown, not both.")
	}
	tool, err := ctx.Tool(args.At(0), "docs")
	if err != nil {
		return err
	}
	attributes := map[string]any{"title": args.At(1)}
	formatKey := "html"
	if content, ok := args.Flag("content"); ok {
		if attributes["content"], formatKey, err = richTextArgs(ctx, content, args.On("html"), args.On("markdown")); err != nil {
			return err
		}
	}

	attributes["tool_id"], attributes[formatKey] = tool.Get("id"), true
	document, err := ctx.Call("doc_create", attributes)
	if err != nil {
		return err
	}
	return ctx.Output(document, func() error {
		ctx.Sayf("Created doc %s/%s %s: %s", tool.Get("id").S(), document.Get("id").S(), Quoted(document.Get("title").S()), document.Get("url").S())
		return nil
	})
}

func updateDoc(ctx *Ctx, args *Args) error {
	if args.On("html") && args.On("markdown") {
		return api.Usagef("Use either --html or --markdown, not both.")
	}
	tool, id, err := ctx.ToolAndID(args.At(0), "docs", "doc")
	if err != nil {
		return err
	}
	attributes := map[string]any{}
	if title, ok := args.Flag("title"); ok {
		attributes["title"] = title
	}
	formatKey := "html"
	if content, ok := args.Flag("content"); ok {
		if attributes["content"], formatKey, err = richTextArgs(ctx, content, args.On("html"), args.On("markdown")); err != nil {
			return err
		}
	}
	if len(attributes) == 0 {
		return api.Usagef("Nothing to update. See `dobase help doc`.")
	}
	if ifUpdatedAt, ok := args.Flag("if-updated-at"); ok {
		attributes["if_updated_at"] = ifUpdatedAt
	}

	attributes["tool_id"], attributes["document_id"], attributes[formatKey] = tool.Get("id"), id, true
	document, err := ctx.Call("doc_update", attributes)
	if err != nil {
		return err
	}
	return ctx.Output(document, func() error {
		ctx.Sayf("Updated doc %s/%s %s.", tool.Get("id").S(), document.Get("id").S(), Quoted(document.Get("title").S()))
		return nil
	})
}

func appendDoc(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "docs", "doc")
	if err != nil {
		return err
	}
	content, formatKey, err := richTextArgs(ctx, args.At(1), args.On("html"), args.On("markdown"))
	if err != nil {
		return err
	}
	attributes := map[string]any{"tool_id": tool.Get("id"), "document_id": id, "content": content, formatKey: true}
	if ifUpdatedAt, ok := args.Flag("if-updated-at"); ok {
		attributes["if_updated_at"] = ifUpdatedAt
	}
	document, err := ctx.Call("doc_append", attributes)
	if err != nil {
		return err
	}
	return ctx.Output(document, func() error {
		ctx.Sayf("Appended to doc %s/%s %s.", tool.Get("id").S(), document.Get("id").S(), Quoted(document.Get("title").S()))
		return nil
	})
}

func editDoc(ctx *Ctx, args *Args) error {
	replaceRaw, hasReplace := args.Flag("replace")
	withRaw, hasWith := args.Flag("with")
	if !hasReplace || !hasWith {
		return api.Usagef("Give both --replace and --with. See `dobase help doc`.")
	}
	if replaceRaw == "-" && withRaw == "-" {
		return api.Usagef("Only one of --replace or --with can read from stdin (-).")
	}
	tool, id, err := ctx.ToolAndID(args.At(0), "docs", "doc")
	if err != nil {
		return err
	}
	replaceText, err := ctx.Text(replaceRaw)
	if err != nil {
		return err
	}
	withText, err := ctx.Text(withRaw)
	if err != nil {
		return err
	}
	attributes := map[string]any{"tool_id": tool.Get("id"), "document_id": id, "replace": replaceText, "with": withText}
	if args.On("markdown") {
		attributes["markdown"] = true
	}
	if ifUpdatedAt, ok := args.Flag("if-updated-at"); ok {
		attributes["if_updated_at"] = ifUpdatedAt
	}
	document, err := ctx.Call("doc_edit", attributes)
	if err != nil {
		return err
	}
	return ctx.Output(document, func() error {
		ctx.Sayf("Edited doc %s/%s %s.", tool.Get("id").S(), document.Get("id").S(), Quoted(document.Get("title").S()))
		return nil
	})
}

func deleteDoc(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "docs", "doc")
	if err != nil {
		return err
	}
	if _, err := ctx.Call("doc_delete", toolArgs("tool_id", tool.Get("id"), "document_id", id, "confirm", true)); err != nil {
		return err
	}
	return ctx.Output(api.Null, func() error {
		ctx.Sayf("Deleted doc %s/%d.", tool.Get("id").S(), id)
		return nil
	})
}

func documentSummary(document api.Value) string {
	edited := ""
	if at := Moment(document.Get("updated_at")); at != "" {
		edited = "edited " + at
	}
	return Join("  ",
		Join(" by ", edited, document.Get("updated_by", "name").S()),
		If(document.Get("locked").Truthy(), document.Get("locked_by", "name").S()+" is editing"),
	)
}
