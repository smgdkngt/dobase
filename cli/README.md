# dobase CLI

`dobase` works with your Dobase tools from the terminal: boards, todos, docs,
chat, notifications, mail, calendar and files. It talks to Dobase's
[MCP server](../docs/api/mcp.md), the same tools Claude uses there, and gets
the [API](../docs/api/README.md)'s own JSON back. It suits scripts and AI
assistants just as well as people.

It is a single program with nothing else to install, built for macOS, Linux
and Windows with every [release](https://github.com/smgdkngt/dobase/releases).

## Install

On macOS or Linux:

```bash
curl -fsSL https://raw.githubusercontent.com/smgdkngt/dobase/main/cli/install.sh | sh
```

The script downloads the build for your machine from the latest release,
checks its checksum and puts `dobase` in `~/.local/bin`. Set
`DOBASE_INSTALL_DIR` to put it elsewhere, or `DOBASE_VERSION` (a release such as
`2026.09.24`) to match an older Dobase server.

On Windows, download `dobase-x86_64-pc-windows-msvc.zip` from the
[latest release](https://github.com/smgdkngt/dobase/releases/latest) and put
`dobase.exe` somewhere on your `PATH`.

`dobase --version` shows which release you have. Run `dobase update` to update
to the latest release (and refresh the installed desktop app, if you have one).

Then sign in:

```bash
dobase login https://dobase.example.com
```

`login` shows a code and an address. Open it in any browser where you are
signed in to Dobase (your phone will do), check the code, and pick whether
`dobase` may change things or only read, and whether what it writes shows
under its own name or yours (pass `--agent` to preselect posting as an agent;
this happens automatically when `CLAUDECODE` is set). The terminal carries on by
itself. Nothing to copy, and no browser needed on the machine itself, so it
works over SSH too.
The connection is listed under **Profile → API**, where you can end it. It
ends by itself once the machine hasn't used it for thirty days.

To use a personal access token instead (Profile → API), run
`dobase login --token URL`, or pipe the token in. Either way the URL and the
token are saved in `~/.config/dobase/config.json`, readable only by you.
`DOBASE_URL` and `DOBASE_TOKEN` override the saved values, which is handy for
scripts or a second instance:

```bash
DOBASE_URL=http://localhost:3000 DOBASE_TOKEN=dobase_... dobase tool list
```

Pick **Read only** if you only want to look things up. A read-only token
can't change anything. `dobase logout` forgets the login and, for one made
with a code, ends it on the server too.

## Look around

Run `dobase` without anything after it and it opens as a full-screen app:
your tools and what's new, boards with their columns side by side, todo lists,
chats that keep up by themselves, documents, your agenda, files and mail.

```
     _       _
  __| | ___ | |__   __ _ ___  ___
 / _` |/ _ \| '_ \ / _` / __|/ _ \
| (_| | (_) | |_) | (_| \__ \  __/
 \__,_|\___/|_.__/ \__,_|___/\___|
```

Arrow keys (or `h j k l`) move, `enter` opens, `esc` goes back and `?` shows
the keys of the screen you're on. On a board, `c` adds a card and `H`/`L` move
it to the previous or next column; in a todo list, `space` ticks a todo off;
`e` renames and `d` sets a due date (`fri`, `+3`, `tomorrow`). In a chat, `i`
starts a message and scrolling up past the top loads older ones. Made a
mistake? `u` undoes the last change. `/` searches everything, `n` shows your
notifications, `]` and `[` hop between tools, and `o` opens whatever you're
looking at in the browser. `q` quits.

`o` and `--open` (on mail drafts) use Dobase installed as an app when there is
one: the app `dobase app install` made (see [As an app](#as-an-app)), Safari's
web app at `~/Applications/Dobase.app` on a Mac, or a Chrome, Edge or Vivaldi
app, which opens `web+dobase://` links. Otherwise they use your browser. Set
`DOBASE_APP` to the app to use when yours has another name, e.g.
`DOBASE_APP="/Applications/Our Tools.app"`.

Boards, todos, chats and your notifications keep up by themselves while you
look at them.

`dobase ui` does the same. When the output goes to a script or a pipe, plain
`dobase` prints the help instead.

## Use

```bash
dobase tool list                              # your tools, with ids and types
dobase card list "Product Launch"             # a board's columns and cards
dobase card create "Product Launch" "Fix login" --column "To Do" --assignee me --due tomorrow
dobase card move 1/21 Done
dobase todo finish 3/55
dobase doc show 4/9
dobase chat post "Team Chat" "Deploy is done"
dobase chat post "Team Chat" "The mockups" --attach home.png --attach cart.png
dobase help                                   # everything; `dobase help card` for one noun
```

- **TOOL** is a tool id or a unique part of its name.
- Things inside a tool are **TOOL/ID**, such as `1/21`. List commands print them.
- A **TEXT** value of `-` is read from stdin.
- `--html` sends formatted text as HTML.
- `--json` prints the raw API response.

## Events

`dobase events --follow` prints what happens in your tools as it happens, one
line of JSON per event: mail that comes in, cards that are made, moved or
commented on, chat messages. It is made for a program that should be told
instead of having to look, such as an AI assistant running it in the
background.

```bash
dobase events --follow                        # keep listening
dobase events --follow --kind mail --skip-own --name laptop
dobase events                                 # what happened since last time, then stop
dobase events --since 2h --tool "Product Launch"
```

It remembers the last event it printed, per `--name`, in
`~/.local/state/dobase/events/`. Stopped, restarted or cut off from the
network, it goes on where it was: nothing is missed. (Killed between printing
a line and noting it, it prints that one line again.)
The server keeps events for seven days; a listener that was away for longer
gets a line of kind `stream.gap` first. Between events it holds the MCP
server's stream open, over which the server only says that there is something
new, and it asks every five minutes besides. The [API's page on
events](../docs/api/events.md) describes what a line holds.

## Themes

```bash
dobase theme list                             # the built-in themes, * is yours
dobase theme set tokyo-night                  # `default` goes back to Dobase's own look
dobase theme font mono                        # everything in your monospace font; `default` undoes it
dobase theme sync                             # wear the theme your Omarchy desktop is on
dobase theme follow                           # ...and keep following it
```

On [Omarchy](https://omarchy.org), `dobase theme sync` reads the current theme's
`colors.toml` and sends its colours, so themes you installed or made yourself
come along too. `dobase theme follow` writes
`~/.config/omarchy/hooks/theme-set.d/dobase`, which Omarchy runs on every theme
switch; open Dobase pages change colour on the spot. `dobase theme follow --stop`
removes the hook. Anything else that has a `colors.toml` in that format works
with `dobase theme sync --file PATH --name NAME`.

The full-screen app wears your theme too: its accent, selection, card labels and
logo take the theme's colours, and it follows a switch within ten seconds.

## As an app

```bash
dobase app install                            # Dobase as an app of its own, apart from your browser
dobase app install --electron ~/electron.zip  # ...in an Electron you got yourself
dobase app open
dobase app remove                             # the app and the sign-in it kept
```

A browser can install Dobase as an app, but that app is still the browser: it
shares its windows, its sessions and its restarts, and on a Mac the system takes
the two for one program. `dobase app install` makes an app that is nobody's
browser. It runs in [Electron](https://www.electronjs.org), a Chromium that only
shows the Dobase you are logged in to, under the server's own name and icon and
with a sign-in of its own in `~/.local/share/dobase/data`. Sign in once in its
window.

- **On a Mac** the newest Electron is downloaded from its releases on GitHub
  (about 130 MB, checked against the release's checksums) and becomes
  `~/Applications/Dobase.app`, signed on your own machine.
- **On Linux** the app runs in the system's `electron` when there is one (on
  Arch: `pacman -S electron`), which your package manager then keeps up to date.
  Without one it downloads Electron into `~/.local/share/dobase/electron`. The
  app is a desktop entry, `~/.local/share/applications/dobase.desktop`.

Links to other sites that you follow in the app open in your own browser. `o`
and `--open` use this app from then on. A Dobase link with `/app` in front of
its path, such as `https://dobase.example.com/app/tools/12/mails`, opens in the
app when you click it in another program: the browser hands it on (it may ask
the first time) and keeps a tab with a way to open it there instead. The pages may notify you, and use the
camera, the microphone and the screen for calls; macOS asks about each once.

Run `dobase update` to update both the CLI and the app together (or
`dobase app install` to refresh only the app): it gets the newest Electron and
keeps the sign-in. The app and the CLI also check your server's manifest once a
day and let you know when they fall behind. `--electron` takes an Electron you
got yourself: its zip, or on Linux its program. macOS and Linux; on Windows,
install Dobase from the browser's menu.

## With Claude Code

This directory is also a Claude Code skill. `SKILL.md` tells Claude when and
how to use the CLI, including rules about sending mail, posting and deleting.
Install `dobase` as above, then copy the skill into your skills:

```bash
mkdir -p ~/.claude/skills/dobase
curl -fsSL https://raw.githubusercontent.com/smgdkngt/dobase/main/cli/SKILL.md -o ~/.claude/skills/dobase/SKILL.md
```

Run `dobase login` yourself first. Claude never needs to see your token.

## Development

The CLI is written in Go and lives in this directory, next to the app whose
API it uses. Build and test it with the Go tools:

```bash
go build .                   # ./dobase
go test ./...                # also checks that the commands in these docs exist
go vet ./...
gofmt -l .
```

Try it against `bin/dev` with `DOBASE_URL=http://localhost:3010` and a token
from Profile → API in `DOBASE_TOKEN` (`go run . tool list`).

The full-screen app lives in `internal/tui/`, drawn with
[tcell](https://github.com/gdamore/tcell). Its tests drive it with key presses
against a fake server on a simulated screen.

Commands are declared per noun in `internal/commands/*.go` with
`New("noun verb", summary, []string{ARGS}, []Flag{flags}, function)`; `dobase help`
is generated from those. Publishing a GitHub release builds the binaries and
attaches them to it (`.github/workflows/cli-release.yml`).
