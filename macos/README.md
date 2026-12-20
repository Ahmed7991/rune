# rune for macOS

A native Mac version of rune: the same cockpit for your Claude Code sessions,
rebuilt in Swift around the Mac instead of ported from GTK.

- **AppKit window, SwiftUI content.** A real sidebar and unified toolbar,
  macOS 26+ Liquid Glass, light/dark/system appearance, ⌘-shortcuts
  throughout, and a standard Settings window (⌘,).
- **Terminals:** [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) with
  Metal rendering. ⌘V pastes files and screenshots as attachments, you can drag
  files in from Finder, and ⌘F searches the scrollback.
- **Built around the Mac:**
  - **Notifications you can act on:** **Approve / Deny** a permission, or
    **Reply** to a finished turn, from Notification Center.
  - **Menu bar item** with the live needs-you count. It keeps running when the
    window is closed.
  - **Dock badge** and a Dock menu.
  - **Shortcuts and Spotlight actions:** "Start Claude session in …",
    "Which Claude sessions need me", "Open Mission Control".
  - **Open at login.**
- **Instant status.** rune watches `~/.claude` with FSEvents, so there is no
  polling lag.
- **Spots permission dialogs on its own.** For sessions it hosts, rune reads
  the terminal screen. Approve/Deny and the "Needs permission" state work even
  without the opt-in hooks, and Reply refuses to type into an open dialog.

## Build & run

Requirements: macOS 26+, Xcode 26+, and the [`claude`](https://docs.anthropic.com/en/docs/claude-code)
CLI. If the CLI isn't installed, rune offers to install it.

```bash
cd macos
./build.sh --install   # Release build → ~/Applications/Rune.app, then launches it
./build.sh             # just build
./build.sh --test      # unit tests
```

You can also open `Rune.xcodeproj` in Xcode and press ⌘R. SwiftTerm is the only
dependency; Xcode fetches it automatically.

The first time rune reads a project in `~/Documents` or `~/Desktop`, macOS asks
for permission. That access is needed to show the project's git branch and to
start sessions there.

## Keyboard

| Keys | Action |
|---|---|
| ⌘T / ⇧⌘T | New session here / in another project |
| ⌘K | Go to any session, project or command |
| ⌘1…⌘9, ⇧⌘[ / ⇧⌘] | Switch sessions |
| ⌘W | Close the session (or the window on the dashboard) |
| ⇧⌘H | Mission Control |
| ⌘↩ / ⌘⎋ | Approve once / Deny the visible permission prompt |
| ⌥⌘R | Reply to the selected session |
| ⌘O | Add a project folder |
| ⌘+ / ⌘− / ⌘0 | Terminal text size |

## How it fits with the Linux build

- **Shared formats.** It reads the same `~/.claude` files and keeps the same
  config format. Config lives in `~/Library/Application Support/rune/config.json`,
  and an existing `~/.config/rune/config.json` is imported on first run.
- **No Node.js needed for the opt-in integrations.** Exact-status hooks and
  the cost status line use a small bundled `rune-helper` binary instead of a
  Node script. It is copied to `~/.claude/rune-hooks/`, so moving the app
  doesn't break them.
- **Same safety contract when editing `~/.claude/settings.json`:**
  - it backs up the file first;
  - it only appends, keeping your key order;
  - it refuses to touch a file it can't parse;
  - turning a toggle off restores the file byte for byte.

## Layout

```
macos/
  Rune.xcodeproj
  Shared/    transcript parsing, pricing, hook state   (app + helper)
  Helper/    rune-helper: hook + statusline entry points
  Rune/
    App/       app entry, menus, delegate
    Model/     AppModel, data engine, queue, config, installers
    Terminal/  SwiftTerm session hosting, smart paste
    Window/    main window, toolbar, ⌘K switcher
    Views/     dashboard, project page, sidebar, settings, sheets
    System/    notifications, menu bar, FSEvents, claude CLI lookup
    Intents/   Shortcuts / Spotlight
  RuneTests/ unit tests (Swift Testing)
```
