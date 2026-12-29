# Contributing to AgentSignal

Thanks for your interest. Bug reports, ideas and pull requests are all welcome.

Before writing code, read [ARCHITECTURE.md](ARCHITECTURE.md). It explains how the pieces fit
together and the few rules the project holds to.

## Requirements

- macOS 14 or later
- Xcode 15 or later, or a Swift 5.9+ toolchain

There are no other dependencies to install.

## Build and run

```bash
git clone https://github.com/trojanuary/agent-signal.git
cd agent-signal
swift build                       # debug build
./scripts/build-app.sh            # release AgentSignal.app in build/
./scripts/build-app.sh --install  # also copies it to /Applications and opens it
```

Install hooks only from a release build (`build-app.sh --install`). Install writes the running
app's path into each agent's settings, so a debug build would point them at `.build/`.

The binary has a few modes besides the app:

| Command | What it does |
| --- | --- |
| `AgentSignal` | The menu bar app |
| `AgentSignal hook <agent>` | The tiny helper the agents' hooks run |
| `AgentSignal statusline` | Claude Code status line helper |
| `AgentSignal install` / `uninstall <agents>` | Same as the Install and Remove buttons |
| `AgentSignal demo` | Writes made-up data, for screenshots. Refuses unless `AGENTSIGNAL_SUPPORT` is set, so it never replaces your real data |
| `AgentSignal check` | Live checks with your real logins |
| `AgentSignal snapshot popover\|main\|detail <file.png>` | Draws a view to an image |

## Tests

```bash
./scripts/test.sh                           # all automated tests, report in build/TEST-REPORT.md
swift test --filter StatusTests/test_S01    # a single test
./scripts/test-live.sh                      # live checks with your real logins (your Mac only)
```

The automated tests use fake home folders, fake logins, a fake Anthropic server and a fake `codex`
program. They never go online and never touch your real agent settings, so they are safe to run
anywhere. [TESTS.md](TESTS.md) lists what each one checks.

Run the live checks after updating Claude Code, the Claude app or Codex. They read the files those
apps write and fail, naming the field or table, if a format AgentSignal relies on has changed.

## Screenshots

Screenshots in `docs/images/` use made-up demo data, never a real account:

```bash
export AGENTSIGNAL_SUPPORT=/tmp/agentsignal-demo AGENTSIGNAL_HOME=/Users/you AGENTSIGNAL_OFFLINE=1
.build/release/AgentSignal demo && .build/release/AgentSignal
```

`AGENTSIGNAL_OFFLINE=1` turns off every online check. Add `AGENTSIGNAL_DEMO_UNREAD=1` for blue unread
dots, `AGENTSIGNAL_DEMO_BLOCKED=1` for the "pop-ups blocked" item, or `AGENTSIGNAL_DEMO_PAUSED=1` for a Claude
card that waits for its login. Run the demo from `.build/release/AgentSignal`, not from an app bundle, so
macOS never sees a second AgentSignal.

`hero.gif` is a screen recording of two real Claude Code sessions in Terminal tabs, about 10 seconds
long. Only the model's replies are canned: they come from `scripts/hero-api.py`, which also says how to
start the sessions. The hooks are installed, and "Answer permission prompts from the menu bar" is on in
Settings, which is what shows Allow. The demo's own "Retry failed webhooks" and "Fix broken links" sessions
are taken out of `data.json`, so the real ones stand in for them. `screencapture -v -R` records only the
menu bar corner, the popover and the Terminal window: Allow answers the prompt, Open jumps to the other tab,
then the Usage tab. Start the loop with the popover already open. End it on `main-window.png` for two seconds,
on the same wallpaper, fading in from the Usage tab and out to the first frame, so AgentSignal never disappears
when the loop starts over. Then make a 20 fps GIF 1400 pixels wide with ffmpeg's `palettegen` and
`paletteuse`, with a second palette for the ending so the full window keeps its colors.

`popover-projects.png` and `popover-usage.png` are cut off below their last card.
`menubar-context.png` is put together from the screenshots by `python3 scripts/make-hero.py docs/images`
(needs Pillow).

`menubar-tour.png`, the three popover tabs under the menu bar icon, is made the same way by
`python3 scripts/make-tour.py docs/images`. To open the popover on a given tab, start the demo
with `-popoverMode agents`, `projects` or `usage` after the binary's name.

## Pull requests

1. Fork the repo and create a branch from `main`.
2. Keep changes focused. One feature or fix per pull request is easiest to review.
3. Add or update tests for behavior changes, and update [TESTS.md](TESTS.md) if you add tests.
4. Run `./scripts/check-leaks.sh` and `./scripts/test.sh` before pushing. CI runs both.
5. If you change what the app reads, writes or sends, update "What it changes on your Mac" and
   "Going online" in [docs/privacy.md](docs/privacy.md) to match.

### Project rules

These keep AgentSignal safe to run next to your logins. `SafetyTests` enforces most of them.

- All network access stays in `Sources/AgentSignal/Online.swift`, and every request is read-only.
- Never store, log or refresh a login token. Read it at the moment of a request only. A hard refresh runs the
  agent's own program to renew it, and only when the user clicks.
- Never read Antigravity's login or talk to its local server.
- Hooks should exit promptly with success. Only opt-in permission prompts may wait for an answer, with a timeout.
- New fields in saved data must be `Optional`, so older `data.json` files still load.
- No third-party dependencies.

## Releases

Pushing a version tag publishes a DMG on the Releases page:

```bash
git tag v0.3.0 && git push origin v0.3.0
```

You can also start it from the **Actions** tab → Release → **Run workflow**. A tag with a dash,
such as `v0.3.0-beta`, is published as a pre-release. Everyone running an older version sees the
**Update available** badge within the hour (not for pre-releases). Keep the DMG's name, the bundle id and
the Developer ID team the same, or installed copies can't update themselves. The workflow signs the app and DMG with the
project's Developer ID and notarizes them, using the repository secrets listed at the top of
`.github/workflows/release.yml`.

To build the DMG locally you need no Apple account: `pip3 install dmgbuild==2.0.0`, then
`./scripts/build-app.sh && ./scripts/make-dmg.sh`. `./scripts/check-dmg.sh --unsigned` installs
from it the way the README says and checks the result, including that Gatekeeper blocks an
unsigned copy. To sign and notarize locally, set `DEVELOPER_ID` (your "Developer ID Application"
certificate) and the `NOTARY_*` variables described in `scripts/notarize.sh`, then run
`build-app.sh`, `notarize.sh build/AgentSignal.app`, `make-dmg.sh`, `notarize.sh build/AgentSignal.dmg`
and `check-dmg.sh`. The DMG window's background comes from `scripts/dmg/make-background.py`;
rerun it after changing its text.

## Reporting bugs

Open an issue with your macOS version, the agent and its version, what you expected and what
happened. Please don't paste the contents of `data.json` or any login files; they can include your
prompts and account details.
