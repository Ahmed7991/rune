# Changelog

All notable changes to **rune**. Format based on [Keep a Changelog](https://keepachangelog.com/).

## [Unreleased]

### Added
- **Native macOS app** (`macos/`), written in Swift:
  - **Interface:** AppKit window and toolbar with SwiftUI views; SwiftTerm terminals rendered with Metal.
  - **Notifications:** actionable, with Approve / Deny / Reply.
  - **System integration:** menu bar item, Dock badge and Dock menu, Shortcuts and Spotlight intents, open at login.
  - **Status:** FSEvents-driven live updates. For hosted sessions, permission prompts are detected from the terminal screen, so this works without hooks.
  - **Integrations:** hooks and the cost status line now run through a bundled `rune-helper` binary, so Node.js is no longer required.
  - **Installing Claude Code:** the download resumes after a dropped or stalled connection and is checked against the published checksum.
  - **Long sessions:** transcripts of any size are counted in full, and sessions show the name you gave them.

## [0.1.3] — 2026-07-24

### Added
- **Prompt playbooks** — save prompts you reuse and fire one two ways: seed a
  **new** session with it from the header ▾, or insert it into a **Reply** to a
  waiting session (still editable before you send). Add / edit / delete /
  reorder the library from Settings. Nothing is auto-created; an empty library
  just shows examples.
- **Approve or deny a permission from the dashboard** — with the opt-in hooks
  installed, a session rune hosts that's paused on a permission prompt shows
  **Approve** / **Deny** buttons on its command-board row. Approve allows that
  one action only (never "always allow"); Deny cancels it. Each re-checks that
  the prompt is still open at click time, so a request you've already answered
  in the tab never gets a stray keystroke.
- **Cost in your status line (opt-in)** — a Settings toggle chains rune's
  estimated session cost onto your **existing** `claude` status line command.
  Your previous status line is preserved verbatim and restored exactly if you
  turn the toggle off.
- **Smart paste & drag-and-drop** — paste a screenshot from the clipboard or
  drop files onto a session and rune hands `claude` the right thing: an image
  attachment (saved privately under `~/.cache/rune/`), or single-quoted file
  paths. `Ctrl+V` covers both; plain text still pastes as text.
- The **Reply** box is now multi-line — **Enter** sends, **Shift+Enter** adds a
  newline — so multi-step prompts go in as one message.

### Changed
- The needs-you queue now distinguishes **paused-at-a-permission** from
  **your-turn** exactly (when the opt-in hooks are installed), instead of
  treating both as idle.

## [0.1.2] — 2026-06-29

### Added
- **The project rail now auto-discovers your projects.** Above the projects you've
  pinned, the rail shows every project with recent on-disk Claude history (active
  in the last 14 days) under a **Recent** section — so a project you worked in but
  never added is still one click away (handy after a crash, when you don't remember
  which sessions were open). Right-click a discovered project to **pin** it.
- **Click a project to open its sessions.** Selecting a project now opens its full
  session history in the main pane — newest first, each one resumable, plus a
  one-click **New session**. Works for pinned and discovered projects alike.

## [0.1.1] — 2026-06-23

Security hardening, from a multi-agent adversarial review (no critical or high
issues found — no network/telemetry, no shell injection, no path traversal in
transcript reads, no markup injection).

### Security
- Config/settings writes are now atomic, **owner-only (0600)**, and symlink-safe
  (`create_new` + an unpredictable temp name) — `settings.json` (which can hold
  `env` secrets), the hook script, `config.json`, and their backups are no longer
  left world-readable and can't have their write redirected by a planted symlink
  on a shared/synced home.
- Transcript reads are **size-capped (25 MB)** so a malicious multi-GB `.jsonl`
  can't freeze or OOM the app.
- Session titles from transcripts are sanitized (control chars + bidi/zero-width
  overrides stripped, length-capped) before reaching desktop notifications/labels.
- `GSK_RENDERER` read from config is allowlisted before use.

## [0.1.0] — 2026-06-23

First public release — a native (GTK4 + VTE, no webview) Linux cockpit for Claude Code.

### Added
- **Mission-Control home dashboard** — a cross-project overview: a greeting glance, the **needs-you command board** (one row per live session, status pill + action), **project cards** with per-project cost, and **recent sessions** with model / branch / context chips.
- **Project rail** — per-project identity colours and live status badges; add / remove / reorder.
- **Tabbed `claude` terminals** — correct input on Wayland *and* Xorg, correct working directory, copy-paste.
- **Browse & resume** past sessions; **live per-tab status** + a desktop notification when a background session finishes.
- **Cross-project "needs-you" queue** and a **Ctrl-K** fuzzy quick-switcher.
- **Estimated cost** per session and per project, from transcript token usage.
- **Exact awaiting-input (opt-in)** — a consent-gated, reversible hooks installer that makes each session's state exact and surfaces the live task as a hint.
- **Per-project launch presets** — remembers the model + permission mode per project.
- **Reply from the dashboard** — feed a message to a hosted session without switching to it.
- **Settings** (font, theme, GPU renderer), tab/project **persistence**, a `.deb` package, and a bespoke app icon.

[0.1.3]: https://github.com/Ahmed7991/rune/releases/tag/v0.1.3
[0.1.2]: https://github.com/Ahmed7991/rune/releases/tag/v0.1.2
[0.1.1]: https://github.com/Ahmed7991/rune/releases/tag/v0.1.1
[0.1.0]: https://github.com/Ahmed7991/rune/releases/tag/v0.1.0
