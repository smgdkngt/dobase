package commands

import (
	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

func update() []*Definition {
	return []*Definition{
		New("update", "Update dobase (and the installed app, if there is one) to the latest release", nil,
			[]Flag{Switch("check", "Check whether dobase can update and if a newer release is available, without downloading")}, updateCLI),
	}
}

func updateCLI(ctx *Ctx, args *Args) error {
	if args.On("check") {
		result, err := CheckUpdate()
		if err != nil {
			return err
		}
		return ctx.Output(api.Object("version", result.Version, "current_version", result.CurrentVersion, "path", result.Path, "up_to_date", result.UpToDate, "writable", true), func() error {
			if result.UpToDate {
				ctx.Sayf("dobase %s is up to date.", result.CurrentVersion)
			} else {
				ctx.Sayf("dobase %s is available (you have %s).", result.Version, result.CurrentVersion)
			}
			return nil
		})
	}
	tell := ctx.Say
	if ctx.JSON {
		tell = func(string) {}
	}
	result, err := UpdateCLI(tell)
	if err != nil {
		return err
	}
	return ctx.Output(api.Object("version", result.Version, "path", result.Path, "up_to_date", result.UpToDate, "app_updated", result.AppUpdated, "app_deferred", result.AppDeferred, "app_server", result.AppServer, "app_name", result.AppName), func() error {
		if result.UpToDate {
			ctx.Sayf("dobase %s is up to date.", result.Version)
			return nil
		}
		ctx.Sayf("Updated dobase to %s.", result.Version)
		if result.AppUpdated {
			ctx.Sayf("Updated %s (%s).", result.AppName, result.AppServer)
		} else if result.AppDeferred {
			ctx.Sayf("%s is open; it will update itself the next time you start it.", result.AppName)
		}
		return nil
	})
}
