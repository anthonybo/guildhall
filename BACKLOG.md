# Backlog

Everything outstanding: requests, bugs, ideas and unfinished work. **Every new request, bug or idea goes here
when it is raised**, before work on it starts, so nothing is lost. An item comes off when it ships (the commit
names its ID). "What's outstanding?" is answered from this file, highest priority first.

- **Priority:** **P0** now (critical), **P1** next, **P2** soon, **P3** later.
- **Type:** **bug** (wrong or broken), **feature** (new), **tech** (engineering, platform, performance).
- **Status:** **open** (not started), **partly** (some shipped, the rest named in the notes), **verify** (shipped,
  waiting on the checks in To verify; closes into Done by itself when they are ok), **blocked** (waiting on what the
  notes name), **needs design** (decisions first).

## To verify

Things only the owner can confirm, one row each. Status: **pending**, **ok** (confirmed good, with the date) or
**bad** (not right, with the date and what was wrong). `backlog --watch` marks them with a key or a click,
`backlog verify V-01 ok` from any shell. "For" names the item a result unblocks or reopens.

| ID | Status | What to check | For |
|----|--------|---------------|-----|
| V-42 | pending@4a3b361 | Lock the PC while its desktop view is open, then unlock it: the picture comes back by itself, with no "capture helper failed" | B-52 |
| V-40 | pending@feature/smooth-desktop | On the PC's guildhall page from the Mac: press Desktop with something moving on the screen: it moves smoothly in the corner and full screen, switching screens and resizing work, and away from home it gets smaller rather than jerky | B-50 |
| V-39 | pending@eade1b3 | In the browser, open a Windows session that has just read a picture: the picture appears by itself within a few seconds, and there is no empty band under the status bar | B-49 |
| V-38 | pending@1339b6a | On the iPhone, open a Windows session where Claude has opened pictures: each shows as one picture, with no rows of boxed question marks under it | B-48 |
| V-37 | pending@9fa778d | On the iPhone, open History in this long session several times: the conversation is always there, never a black screen. Scroll to the top: older messages arrive and you stay where you were reading | B-47 |
| V-36 | pending@9fa778d | In a session's chat on the iPhone and in the browser, pictures Claude reads show as pictures, side by side where the terminal has them so; tapping one on the iPhone opens it full screen. One that cannot be told for certain still says "picture" | B-46 |
| V-35 | pending@9e9dea0 | On the iPhone, with the keyboard up tap the session's name, then turn the phone: the app stays open | B-45 |
| V-34 | pending@9e9dea0 | On the iPhone, send messages as usual for a day: the box is empty after each one | B-44 |
| V-33 | pending@9e9dea0 | On the iPhone, type in a session with the phone sideways, go to the home screen, turn it upright, open the app again and put the keyboard away: the message box is at the bottom, no gap | B-43 |
| V-32 | pending@cd80636 | On the PC, node dist/main.mjs --set-serve on answers 'serving', not 'a guildhall room' (seen there 2026-12-23 with v0.21.1) | B-32 |
| V-31 | pending@cd80636 | Leave a guildhall window open on the PC while it is updated: afterwards the phone and browser show the new version, without closing the window (needs a window opened on v0.21.1 or later) | B-30 |
| V-30 | pending@1b5eaaa | On the iPhone, a session's bar has three buttons: live video (screen with a play mark), processes (list), History; the session's name is readable and tapping it opens the old … menu; Settings shows the app's real version, not 0.0.0 | B-42 |
| V-29 | pending@1b5eaaa | On the iPhone, a session's History shows a time on every message, Thinking line and run of steps, and a heading (Today, Yesterday, a date) where the day changes | B-41 |
| V-28 | pending@6a4da53 | On the iPhone with the PC selected: Desktop, tap the card for full screen: the picture is sharp at once; pinch in on small text and pause: it sharpens to readable, on one screen and on All screens | B-40 |
| V-27 | pending@710c3c6 | Open the Qwen session in the browser on a wide window: the input row is on its own line, the border under it runs the full width with the mode (YOLO mode…) at its end, and the status text below is readable with nothing drawn over it | B-38 |
| V-26 | pending@780ce10 | On the PC's guildhall page (after it is updated): the new usage button (three bars) beside desktop and processes opens a small window showing CPU with a graph and a bar per thread, memory, and each drive; drag, resize and reset work like the other two; pointing at a graph shows that moment's value | B-37 |
| V-25 | pending@fb2f8f4 | On the iPhone with the PC selected: computer icon > Desktop shows a floating card of the PC's screen; drag it to a corner, pinch to resize, tap for full screen and pinch-zoom to read text; pick another screen there. Computer icon (or a session's monitor icon) > Processes opens a half-height list; the card moves up; End on a program asks once and it closes | B-36 |
| V-20 | pending@8c772bf | On the PC: the guildhall icon is in the taskbar; it turns orange/green with a count when sessions need you/work; left-click opens a steady panel that is already filled, logo not cut off, each row marked ✳ Claude / ◆ Codex / ✡ Qwen; clicking a row brings that session's herdr pane forward; right-click menu starts/stops the server | B-29 |
| V-19 | pending@aaf63c8 | Open a session's History in the browser: the conversation is in a clear proportional font on a dark, near-neutral ground, full width; tool steps are quiet single lines between paragraphs, not boxes; code stands out in a light-washed mono | B-31 |
| V-18 | pending@1d5d9cb | After an update and a restart of the login service, notifications come from the new code (links name the computer) even with an older guildhall room still open; closing and reopening the room does not take sending back to old code | B-27 |
| V-17 | pending@927c1c4 | On the PC, a Codex CLI chat in herdr shows by its Codex title (not the home folder name), its row opens the terminal instead of a queue box, and it reads idle only when Codex has really stopped writing | B-26 |
| V-16 | pending@3cbfc45 | Send a message from the phone ending in a word the keyboard is still suggesting for: once it arrives the box is empty. A message that truly fails still comes back with a note | B-25 |
| V-15 | pending@5a2e1c3 | Tap any picture in a chat or History to open it full screen: pinch zooms in, drag pans, double-tap zooms in and back out | B-24 |
| V-14 | pending@5125727 | Open a PC session's chat where you sent a screenshot from the phone: the picture appears under your message (once, not again under Claude's echo), not only '[Image #N]' | B-23 |
| V-13 | pending@280d108 | Tap a 'finished' notification from a PC session while the app is on the Mac: it opens that PC session (the computer menu switches to the PC), not 'no such session'. A Mac session's notification still opens on the Mac | B-22 |
| V-12 | pending@6812f01 | On the PC (feature/qwen): switch `qwen` on in the `?` panel, start Qwen Code in a herdr pane. On the phone or browser its row has the violet star, its screen and history open, a message sent arrives once and is answered, and when it asks to allow a tool the row says it needs you and Enter answers it. Claude rows look as before | B-15 |
| V-11 | pending@1fb75b4 | In the app: the computer menu on the home screen lists your Mac; Add computer… the PC (http://desktop-b8dbmqb:4319 + its codes). Your Mac's settings were carried over untouched. Switching shows the PC's sessions | B-19 |
| V-10 | pending@34930af | PC: git pull, npm install, restart guildhall. When I request control from the Mac, a phone notification with a code arrives; tapping it opens Control requests in the app (after the app is reinstalled), the code matches, Approve works, and Revoke cuts it off | B-20 |
| V-09 | pending@8389654 | On the PC: run node dist/main.mjs --set-control-password, type it, press Enter: it says ok straight away. Then --set-control on, and typing from the browser here works | B-18 |
| V-08 | pending@fb374d4 | On the PC: git pull, npm install, restart guildhall. The --headless second line says 'reachable by your Tailscale devices: http://<pc-name>:4319', and that address opens from this Mac with no config.json edit | B-17 |
| V-07 | pending@211e24b | On the phone, open a session running in herdr: its screen shows, a message you send arrives once and Claude answers, and the keys work. Your cmux sessions behave as before | B-14 |
| V-06 | pending@e40bc16 | Open a chat on the phone whose screen shows a picture Claude opened: the picture itself appears under its file name (tap opens it full screen), not just the name | B-13 |
| V-05 | pending@90f43a4 | Clear the doubled path out of the narrow-paned session's prompt at the Mac, then send it a picture from the phone: it submits, with no 'did not arrive' warning | B-10 |
| V-04 | pending@2848c13 | Open the Backlog chip on the phone: it shows the top of the backlog (its header and P1 group) straight away, no scrolling up | B-09 |
| V-03 | pending@2848c13 | Next time a backlog opens from the phone while you are away from the Mac, it fits the phone's width on the first or second look, no sideways scrolling | B-08 |
| V-02 | pending@9394d1b | When a session finishes a turn, a notification arrives on the phone | B-01 |
| V-01 | pending@9394d1b | On the phone, open a session whose cmux tab has other terminals and a backlog: Chat and Backlog sit together in one gold-outlined pill with a link icon, the other terminals after a divider | B-02 |

## Items

| ID | Pri | Type | Status | What |
|----|-----|------|--------|------|
| B-01 | P1 | bug | verify | Phone notifications stopped: config.json lost its `notify` settings |
| B-02 | P2 | feature | verify | Show which session a backlog pane belongs to in a shared cmux tab (iPhone and browser chips) |
| B-04 | P2 | tech | open | Perf gate "terminal frame" fails on a busy machine and blocks commits |
| B-05 | P2 | tech | open | Try two iPhone flows by hand: reopen a closed session in its own tab; start one in a project's existing pane |
| B-06 | P3 | feature | open | Let the arrow, Enter and Esc keys drive the backlog pane while it is on screen |
| B-09 | P2 | bug | verify | On the iPhone a backlog pane opens at its bottom (blank black), not its top |
| B-08 | P2 | bug | verify | A backlog pane opened while its cmux tab is off screen is 99 columns wide, so the phone scrolls sideways |
| B-37 | P1 | feature | verify | A system usage window in the browser (CPU, memory, disks) with its own button beside desktop and processes: floating, draggable and resizable like them, with clear visuals of the load |
| B-39 | P2 | bug | open | In the browser at about 1100px wide with six counts in the header, the counts spill past their box and are drawn under the buttons ("your turn", "parked" unreadable); there before B-37, which only narrowed the three computer buttons to icons below 1200px |
| B-38 | P1 | bug | verify | In the browser, a Qwen Code session's status bar is cut off and drawn over itself (the model name, mode and context text overlap on one line) |
| B-44 | P1 | bug | verify | On the iPhone, a sent message stays in the message box after the session already has it (screenshot 2026-12-23, v0.21.0); B-25 was meant to fix this |
| B-52 | P2 | bug | verify | After the PC is unlocked with nothing changed on its screen, the desktop view says "the capture helper failed" until something moves (found reviewing B-50; browser and iPhone) |
| B-50 | P1 | feature | verify | The browser's desktop view is laggy: two or three pictures a second, each asked for on its own. Now one open answer with about 21 a second (measured on the PC, corner and full screen); smaller by itself on a slow line. Costs while watched: about a third of one core and 0.5 MB/s in the corner, up to half a core and 7 MB/s full screen. The iPhone app still asks one by one: its own change |
| B-49 | P1 | bug | verify | In the browser a picture asked for a moment before the session recorded it is never asked for again: it stays one line of text, so the screen comes up short and leaves an empty band under the status bar (screenshot 2026-12-28, v0.21.4) |
| B-48 | P1 | bug | verify | Boxes with question marks under a picture in a Windows session on the iPhone (screenshot 2026-12-25): picture rows that begin with spaces of the same color were printed as text |
| B-47 | P1 | bug | verify | Opening a session's History on the iPhone sometimes shows a black screen, with no spinner and no reason (screenshot 2026-12-25) |
| B-46 | P1 | bug | verify | Pictures in a session show only as "picture" on the iPhone and in the browser (screenshot 2026-12-23): Claude Code now draws its own framed thumbnails, side by side and with no file name, and guildhall found a picture by the name above it |
| B-45 | P1 | bug | verify | The iPhone app crashes when the phone is turned while a session's title menu is open and the keyboard is up (found by the B-43 tests, 2026-12-23) |
| B-43 | P1 | bug | verify | On the iPhone a session's screen sometimes stops short of the bottom: an empty gap of about 200 pt under the message box with no keyboard showing (screenshot 2026-12-22 11:46, v0.21.0) |
| B-42 | P1 | bug | verify | On the iPhone the computer switcher and the desktop view share one monitor icon, and in a session the processes are hidden under the video's icon; each needs its own button |
| B-41 | P1 | feature | verify | Times in the iPhone's History: when each message, thought and run of tool work happened, with a heading where the day changes |
| B-40 | P1 | bug | verify | On the iPhone the desktop view's picture is blurry and hard to read, even zoomed in: full screen asked for a 320 px picture (its size was read before it was laid out), and zooming stretched that instead of fetching the part being looked at |
| B-36 | P1 | feature | verify | The desktop view and the process list in the iPhone app, made for the phone (a floating card, full screen with zoom, a half-height process sheet) |
| B-32 | P2 | bug | verify | On Windows, `--servers` lists the login service's own headless as `service:false`, and `--set-serve on` calls it "a guildhall room" before restarting it (the same detection gap behind B-30's misleading message) |
| B-31 | P1 | feature | verify | The browser History view is hard to read: small monospace prose, a muddy gray on purple, and a framed tool-step bar after nearly every paragraph |
| B-30 | P1 | bug | verify | `install:win` restarts the login service, and in that gap an open guildhall room grabs port 4319, so the new headless keeps exiting while the room serves the old build |
| B-29 | P1 | feature | verify | A Windows taskbar (system tray) icon to control guildhall, like the Mac's menu bar app |
| B-28 | P2 | bug | open | A notify setting guildhall reads as invalid is saved back as null, silently turning notifications off (the PC lost its setting this way, or similar) |
| B-27 | P1 | bug | verify | On Windows the first guildhall to hold the local pipe stays the only notifier until it exits, so an old room keeps sending with old code (no computer in links, old names) after an update |
| B-26 | P1 | bug | verify | Codex on Windows/herdr: chat named after the home folder instead of its thread name, not linked to its herdr pane, and shown "done" while working (Windows does not move an open file's mtime) |
| B-25 | P1 | bug | verify | A message sent from the iPhone stays in the composer although it arrived (no failure note) |
| B-24 | P2 | bug | verify | A picture opened full screen on the iPhone cannot be pinch-zoomed |
| B-23 | P1 | bug | verify | iPhone chat for a Windows session shows a picture's name but not the picture, though History shows it |
| B-22 | P1 | bug | verify | Tapping a "session finished" notification from another computer (the PC) opens it against the phone's current computer and errors "no such session" |
| B-21 | P3 | feature | needs design | Type into a Qwen Code session running in the Qwen4 app's Web Shell (`qwen serve`), which has no terminal: over the Web Shell's own HTTP API on its port, with every control guard |
| B-20 | P1 | feature | partly | Time-limited control grants: another computer requests access, the owner approves it on the target (browser, screen, or the iPhone app from the notification) with a matching code and a duration, and gets a key bound to that machine that expires |
| B-19 | P1 | feature | verify | Multi-computer support: the iPhone app (and the browser view) keep a list of computers, each with its own address and codes, and switch between them or show every computer's sessions together |
| B-18 | P1 | bug | verify | On Windows a switch in the room (after setting the control password) takes a long time to go from off to on, and closing the room before it does loses the change |
| B-17 | P1 | bug | verify | Sharing on the PC answered only the PC itself (host 127.0.0.1) and nothing said so; reaching it needed config.json edited by hand. Default to the user's Tailscale devices and show the address |
| B-16 | P3 | bug | open | `guildhall --sessions` (one poll, then exit) shows herdr sessions with no terminal: it exits before herdr's first background refresh |
| B-15 | P2 | feature | verify | Support sessions that run local AI models (e.g. Qwen) on the owner's Windows machine |
| B-14 | P2 | feature | partly | Run guildhall on the owner's Windows machine (never built or tested there; control needs cmux, which is macOS only) |
| B-13 | P2 | feature | verify | Draw the pictures a session's screen shows on the iPhone, not only their file names |
| B-12 | P2 | feature | needs design | A session started from the phone opens a new cmux tab even when a tab named for its project exists |
| B-11 | P1 | bug | open | History view on the iPhone is broken (details pending from the owner) |
| B-10 | P1 | bug | verify | A picture sent from the phone to a session in a narrow pane sits unsent in its prompt ("did not arrive") |

## Notes

Optional detail per item, one bullet each, starting with the bold ID and a short title. Continuation lines are
indented. Items without a note need no bullet.

- **B-01 Notifications.** A terminal room left running on code from before notifications rewrote config.json
  without `notify` on 2026-12-03, and the headless service follows that file. Restored and the room restarted
  2026-12-05; a notification arriving on the phone has not been seen since.
- **B-02 Backlog chips.** The backlog was the last chip in a five-terminal tab with nothing saying whose it was.
  Now joined to the chat in one pill, matched by the panes' folders; another project's is named for it.
- **B-03 Release.** User-facing changes since v0.16.1; `npm run release` only on the owner's go.
- **B-04 Perf gate.** Reads 4.2-4.7 cpu-ms against 4.0 at load averages of 50-150, on the last commit as well as
  with changes, so it fails for load rather than code. Raise the ceiling or judge it against load.
- **B-06 Keys.** Today they always go to the chat, in the browser too, so text meant for Claude never lands in
  the backlog. Needs a design that keeps that guarantee.
- **B-07 Remote desktop.** Parked; options drafted, none picked.
- **B-08 Off-screen pane size.** cmux sizes a terminal only when its tab is drawn: guildhall's backlog pane,
  opened from the phone, sat at 99x35 beside a chat still at 84 columns, while the IPTV tab's was 50 wide.
  Showing the tab for 2 s made it 51x60 (measured 2026-12-05). Options: guildhall shows the tab for a moment
  after a backlog command from the phone (moves the Mac's screen), the plugin waits to open the pane until the
  tab is shown, or the phone fits a wide pane to its width.
- **B-14 Windows via herdr.** Shipped on main (c07250a..6b10553): terminals behind `src/terminal/host.ts`
  (cmux, herdr), a platform layer for Windows (`src/platform/`), a Windows CI job. Verified on the Mac: the
  phone's API driving a Claude session in herdr (screen, send once, keys), and cmux unchanged on live data.
  Left: run the Windows CI job (needs a push; several POSIX-only tests are expected to fail there), try it on
  the owner's PC, move the Mac service onto the new code, and tap-free backlog driving on herdr (B-06).
- **B-19 Multi-computer.** Each computer runs its own guildhall; the app holds one address, passcode and
  control password, so reaching the PC from the phone means retyping all three in Settings and back again.
  Wanted: a list of computers with their own codes, a switcher (or one combined session list), and
  notifications from each. Mostly iPhone app work, plus a computer switcher in the browser view. Owner uses
  the browser for the PC meanwhile.
- **B-15 Qwen Code.** On feature/qwen: the harnesses behind `src/agents/` (Claude and Codex byte-identical
  before and after), Qwen Code read from its registry and transcripts, seated by herdr's Qwen integration,
  typed into and its dialogs answered like Claude's. Verified live on the PC against the local model in a
  scratch pane: row seated, send arrived once, working then done, a write_file dialog read as needs-you,
  `y` refused, Enter allowed it, history with results. Left: V-12 by the owner, the iPhone mug color built on
  the Mac (Swift cannot build here), and merging.
- **B-21 Typing into the Qwen4 app's sessions.** They are shown read-only (B-15). The Web Shell is a daemon
  that writes `~/.qwen/daemon/daemon-<port>.json` (url, workspaces, `auth`) and runs prompts through its own
  API — the transcripts carry its `turn_attempt` and `turn_result` records — so a message could be posted
  there rather than typed. Needs: the API read from Qwen Code's source rather than guessed, the same
  password, throttle and tailnet rule as every send, and the send announced on the machine's screen.

## Done

Closed work, newest first. A check marked ok lands here by itself; `backlog close B-07 "fixed (abc123)"` moves an
item here, `backlog reopen B-07` moves it back.

| ID | Closed | What |
|----|--------|------|
| B-53 | done 2027-01-01: PC on main at v0.21.6 (030638c), page and video stream answering · P1 tech · was in progress | Move the PC's guildhall from feature/smooth-desktop to main at v0.21.6 or later, then build and restart it. The video code is the same, but on the branch it misses later updates. Needs the owner's approval of a new access request; leave the PC's other shells alone |
| V-41 | verified 2026-12-31 | On the iPhone, open the PC's desktop with something moving on it: it moves smoothly in the small card, full screen and zoomed in, and text is sharp once zoomed in (for B-51) |
| B-51 | verified 2026-12-31 (V-41) · P1 feature | The iPhone app's desktop view plays the smooth stream (B-50) too, instead of asking for pictures one by one |
| V-24 | verified 2026-12-20: owner: the issue is gone | On the PC's guildhall page: drag the desktop window's corner to resize, let go, then move the mouse around the corner: it no longer resizes by itself. Drag it as big as you can: it stops at the page edge. Press ↺ (or double-click the title) and it goes back to its first size (for B-35) |
| B-35 | verified 2026-12-20 (V-24) · P1 bug | Resizing the desktop window is glitchy: hovering near its corner keeps resizing it, and once it grows past the page there is no way to shrink it back or reset it |
| V-23 | verified 2026-12-20: owner: works (own button and small window), tested from the Mac's browser | On the Mac, reload the PC's guildhall page, open the desktop window, press Processes: the PC's programs list busiest first with window titles; the game shows by name. End on something harmless asks once by name, then it closes and the list says Ended. Screen returns to the picture (for B-34) |
| B-34 | verified 2026-12-20 (V-23) · P1 feature | A process list for a computer, with a way to end a stuck one (e.g. force-close Path of Exile 2 when a test hangs it); only for whoever may control that computer's terminals, over Tailscale |
| V-21 | verified 2026-12-20: nothing to try; commits and the v0.17.1 release passed with two tiers open | Nothing to try: commits and releases no longer fail when the open sessions happen to span only two rank colors (for B-33) |
| B-33 | verified 2026-12-20 (V-21) · P1 bug | The test "live sessions land on distinct levels" reads this Mac's open sessions and fails whenever fewer than 3 rank colors happen to be open (4 sessions at levels 17-19 and 44 blocked a commit), so commits and releases fail for reasons unrelated to the change |
| V-22 | verified 2026-12-20: owner: working pretty well, tested from the Mac's browser | On the PC's guildhall page (after its service restarts on feature/desktop-view): press 'desktop' in the header. A small window opens on your main screen showing it live, with the pointer. Drag it by its title, resize from the corner, pick another screen or All, and ⤢ / double-click for full screen. Close it, and within ~10 s no guildhall-desktop process is left in Task Manager (for B-07) |
| B-07 | verified 2026-12-20 (V-22) · P1 feature | Watch a computer's desktop from guildhall: a button (with or without a terminal open) opens a movable picture-in-picture view of one screen, a chosen screen or all of them, with a full-screen option; only for whoever may see that computer's terminals, over Tailscale; view-only for now (control later); browser first, iPhone app after |
| B-03 | released 2026-12-05 as v0.16.2 (1489bea) · P1 tech · was open | Release the unreleased iPhone backlog work (Backlog key, backlog pane, pane grouping) |
