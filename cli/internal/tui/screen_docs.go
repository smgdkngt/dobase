package tui

// Docs: the documents on the left, the one you open on the right.

import (
	"fmt"
	"slices"
	"strings"

	"github.com/smgdkngt/dobase/cli/internal/api"
	"github.com/smgdkngt/dobase/cli/internal/command"
)

var docsHints = []hint{{"↑↓", "choose"}, {"enter", "read"}, {"tab", "switch pane"}, {"o", "browser"}, {"esc", "home"}}

var docsHelp = []hint{
	{"↑ ↓ / j k", "Choose a document, or scroll it"},
	{"enter", "Read the document"},
	{"tab", "Switch between the list and the document"},
	{"o", "Open the document in your browser to edit it"},
	{"r", "Reload"},
	{"esc", "Back to the list, then home"},
}

type Docs struct {
	notLive
	tool        api.Value
	documents   []api.Value
	page        int64
	totalPages  int64
	loadingMore bool
	selected    int
	open        *api.Value
	reading     bool
	scroll      int
}

func fetchDocsPage(app *App, tool api.Value, page int64) (api.Value, error) {
	args := Args{"tool_id": tool.Get("id")}
	if page > 1 {
		args["page"] = page
	}
	return app.read("doc_list", args)
}

func loadDocs(app *App, tool api.Value) (*Docs, error) {
	return loadDocsPages(app, tool, 1)
}

func loadDocsPages(app *App, tool api.Value, pages int64) (*Docs, error) {
	if pages < 1 {
		pages = 1
	}
	first, err := fetchDocsPage(app, tool, 1)
	if err != nil {
		return nil, err
	}
	screen := &Docs{
		tool:       tool,
		documents:  slices.Clone(first.Get("documents").Items()),
		page:       max(first.Get("page").Int(), 1),
		totalPages: max(first.Get("total_pages").Int(), 1),
	}
	limit := min(pages, screen.totalPages)
	for p := screen.page + 1; p <= limit; p++ {
		more, err := fetchDocsPage(app, tool, p)
		if err != nil {
			return nil, err
		}
		screen.appendPage(more, p)
	}
	return screen, nil
}

func (s *Docs) hasMore() bool { return s.page < s.totalPages }

func (s *Docs) appendPage(more api.Value, requested int64) {
	known := make(map[int64]bool, len(s.documents))
	for _, doc := range s.documents {
		known[doc.Get("id").Int()] = true
	}
	for _, doc := range more.Get("documents").Items() {
		if id := doc.Get("id").Int(); !known[id] {
			s.documents = append(s.documents, doc)
			known[id] = true
		}
	}
	s.page = max(more.Get("page").Int(), requested)
	s.totalPages = max(more.Get("total_pages").Int(), s.page)
}

func (s *Docs) loadMore(fx *Fx) {
	if !s.hasMore() || s.loadingMore {
		return
	}
	s.loadingMore = true
	tool, nextPage := s.tool, s.page+1
	fx.job("Loading more documents", func(app *App) error {
		more, err := fetchDocsPage(app, tool, nextPage)
		s.loadingMore = false
		if err != nil {
			return err
		}
		if docs, ok := app.screen.(*Docs); ok {
			docs.appendPage(more, nextPage)
		}
		return nil
	})
}

func (s *Docs) Tool() (api.Value, bool) { return s.tool, true }
func (s *Docs) Hints() []hint           { return docsHints }
func (s *Docs) Help() []hint            { return docsHelp }

// show shows document on the right, selecting it in the list.
func (s *Docs) show(document api.Value) {
	if position := slices.IndexFunc(s.documents, func(other api.Value) bool { return other.Get("id").Equal(document.Get("id")) }); position >= 0 {
		s.selected = position
	}
	s.open = &document
	s.reading = true
	s.scroll = 0
}

func (s *Docs) Refresh() Job {
	tool, selected, pages := s.tool, s.selected, max(s.page, 1)
	var open int64
	hasOpen := s.open != nil
	if hasOpen {
		open = s.open.Get("id").Int()
	}
	return func(app *App) error {
		fresh, err := loadDocsPages(app, tool, pages)
		if err != nil {
			return err
		}
		fresh.selected = min(selected, sat(len(fresh.documents)-1))
		if hasOpen {
			document, err := app.read("doc_show", Args{"tool_id": tool.Get("id"), "document_id": open})
			if err != nil {
				return err
			}
			fresh.open = &document
		}
		if docs, ok := app.screen.(*Docs); ok {
			fresh.reading = docs.reading
			fresh.scroll = docs.scroll
			app.screen = fresh
		}
		return nil
	}
}

func (s *Docs) Key(key Key, view *View, fx *Fx) bool {
	switch {
	case key.OneOf(KeyTab, KeyBackTab):
		s.reading = !s.reading && s.open != nil
	case key.Code == KeyEsc && s.reading:
		s.reading = false
	case (key.Code == KeyEnter || key.Code == KeyRight || key.Is('l')) && !s.reading:
		if s.selected >= len(s.documents) {
			return true
		}
		tool, id := s.tool.Get("id"), s.documents[s.selected].Get("id")
		fx.job("Opening the document", func(app *App) error {
			document, err := app.read("doc_show", Args{"tool_id": tool, "document_id": id})
			if err != nil {
				return err
			}
			if docs, ok := app.screen.(*Docs); ok {
				docs.show(document)
			}
			return nil
		})
	case (key.Code == KeyLeft || key.Is('h')) && s.reading:
		s.reading = false
	case (key.Code == KeyDown || key.Is('j')) && s.reading:
		s.scroll++
	case (key.Code == KeyUp || key.Is('k')) && s.reading:
		s.scroll = sat(s.scroll - 1)
	case (key.Code == KeyPageDown || key.Is(' ')) && s.reading:
		s.scroll += 15
	case key.Code == KeyPageUp && s.reading:
		s.scroll = sat(s.scroll - 15)
	case key.Is('o'):
		var document *api.Value
		if s.reading {
			document = s.open
		} else if s.selected < len(s.documents) {
			document = &s.documents[s.selected]
		}
		if document == nil {
			return false
		}
		fx.openURL = ptr(fmt.Sprintf("/tools/%s/docs/documents/%s", s.tool.Get("id").S(), document.Get("id").S()))
	case !s.reading:
		moved := moveSelection(&s.selected, len(s.documents), key)
		if moved && len(s.documents) > 0 && s.selected == len(s.documents)-1 &&
			(key.Code == KeyDown || key.Is('j') || key.Code == KeyPageDown || key.Code == KeyEnd || key.Is('G')) {
			s.loadMore(fx)
		}
		return moved
	default:
		return false
	}
	return true
}

func (s *Docs) Draw(b *Buffer, area Rect, view *View) {
	listArea, pageArea := splitPercentages(area, 32)

	width := sat(listArea.W - 4)
	block := panel(toolIcon("docs")+" "+s.tool.Get("name").S(), !s.reading)
	if s.loadingMore {
		note := StyledLine(" ↓ loading more… ", dim()).Centered()
		block.TitleBottom = &note
	} else if s.hasMore() {
		note := StyledLine(fmt.Sprintf(" %d loaded · ↓ more ", len(s.documents)), dim()).Centered()
		block.TitleBottom = &note
	}
	if len(s.documents) == 0 {
		Paragraph{Lines: []Line{RawLine("No documents yet.")}, Style: dim(), Block: block}.Render(b, listArea)
	} else {
		items := make([]ListItem, len(s.documents))
		for i, document := range s.documents {
			editing := ""
			if document.Get("locked").Truthy() {
				editing = " ✎ " + document.Get("locked_by", "name").S()
			}
			items[i] = Item(
				StyledLine(truncate(document.Get("title").S(), width), bold()),
				StyledLine(ago(document.Get("updated_at"))+editing, dim()))
		}
		List{Items: items, Block: block, Highlight: selected()}.Render(b, listArea, s.selected)
	}

	if s.open == nil {
		Paragraph{Lines: []Line{RawLine(""), StyledLine("Press enter to read a document 📖", dim()).Centered()}, Block: panel("📖", false)}.Render(b, pageArea)
		return
	}
	document := *s.open
	lines := []Line{
		StyledLine(fmt.Sprintf("Edited %s by %s", ago(document.Get("updated_at")), document.Get("updated_by", "name").S()), dim()),
		RawLine(""),
	}
	content := document.Get("content").S()
	if strings.TrimSpace(content) == "" {
		lines = append(lines, StyledLine("(empty)", dim()))
	}
	for _, line := range splitLines(command.Clean(content)) {
		lines = append(lines, RawLine(line))
	}
	frame := panel(document.Get("title").S(), s.reading)
	// Scrolling stops with the last line in view.
	page := frame.Inner(pageArea)
	s.scroll = min(s.scroll, sat(wrappedHeight(lines, page.W, false)-page.H))
	Paragraph{Lines: lines, Wrap: true, Block: frame, Scroll: s.scroll}.Render(b, pageArea)
}
