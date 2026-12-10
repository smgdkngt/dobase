// Package cli finds the command in the arguments, runs it, and prints help.
package cli

import (
	"fmt"
	"io"
	"os"
	"slices"
	"sort"
	"strings"
	"time"

	"golang.org/x/term"

	"github.com/smgdkngt/dobase/cli/internal/api"
	"github.com/smgdkngt/dobase/cli/internal/command"
	"github.com/smgdkngt/dobase/cli/internal/commands"
	"github.com/smgdkngt/dobase/cli/internal/config"
	"github.com/smgdkngt/dobase/cli/internal/tui"
)

// Version is set at build time: go build -ldflags "-X github.com/smgdkngt/dobase/cli/internal/cli.Version=2026.09.24".
var Version = "dev"

const intro = `dobase: work in your Dobase tools from the command line.

Usage: dobase NOUN VERB [ARGS] [OPTIONS] [--json]

TOOL is a tool id or (part of) its name. Things inside a tool are TOOL/ID,
e.g. 12/104; list commands print these references. A TEXT value of "-" is
read from stdin. --json prints the raw API response instead of text. After
"--" everything is an argument, for a TEXT such as "--force".
` + "`dobase help NOUN`" + ` or ` + "`dobase help COMMAND`" + ` shows its options.`

var stderrIsTerminal = func(w io.Writer) bool {
	f, ok := w.(*os.File)
	return ok && term.IsTerminal(int(f.Fd()))
}

func init() {
	command.Version = Version
	commands.RunApp = func(ctx *command.Ctx) error { return tui.Run(ctx.Config, ctx.UserAgent) }
}

func userAgent() string { return "dobase-cli/" + Version }

// Run runs the CLI and returns its exit status.
func Run(argv []string, out, errOut io.Writer) int {
	definitions := commands.Definitions()
	argv, json := withoutJSON(argv)

	first := ""
	if len(argv) > 0 {
		first = argv[0]
	}
	switch {
	// A person at a terminal gets the app; scripts and pipes get the help.
	case len(argv) == 0 && !json && term.IsTerminal(int(os.Stdin.Fd())) && term.IsTerminal(int(os.Stdout.Fd())):
		if err := tui.Run(&config.Config{}, userAgent()); err != nil {
			fmt.Fprintf(errOut, "Error: %s\n", command.Clean(err.Error()))
			return 1
		}
		return 0
	case len(argv) == 0 || first == "help" || first == "--help" || first == "-h":
		var topic []string
		if len(argv) > 1 {
			topic = argv[1:]
		}
		if !help(definitions, topic, out) {
			reportUnknown(definitions, topic, errOut)
			return 2
		}
		return 0
	case first == "--version" || first == "version":
		fmt.Fprintf(out, "dobase %s\n", Version)
		return 0
	}

	definition, rest := find(definitions, argv)
	if definition == nil {
		reportUnknown(definitions, argv, errOut)
		return 2
	}

	command.Version = Version
	args, err := definition.Parse(rest)
	var updateNotice <-chan string
	if err == nil {
		cfg := &config.Config{}
		if !json && Version != "dev" && definition.Name != "update" && stderrIsTerminal(errOut) {
			updateNotice = command.StartUpdateCheck(cfg.URL(), Version)
		}
		ctx := command.NewCtx(cfg, out, json, userAgent())
		ctx.Err = errOut
		err = definition.Run(ctx, args)
		// The command's session on the server ends with the command
		ctx.Close()
	}
	if updateNotice != nil {
		select {
		case msg := <-updateNotice:
			if msg != "" {
				fmt.Fprintln(errOut, msg)
			}
		case <-time.After(300 * time.Millisecond):
		}
	}
	if err == nil {
		return 0
	}
	switch api.KindOf(err) {
	case api.Help:
		fmt.Fprint(out, err.Error())
		return 0
	case api.Usage:
		fmt.Fprintln(errOut, command.Clean(strings.TrimRight(err.Error(), " \t\r\n")))
		return 2
	}
	fmt.Fprintf(errOut, "Error: %s\n", command.Clean(err.Error()))
	return 1
}

// withoutJSON takes --json out of the arguments and says whether it was there.
// After "--" it's an argument like any other.
func withoutJSON(argv []string) ([]string, bool) {
	end := slices.Index(argv, "--")
	if end < 0 {
		end = len(argv)
	}
	options := slices.DeleteFunc(slices.Clone(argv[:end]), func(arg string) bool { return arg == "--json" })
	return append(options, argv[end:]...), len(options) < end
}

func find(definitions []*command.Definition, argv []string) (*command.Definition, []string) {
	for n := min(3, len(argv)); n >= 1; n-- {
		name := strings.Join(argv[:n], " ")
		for _, definition := range definitions {
			if definition.Name == name {
				return definition, argv[n:]
			}
		}
	}
	return nil, nil
}

type group struct {
	noun    string
	members []*command.Definition
}

// groups are the commands by noun: general ones first, then tools, then the rest by name.
func groups(definitions []*command.Definition) []group {
	var groups []group
	for _, definition := range definitions {
		index := slices.IndexFunc(groups, func(g group) bool { return g.noun == definition.Noun() })
		if index < 0 {
			groups = append(groups, group{noun: definition.Noun()})
			index = len(groups) - 1
		}
		groups[index].members = append(groups[index].members, definition)
	}
	rank := func(noun string) int {
		switch noun {
		case "":
			return 0
		case "tool":
			return 1
		}
		return 2
	}
	sort.SliceStable(groups, func(i, j int) bool {
		a, b := groups[i].noun, groups[j].noun
		if rank(a) != rank(b) {
			return rank(a) < rank(b)
		}
		return rank(a) == 2 && a < b
	})
	return groups
}

func help(definitions []*command.Definition, topic []string, out io.Writer) bool {
	summary := func(noun string) string {
		for _, n := range commands.Nouns() {
			if n.Name == noun {
				return n.Summary
			}
		}
		return ""
	}
	groups := groups(definitions)

	if len(topic) > 0 {
		if definition, rest := find(definitions, topic); definition != nil && len(rest) == 0 {
			fmt.Fprint(out, definition.Help())
			return true
		}
		if len(topic) == 1 {
			for _, g := range groups {
				if g.noun != topic[0] {
					continue
				}
				fmt.Fprintf(out, "%s: %s\n\n", g.noun, summary(g.noun))
				printMembers(g.members, out)
				return true
			}
		}
		prefix := strings.Join(topic, " ") + " "
		var matched []*command.Definition
		for _, definition := range definitions {
			if strings.HasPrefix(definition.Name, prefix) {
				matched = append(matched, definition)
			}
		}
		if len(matched) > 0 {
			printMembers(matched, out)
			return true
		}
		return false
	}

	fmt.Fprintln(out, intro)
	for _, g := range groups {
		fmt.Fprintln(out)
		if g.noun == "" {
			fmt.Fprintln(out, "General")
		} else {
			fmt.Fprintf(out, "%s: %s\n", g.noun, summary(g.noun))
		}
		width := 0
		for _, definition := range g.members {
			width = max(width, command.Width(definition.Usage()))
		}
		for _, definition := range g.members {
			fmt.Fprintf(out, "  %s  %s\n", command.Ljust(definition.Usage(), width), definition.Summary)
		}
	}
	return true
}

func printMembers(members []*command.Definition, out io.Writer) {
	for _, definition := range members {
		fmt.Fprintf(out, "  %s\n", definition.Usage())
		fmt.Fprintf(out, "      %s\n", definition.Summary)
		for _, flag := range definition.Flags {
			fmt.Fprintf(out, "      %s %s\n", command.Ljust(flag.Label(), 26), flag.Description)
		}
		fmt.Fprintln(out)
	}
}

func reportUnknown(definitions []*command.Definition, argv []string, errOut io.Writer) {
	fmt.Fprintf(errOut, "Unknown command: dobase %s\n", strings.Join(argv, " "))
	knownNoun := false
	if len(argv) > 0 {
		for _, g := range groups(definitions) {
			if g.noun != "" && g.noun == argv[0] {
				knownNoun = true
				break
			}
		}
	}
	if suggestions := didYouMean(definitions, argv, knownNoun); len(suggestions) == 1 {
		fmt.Fprintf(errOut, "Did you mean `dobase %s`?\n", suggestions[0])
	} else if len(suggestions) > 1 {
		quoted := make([]string, len(suggestions))
		for i, s := range suggestions {
			quoted[i] = "`dobase " + s + "`"
		}
		fmt.Fprintf(errOut, "Did you mean: %s?\n", strings.Join(quoted, ", "))
	}
	if knownNoun {
		fmt.Fprintf(errOut, "Run `dobase help %s` to see all %s commands.\n", argv[0], argv[0])
	} else {
		fmt.Fprintln(errOut, "Run `dobase help` to see all commands.")
	}
}

type suggestion struct {
	name     string
	distance int
}

func didYouMean(definitions []*command.Definition, argv []string, knownNoun bool) []string {
	if len(argv) == 0 {
		return nil
	}
	var pool []string

	if knownNoun {
		if len(argv) == 1 {
			return nil
		}
		query := strings.Join(argv[:min(3, len(argv))], " ")
		two := argv[0] + " " + argv[1]
		for _, definition := range definitions {
			if definition.Noun() == argv[0] {
				pool = append(pool, definition.Name)
			}
		}
		var best []suggestion
		for _, name := range pool {
			d := editDistance(two, name)
			if len(argv) >= 3 {
				d = min(d, editDistance(query, name))
			}
			if d <= 2 {
				best = append(best, suggestion{name: name, distance: d})
			}
		}
		return topCandidates(best)
	}

	var queries []string
	queries = append(queries, argv[0])
	if len(argv) >= 2 {
		queries = append(queries, argv[0]+" "+argv[1])
	}
	if len(argv) >= 3 {
		queries = append(queries, argv[0]+" "+argv[1]+" "+argv[2])
	}

	seen := map[string]bool{}
	add := func(name string) {
		if !seen[name] {
			seen[name] = true
			pool = append(pool, name)
		}
	}
	for _, definition := range definitions {
		if len(argv) == 1 {
			if definition.Noun() == "" {
				add(definition.Name)
			} else {
				add(definition.Noun())
			}
		} else {
			add(definition.Name)
		}
	}

	var best []suggestion
	for _, name := range pool {
		d := 1 << 30
		for _, q := range queries {
			if len(q) <= 1 {
				continue
			}
			dist := editDistance(q, name)
			if dist < len(q) && dist < d {
				d = dist
			}
		}
		if d <= 2 {
			best = append(best, suggestion{name: name, distance: d})
		}
	}
	return topCandidates(best)
}

func topCandidates(best []suggestion) []string {
	if len(best) == 0 {
		return nil
	}
	sort.Slice(best, func(i, j int) bool {
		if best[i].distance != best[j].distance {
			return best[i].distance < best[j].distance
		}
		return best[i].name < best[j].name
	})
	maxDist := best[0].distance
	var names []string
	for _, item := range best {
		if item.distance > maxDist || len(names) >= 3 {
			break
		}
		names = append(names, item.name)
	}
	return names
}

func editDistance(a, b string) int {
	ra, rb := []rune(strings.ToLower(a)), []rune(strings.ToLower(b))
	prev := make([]int, len(rb)+1)
	curr := make([]int, len(rb)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ra); i++ {
		curr[0] = i
		for j := 1; j <= len(rb); j++ {
			cost := 1
			if ra[i-1] == rb[j-1] {
				cost = 0
			}
			curr[j] = min(prev[j]+1, curr[j-1]+1, prev[j-1]+cost)
		}
		prev, curr = curr, prev
	}
	return prev[len(rb)]
}
