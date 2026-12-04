package commands

import (
	"slices"
	"strings"

	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

var assignedDueFilters = []string{"overdue", "today", "week", "later"}
var assignedKinds = []string{"card", "todo"}

var assignedGroups = []struct{ key, label string }{
	{"overdue", "Overdue"},
	{"today", "Today"},
	{"next_7_days", "Next 7 days"},
	{"later", "Later"},
}

func assigned() []*Definition {
	return []*Definition{
		New("assigned", "Open cards and todos assigned to you or with a due date (leaves out a board's last column)", nil, []Flag{
			F("due", "WHEN", "Only items due by this point: "+strings.Join(assignedDueFilters, ", ")+" (today includes overdue; week includes overdue, today and next 7 days)"),
			F("kind", "KIND", "Only one kind: "+strings.Join(assignedKinds, ", ")),
			Switch("mine", "Only items assigned to you"),
		}, runAssigned),
	}
}

func runAssigned(ctx *Ctx, args *Args) error {
	due, hasDue := args.Flag("due")
	if hasDue && !slices.Contains(assignedDueFilters, due) {
		return api.Usagef("--due is one of %s.", strings.Join(assignedDueFilters, ", "))
	}
	kind, hasKind := args.Flag("kind")
	if hasKind && !slices.Contains(assignedKinds, kind) {
		return api.Usagef("--kind is one of %s.", strings.Join(assignedKinds, ", "))
	}

	call := map[string]any{}
	if hasDue {
		call["due"] = due
	}
	if hasKind {
		call["kind"] = kind
	}
	if args.On("mine") {
		call["mine"] = true
	}

	result, err := ctx.Call("assigned_list", call)
	if err != nil {
		return err
	}
	return ctx.Output(result, func() error {
		printed := 0
		for _, group := range assignedGroups {
			items := result.Get("groups", group.key).Items()
			if len(items) == 0 {
				continue
			}
			if printed > 0 {
				ctx.Blank()
			}
			ctx.Say(group.label)
			var rows [][]string
			for _, item := range items {
				rows = append(rows, []string{
					item.Get("ref").S(),
					item.Get("kind").S(),
					item.Get("title").S(),
					assignedSummary(item),
				})
			}
			ctx.Table(rows, 2)
			if total := result.Get("counts", group.key).Int(); total > int64(len(items)) {
				ctx.Sayf("  and %d more", total-int64(len(items)))
			}
			printed++
		}
		if printed == 0 {
			ctx.Say("Nothing due or assigned.")
		}
		return nil
	})
}

func assignedSummary(item api.Value) string {
	location := Join(" › ", item.Get("tool_name").S(), item.Get("container").S())
	return Join("  ",
		location,
		If(!item.Get("due_date").IsNull(), "due "+item.Get("due_date").S()),
		If(item.Get("assignee").Truthy(), "@"+item.Get("assignee", "name").S()),
		If(!item.Get("recurrence_rule").IsNull(), "repeats "+item.Get("recurrence_rule").S()),
	)
}
