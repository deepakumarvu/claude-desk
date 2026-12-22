# Claude Desk

A native Mac app for working with many [Claude Code](https://claude.com/claude-code) sessions at once: a sidebar of
sessions, VS Code-style tabs, and the real `claude` CLI in each tab.

Every session runs as a Claude Code **background session** (`claude --bg`), and a tab only attaches to it
(`claude attach`). Closing a tab or quitting the app leaves the session, and anything it started, running.

## Why

Working in the Claude Code CLI with several sessions at once, these were missing:

- **No overview.** Sessions live in terminal tabs. You can't see at a glance which are running, which are done and
  waiting for you, or what each one was about.
- **No pinning, no projects.** Sessions group by the folder they started in. When most work starts in one folder,
  everything lands in one long list.
- **Forks are lost.** A fork shows up as just another session, not under the one it came from.
- **Closing a tab ends the session**, along with anything it was running.

The other options each fell short:

- **The Claude desktop app** has a session sidebar, but it isn't the CLI: your hooks, status line, `!` commands and
  keybindings don't come along. It also has no named projects or fork tree.
- **Terminal multiplexers** (tmux, Zellij) can split panes, but a session list beside the tabs had to be held
  together with scripts, and it felt fragile.
- **Terminal apps built for agents** add a sidebar, but they're another terminal wrapped around the CLI, not a view of
  your Claude sessions.

Claude Desk keeps the real CLI in every tab and adds the missing layer around it: live and pinned sessions, named
projects, fork trees, and sessions that keep running when you close the tab or the app.

## Features

- **Sidebar**
  - **Live:** every running session. Forks stay with their parent and fold away with an arrow.
  - **Pinned:** projects and sessions in one list, in the order you pinned them. Drag to rearrange.
  - **Projects:** named groups of sessions, each with the folder its new sessions start in. Drag a session onto a
    project to move it there. Projects you unfold stay unfolded across launches.
  - **Recents:** the rest, newest first.
  - Search covers names, past names, folders and projects. Name and project matches come first, then past names, then folder-only matches. ↑/↓ pick a result, ⏎ opens it. With nothing typed, ↑/↓ walk the
    sidebar's own rows (pins, Live, open projects, Recents).
- **Tabs:** real terminals running Claude Code, so hooks, status line, skills and `!` commands all work.
  - Each tab shows the session's state: working (an orange spark whose rays light up in turn), finished and waiting for you, or idle.
  - Each tab shows how full its context is (`31%`), orange past 60%, red past 80%. It's Claude's own figure when
    the status line saves it to `~/.claude/context-percent/<session id>` (add to your status line script:
    `printf '%s' "$used" > ~/.claude/context-percent/"$session_id"`), else worked out from the tokens.
  - A grey folder tag (`devops`) shows when the session works outside the folder its tab started in.
  - A tab whose session comes back by itself (`claude respawn`, the daemon restarting it) reconnects within
    10 seconds, without a Resume button.
  - An orange `worktree` tag means the session is working inside a worktree (`<repo>/.claude/worktrees/…`), where it
    can't reach other repos; hover for the worktree's name. Ask it to run ExitWorktree.
  - Drag a tab sideways to reorder; the order is kept across launches.
  - A tab whose session stopped elsewhere (restart, `claude stop`) stays open with a **Resume** button, and says
    why when Claude's log tells: stopped to free memory, stopped after a long idle, or stopped with `claude stop`.
- **Your turn:** when a background session finishes, its sidebar row is marked, the Dock icon shows a count, and a
  notification can be sent. ⌘J goes to the next session waiting for you.
- **After a restart of the Mac:** last time's tabs come back and their sessions resume. If MCP servers in
  `~/.claude.json` run on this Mac over HTTP, resuming waits until they answer (up to 60 seconds), so sessions
  don't start with every server down.
- **Copies:** resuming a session that is still running makes Claude continue it in a copy with a new id.
  Resume on a tab whose session is still running (for example after `claude respawn`) attaches to it instead.
  The copy gets a ⧉ mark; hover it for the original's name. Its ⋯ menu has **Delete the original…** (asks first).
- **Tabs:** keep their width; when they don't fit, the row scrolls sideways (trackpad swipe or Shift+wheel)
  and follows the current tab.
- **File links:** clicking a path in a session opens the file, including paths relative to the session's folder
  (`work-docs/plans/x.md`) and ones with a trailing full stop or `:line`. Text and code open in Zed, at the line when the link has one
  (`main.go:42`); HTML, images
  and PDFs in their usual app; apps and programs are only shown in Finder.
- **Keeps the Mac awake:** while the app is open the Mac doesn't idle-sleep (like `caffeinate -i`, no time limit),
  so sessions keep running. The screen still sleeps, and closing the lid still sleeps the Mac. Turn it off in Settings (⌘,).
- **Background sessions:** sessions whose id a script wrote to `~/.claude/claude-desk-background.txt` (one per
  line; the review agent's `message.sh` does) stay out of Live and Recents and never notify. Open one and it is an
  ordinary session while its tab is open.
  One with no open tab that has been idle with no new message for an hour is stopped (its conversation stays;
  opening it resumes it). Each row shows "running" or when it stopped, and the first line of Claude's last reply.
  Runs that stopped without a single tool call (test messages and the like) get **Delete N that did nothing**
  at the top of the list (asks first, lists them).
- **Sidebar footer:** **Background N · Archived N**, pinned at the bottom; each shows its list in place of the
  sidebar (← to go back). Archived also holds **Archive older than 30 days (N)**.
- **Session links:** `claudedesk://open/<session id>` (full id) brings the app forward and opens that session:
  its tab if open, else it resumes in a new tab. Pages like tickets.localhost use it for "Open in Claude Desk".
  `claudedesk://new?prompt=…&cwd=/folder&title=…` starts a new session with that prompt, after a dialog shows
  the prompt and you click Start (any web page can fire a link; Return cancels).
- **Archive:** ⋯ → **Archive** hides a session from Recents and projects; **Archive older than 30 days (N)** (in the
  footer's Archived list) does it for every Recent with no message in 30 days (asks first). Search and ⌘P still find
  them (tagged "Archived"), and opening one brings it back. Nothing is deleted.
- **Split view:** two sessions side by side: ⌘D and pick any session (it opens if it isn't in a tab), or right-click a
  tab → **Open beside**. Drag the line between
  them to resize; click a pane to type in it (its tab gets the orange line). Picking another tab closes the split.
- **Dock owl:** awake while a session is working, running a job, asking, or waiting for you; it dozes
  (eyes shut, a "z") when nothing needs you.
- **Low memory:** while macOS reports critical memory pressure (not the common "warning"), a banner under the tabs warns that Claude's background
  service may stop idle sessions (it does that when memory is tight).
- **Old Claude version:** after a Claude Code update, sessions started before it keep running the old version
  (an ↑ mark on the row). ⋯ → **Restart on new version** stops and resumes one in place, conversation kept.
  When Claude updates while the app runs, one notification says how many are left behind, with **Restart idle ones**.
  A session with no message for 10 minutes moves to the new version by itself, one at a time, and the tab you're on
  stays selected (Settings → "Move quiet sessions to a new Claude version by themselves").
- **Asking for permission:** a session stopped on a permission prompt shows a raised hand on its tab and **Allow?** in
  the sidebar, and its notification says "Asking for your permission".
- **Fork, rename, pin, move to project, copy a resume command, stop, delete** from the right-click menu, or the **⋯** that shows when you
  hover a session. Deleting a session with forks asks whether to delete the forks too.
- **Right panel:**
  - folder and git branch
  - model and how full its context is
  - its memory: the session plus what it started (tools, MCP servers); also on hover over its row
  - what its tokens would cost at API prices (subagents included; nothing is billed per token on a subscription),
    and its working time (gaps over 5 minutes left out)
  - pages it published to claude.ai
- **Side terminal:** a plain shell in the session's folder, above the details panel.
- **Drop files or folders** on a terminal to paste their paths; a dropped image is attached to the message.
- **Restores the window on launch:** open tabs, the selected one, panel sizes (sessions list included), and side
  terminals that were open (as fresh shells).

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
`swift test` runs the tests (pricing, how transcripts are read, dropped-path escaping).

**Prices** for the cost estimate are in `prices.json`. Edit it when Anthropic's prices change or a model is
added, then rebuild.

The script signs the app with a code-signing certificate named "Local Self-Signed" when you have one (or the one
named in `SIGN_IDENTITY`). macOS remembers privacy answers, like access to the Desktop folder, per signature, so
with a lasting certificate it asks once instead of after every build.

## Shortcuts

| Keys | Does |
|---|---|
| ⌘N | New session |
| ⌘P | Go to a session by name |
| ⌘J | Next session waiting for you |
| ⌘← / ⌘→ | Start / end of the line being typed (Ctrl+A / Ctrl+E), as in Ghostty |
| ⌘W | Close the open tab: 1 keeps the session running, 2 stops it, 3 reloads the tab (redraws it, e.g. a missing input box), Escape cancels. Reload is also on a tab's right-click menu |
| ⌘D | Split: pick a session (⌘P box) to show beside this one; again to close the split |
| ⌘K | Search the sidebar |
| ⌘1 … ⌘9 | Go to tab 1–9 |
| ⌃Tab / ⌃⇧Tab | Next / previous tab |
| ⌘T | Open the right panel with a terminal, or close the panel (the terminal keeps running) |
| ⌘B | Show or hide the sessions list |
| ⌥⌘B | Show or hide the right panel |
| ⌘, | Settings |

## Settings

- **Closing a tab:** ask each time, keep the session running, or stop it.
- **Notify when a background session finishes:** on or off.
- **Notification sound:** macOS default, none, or one of the Mac alert sounds (Glass, Ping, Hero…).
- **Notify when a background session asks for permission** and **Permission sound:** the same, set apart, so a
  permission prompt can sound different from a finished turn (or be turned off on its own).
- **New sessions start in:** the default folder (a project's own folder wins).
- **Open at login:** starts Claude Desk when you log in (listed under System Settings ▸ General ▸ Login Items).

## Quitting

Quit normally (⌘Q or close the window); sessions keep running in Claude's daemon. Don't force quit: when the
daemon was started by one of the app's `claude` commands, macOS counts it as part of Claude Desk, so a force quit
kills the daemon and every session. For the same reason the Dock may keep a "running in background" dot after
a normal quit; it's harmless.

## Where it keeps things

- **Sessions:** read from Claude Code's own files in `~/.claude/projects/`, and from `claude agents --json`.
- **Claude Desk's own data** (projects, pins, fork links, names, the window layout): in
  `~/.claude/claude-desk-state.json`.
- Only one copy of the app runs at a time; opening a second brings the first forward.
- If the state file can't be read, it's kept as `claude-desk-state.broken-<time>.json` and the app starts fresh.
- Nothing is sent anywhere.

## License

[MIT](LICENSE)
