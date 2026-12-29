---
name: verify
description: Check a change to Dobase from start to finish - start the app on example data, sign in, open the screens in a headless browser at a desktop's and a phone's size, press what changed, and run the tests that belong to it. Use it after changing a view, style, script, controller or model, before a commit or pull request, or when asked for a screenshot of the app.
---

# Verify a change

Everything here is local: this checkout's own development database, example people, a mailbox
on servers that don't exist. Never check a change against a real installation.

## 1. Start the app

Before or after making the change, either works; with the app running first you can take a picture of
how it was. From the root of the checkout or worktree:

```bash
bundle check || bundle install
bin/rails db:prepare
bin/rails runner .claude/skills/verify/seed.rb   # the example workspace; prints each tool's address
bin/rails tailwindcss:build                      # again after every change to a stylesheet or a class in a view
mkdir -p tmp/pids log
nohup bin/rails server -p 3010 -b 127.0.0.1 -P tmp/pids/verify.pid > log/verify.log 2>&1 &
until curl -sf -o /dev/null http://localhost:3010/up; do sleep 1; done
```

- Is 3010 taken (`curl` answers before you started anything)? That is another checkout's
  server, showing other code. Take another port and pass it on: `PORT=3011` before `look.rb`.
- `seed.rb` leaves a database that has other people in it alone and says so. Use a fresh
  worktree then; don't reset a database you didn't make.
- Ruby, views and scripts are reloaded by themselves. After a change in `config/`, `lib/` or a
  locale file, restart the server.

Sign in as `sophie@moonshot-snacks.com` with `password123`; marcus@, priya@ and jake@ are the
others. Sophie shares some tools with them, for trying what two people see.

## 2. Look at it

```bash
ruby .claude/skills/verify/look.rb                      # the main screens, desktop and phone
ruby .claude/skills/verify/look.rb "Launch Tasks"       # one tool by its name
ruby .claude/skills/verify/look.rb --phone /tools/8/mails/3
```

It signs in, takes a picture of each page into `tmp/verify/`, and says `LOOK` where the page or
a script failed. **Open the pictures and look at them**: `ok` only says nothing broke.

Something that shows after a click goes in a steps file, plain Ruby:

```ruby
# tmp/steps.rb:  ruby .claude/skills/verify/look.rb --steps tmp/steps.rb "Launch Tasks"
click "Add item"                                  # a button or link by its words or label, or CSS
fill "textarea[name='item[title]']", "Order stickers"
click "Add"
see "Order stickers"                              # waits for it, and fails when it doesn't come
```

The picture is `tmp/verify/launch-tasks-desktop-steps.png`, beside the plain one. The steps run once
for each size on the same database, so what they add is there twice, and `see` in the second run
may find the first one's. Use `--desktop` or `--phone` alone, or put `#{size}` in the text.

`browser` is there too (Selenium), and `size` (`:desktop` or `:phone`).

If Chrome doesn't start on Linux ("No usable sandbox", or it stops at once), put `NO_SANDBOX=1`
before the command. That works for `look.rb`, `bin/system-test` and `bin/screenshots`. Without
Google Chrome they use Chrome for Testing from `~/.cache/selenium`.

What to look at: the change itself; the same screen on a phone; dark or a theme when colours
changed (Profile → Appearance); the empty page and the
long name (make a new tool, or a card or todo with a very long title, by hand or in the steps). [docs/DESIGN.md](../../../docs/DESIGN.md)
says what it should look like.

A change that should **not** show: `bin/screenshots take before`, make the change,
`bin/screenshots take after`, `bin/screenshots compare before after`. All scenes must be the
same. `-i /mail/` takes only some of them.

## 3. Run the tests that belong to it

| Changed | Run |
|---|---|
| Ruby | `bin/rails test test/<the same path>_test.rb` and `bin/rubocop`; for a view, its controller's test |
| A view or a controller of a tool | also `bin/system-test` with the files `ls test/system \| grep <tool>` names, and `workspace_in_page_test.rb` (the todos' tile, and what every tile does) |
| JavaScript | `npm test`, `npm run check` (`npm ci` once first), and the tool's system tests |
| A text people read | `bin/rails test test/models/translation_test.rb`: every language needs it. And `grep -rn "<the old text>" test/`: tests press buttons by their words, and change along |
| An endpoint | its `*_api_test.rb`, `test/integration/api_coverage_test.rb`, and `docs/api/` |
| What two people or an agent see | `test/system/live_updates_test.rb`, `test/integration/changes_announced_test.rb` |
| `cli/` | `go test ./...`, `go vet ./...` and `gofmt -l .` in `cli/` |

At the end, once: `bin/rails test`. The whole system suite is long; CI runs it.

## 4. Failures that aren't yours

- "The asset 'tailwind.css' was not found": build the stylesheet (step 1).
- "Couldn't find User" all over: unit tests and system tests at the same time share one test
  database. One after the other.
- A new system test that passes in the suite and fails alone, or now and then: it looks once at
  something that is still changing. Wait with an assertion (`assert_selector`,
  `assert_db_change`), and run it by itself about ten times. "Saved" from the time before may
  still be on the page.
- A calendar test that fails on some days: the fixtures are "tomorrow", which on a Sunday is
  next week. Open the week of the event.
- `scan_ruby` red with no warnings: a newer Brakeman came out, and it wants to be the latest.
- "You're offline" in a browser you use by hand, while `curl` gets an answer: an old service
  worker on that port. Unregister it.
- A room says it can't join a call: there is no camera and no LiveKit server here.

Read the log before saying a failure isn't yours, and run the test on `main` if you think so.

## 5. Finish

Stop your own server (`kill $(cat tmp/pids/verify.pid)`), and say what you looked at, which
tests ran with their result, and what you couldn't check. Safari and a real phone are always
in that last group.
