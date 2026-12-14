# Qwen Code sessions

Qwen Code is the coding agent a local Qwen model runs under. guildhall shows its
sessions beside Claude Code's and Codex's when `qwen` is switched on, and in a herdr
pane they can be read and typed into from the phone like a Claude session.

Off by default, like Codex: a second or third harness is additive, and if reading one
ever regresses it must be one switch away from gone. Turn it on with `--qwen` for one
run, the `qwen` row in the `?` panel, or `"qwen": true` in `~/.config/guildhall/config.json`.

## What is read, and why it is enough

Everything below was measured on Qwen Code 0.29.10 and 0.30.0 on Windows. Nothing is
installed into Qwen Code by guildhall.

| source | what it gives |
|---|---|
| `~/.qwen/sessions/<pid>[-<hex>].json` | which Qwen Code processes are running, and each one's session id, folder and kind |
| `~/.qwen/projects/<slug>/chats/<id>.jsonl` | what a session is doing, and its history |
| `<id>.title.json` beside it | the session's title |
| herdr's `agent_session` for a pane | which pane a session is in |
| the pane's screen | whether it is waiting for you |
| `~/.qwen/settings.json` | the model's context window |

**A registry, unlike most agents.** Qwen Code writes one file per process, like Claude
Code does. The files outlive their processes (all ten present on the first machine
measured named dead pids), so an entry counts only while its pid is alive and is the
process that wrote it: that process started no later than its session. Closeness of
the two times is the wrong test; MISTAKES.md has the session it once hid.

**Two kinds.** `tui` is `qwen` in a terminal. `serve` is `qwen serve`, the Web Shell
the Qwen4 desktop app opens in its own window. A Web Shell session has no terminal, so
it is shown read-only, labeled `qw`, and its screen is never read. Typing into one over
the Web Shell's HTTP API is BACKLOG B-21.

**Working or idle, from the transcript.** An open model request (a `ui_telemetry`
`request_lifecycle` that started and has not ended) or a tool call with no result yet
is working, while the file keeps moving; after 45 quiet minutes it is not, the same
window Claude Code's state uses for a session killed mid-turn. A request carrying a
`subagentId` is not the session's: Qwen Code runs a memory extractor after every turn
while the screen already shows the idle composer (MISTAKES.md, "A finished Qwen Code
session read as working").

**After a turn Qwen suggests a next prompt inside the composer.** The send check reads
it as text in the box, which is harmless: it presses Enter only while the box holds the
message just typed, so a suggestion is never submitted. A test replays the measured
screens.

**Which pane.** herdr's Qwen integration (installed by herdr, a `SessionStart` hook in
`~/.qwen/settings.json`) reports the session id of the Qwen Code in each pane. Measured:
the id equalled the registry file's `sessionId`. Pids do not help on Windows: herdr's
foreground process is the `qwen.cmd` wrapper, and the registry's pid is a `node.exe`
two levels below it, which Qwen Code re-launches from its own updates folder. A Qwen
seat is never remembered after the session ends, because herdr's remembered ids are
what reopens a conversation with `claude --resume`.

**Waiting for you, from the screen.** A tool waiting to be allowed and a tool running
look the same in the transcript: a call with no result. herdr has rules for Qwen's
screen but does not apply them on Windows (`herdr agent explain` says
`agent_not_found` for the pane), so guildhall reads the screen itself with herdr's
rules: the "Waiting for user confirmation..." line, the "Yes, allow once" dialog, a
numbered question, folder trust. Only while a call is pending, since only then can such
a dialog be up, at most once every two seconds per session, and in the background so
the poll never waits.

## One conversation in two front ends

A conversation can move between the Qwen4 app and Qwen Code in a herdr pane, but must be
open in one of them at a time. Measured on 0.30.0 against a copy of a real session:
neither locks a conversation (Qwen Code has writer-lease code, unused for local sessions)
and neither re-reads it while open. With both open, each continued from its own copy and
the transcript forked; the next resume follows one branch and the other side's turns drop
out of the model's context. A fresh open reads the file.

guildhall cannot prevent that, but it shows it: when Qwen Code's registry has the same
conversation open in two live processes, the row says *open in two places at once*, and is
the terminal's, since that is the one with a pane. The Qwen4 app does the preventing: its
**Terminal ↗** button closes the conversation on its side before opening it in herdr, and
it refuses to resume one that a terminal has open.

## Typing into a session

The same route, guards and announcement as Claude Code: control on, the control
password, loopback or tailnet only, every send printed on the machine's screen. The
send check knows Qwen's composer — a `>` line between two horizontal rules — and tries
it only after Claude's and Codex's shapes, so their screens are read as before.

A permission dialog is answered from away the way Claude Code's is: the arrows, Enter
and Escape, while the letter keys stay refused. Qwen's dialog is readable from the
screen, so there was no reason to treat it differently.

## In the code

`src/agents/` holds each harness behind one interface (`src/agents/types.ts`), the way
`src/terminal/` holds each terminal. Qwen Code's part is `src/agents/qwen/`: the
registry, the transcript and history, the screen rules, and the rows.
