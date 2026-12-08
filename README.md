# Claude Desk

A native Mac app for working with many [Claude Code](https://claude.com/claude-code) sessions at once: a sidebar of
sessions, VS Code-style tabs, and the real `claude` CLI in each tab.

Every session runs as a Claude Code **background session** (`claude --bg`), and a tab only attaches to it
(`claude attach`). Closing a tab or quitting the app leaves the session, and anything it started, running.

## Features

- **Sidebar**
  - **Live:** every running session. Forks stay with their parent and fold away with an arrow.
  - **Pinned:** sessions and projects you keep at the top.
  - **Projects:** named groups of sessions, each with the folder its new sessions start in.
  - **Recents:** the rest, newest first.
  - Search covers names, past names, folders and projects.
- **Tabs:** real terminals running Claude Code, so hooks, status line, skills and `!` commands all work.
  - Each tab shows the session's state: working, finished and waiting for you, or idle.
  - A tab whose session stopped elsewhere (restart, `claude stop`) stays open with a **Resume** button.
- **Your turn:** when a background session finishes, its sidebar row is marked, the Dock icon shows a count, and a
  notification can be sent.
- **Fork, rename, pin, move to project, stop, delete** from the right-click menu.
- **Right panel:**
  - folder and git branch
  - model and how full its context is
  - files the session changed (click to preview: Markdown formatted, HTML, images, PDFs)
  - pages it published to claude.ai
- **Side terminal:** a plain shell in the session's folder, above the details panel.
- **Restores the window on launch:** open tabs, the selected one, panel sizes.

## Requirements

- macOS 14 or later
- Xcode command line tools (Swift 6)
- Claude Code installed as `claude` and signed in, with background sessions (`claude --bg`, `claude agents`)

## Build and install

```sh
scripts/make-app.sh               # builds "Claude Desk.app" and installs it in /Applications
scripts/make-app.sh --no-install  # builds into build/ only
```

For development, `swift build` then run `.build/debug/ClaudeDesk`. Notifications need the bundled app.

The script signs the app with a code-signing certificate named "Local Self-Signed" when you have one (or the one
named in `SIGN_IDENTITY`). macOS remembers privacy answers, like access to the Desktop folder, per signature, so
with a lasting certificate it asks once instead of after every build.

## Shortcuts

| Keys | Does |
|---|---|
| ⌘N | New session |
| ⌘P | Go to a session by name |
| ⌘K | Search the sidebar |
| ⌘1 … ⌘9 | Go to tab 1–9 |
| ⌃Tab / ⌃⇧Tab | Next / previous tab |
| ⌘\\ | Show or hide the side terminal |
| ⌥⌘B | Show or hide the right panel |
| ⌘, | Settings |

## Settings

- **Closing a tab:** ask each time, keep the session running, or stop it.
- **Notify when a background session finishes:** on or off.
- **Notification sound:** macOS default, none, or one of the Mac alert sounds (Glass, Ping, Hero…).
- **New sessions start in:** the default folder (a project's own folder wins).

## Where it keeps things

- **Sessions:** read from Claude Code's own files in `~/.claude/projects/`, and from `claude agents --json`.
- **Claude Desk's own data** (projects, pins, fork links, names, the window layout): in
  `~/.claude/claude-desk-state.json`.
- Nothing is sent anywhere.

## License

[MIT](LICENSE)
