package commands

import (
	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

func update() []*Definition {
	return []*Definition{
		New("update", "Update dobase (and the installed app, if there is one) to the latest release", nil, nil, updateCLI),
	}
}

func updateCLI(ctx *Ctx, _ *Args) error {
	tell := ctx.Say
	if ctx.JSON {
		tell = func(string) {}
	}
	result, err := UpdateCLI(tell)
	if err != nil {
		return err
	}
	return ctx.Output(api.Object("version", result.Version, "path", result.Path, "app_updated", result.AppUpdated, "app_server", result.AppServer, "app_name", result.AppName), func() error {
		ctx.Sayf("Updated dobase to %s.", result.Version)
		if result.AppUpdated {
			ctx.Sayf("Updated %s (%s).", result.AppName, result.AppServer)
		}
		return nil
	})
}
