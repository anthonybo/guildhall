<h1 align="center">guildhall</h1>

<p align="center"><strong>Nine Claude Code sessions are running. Three are waiting on you.<br>You have no idea which three.</strong></p>

<p align="center">
  <sub>Every live session as a character in a pixel office — working ones at their desks, blocked ones holding a placard.<br>In your terminal, and on your phone. Reads what Claude Code already writes; installs nothing.</sub>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-d29922?style=flat-square" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/node-20%2B-3fb950?style=flat-square" alt="Node 20 or newer">
  <img src="https://img.shields.io/badge/zero%20runtime%20config-no%20hooks%2C%20no%20settings%20edits-8b949e?style=flat-square" alt="No hooks and no settings edits">
  <a href="#seeing-it-from-another-machine"><img src="https://img.shields.io/badge/browser%20%2B%20phone-included-58a6ff?style=flat-square" alt="Browser and phone client included"></a>
</p>

<p align="center">
  <img src="docs/room.gif" alt="The pixel office animating: characters typing at their desks while others walk across the floor between a couch, a kitchen counter and a ping-pong table." width="600">
</p>

Sessions that are working sit at their desks with a lit screen. Sessions waiting
on you get a placard. Everyone else walks around, gets coffee, plays ping-pong.
Below the room, a table with the detail: what each session is doing, how much
context it has left, and how long it has been ignored. A project's color is the
same in both halves, so a character you notice upstairs is one color-match away
from its row.

<img src="docs/room.svg" alt="A pixel-art office in a terminal: two rows of desks with monitors showing lines of code, characters seated at them, each project's desks on a colored carpet with its name on a nameplate and a level badge beside the desk. Two desks carry a question-mark placard for sessions waiting on an answer. Below, people stand talking, sit on a couch and stand by a kitchen counter and a ping-pong table. Underneath the room, a table lists ten sessions with tab number, level, project name in its carpet color, status, what it is doing, a context gauge and how long it has been idle." width="100%">

Sprites need a terminal that speaks the kitty graphics protocol — Ghostty, kitty,
WezTerm. Anywhere else the room falls back to half blocks and everything else is
unchanged.

It is **read-only by default**. It watches the sessions you already run — in
cmux or anywhere else — and never starts, stops, or moves one. The only thing it
writes is a "focus this tab" request to cmux, and only when you press enter.
There is one exception, off unless you turn it on: see *Typing into a session
from somewhere else* below.

### Try it

```
git clone https://github.com/anthonybo/guildhall && cd guildhall
npm install
npm start
```

That is the whole of it if you only want the room in a terminal. Nothing below is
required to use it.

### Set it up properly, on a Mac

One command, from the checkout, instead of the eight steps it replaces:

```
npm run install:mac
```

It puts `guildhall` on your PATH, builds and installs the menu bar app, and turns
on this repository's commit gates.

It does **not** start serving the browser view. Installing a menu bar app should
not quietly turn the machine into a server, and it does not need to: the app reads
the room by running `guildhall --sessions`, with no server, no port and no passcode
involved. Add `--serve` if you want the browser view as a login service, or switch
it on later from the menu bar settings — the same setting either way. Even then it
binds loopback only until you choose "the network". It reports each part and whether it actually came up.

The gates are worth a sentence, because git will not do it for you:
`core.hooksPath` is repository-local and is not carried across a clone, so a fresh
checkout starts with no pre-commit checks — including the one that refuses to
commit or push anything private. `npm run install:mac` switches them on; if you are
not using it, run `npm run hooks` once per clone. Then choose a passcode, which it deliberately
does not invent for you:

```
guildhall            # press ? for the panel, then p for the passcode
```

The room is optional from here on. Quit it and the browser view carries on,
because that is a service now.

### Upgrading, on any machine

```
guildhall --upgrade
```

Pulls, rebuilds, reinstalls both services and reloads them, from any directory.
It stops rather than guessing if the pull cannot fast-forward — an upgrade has no
business merging or rebasing on your behalf.

### Or by hand

Just the command on your PATH, without the services:

```
npm link                    # from the project, once
guildhall                   # the room, from any directory
guildhall --help            # everything it can do
```

`npm link` also builds the bundle, which is what `guildhall` runs — measured at
0.15s to start against 0.49s through the TypeScript loader, and a third of a
second is worth noticing on a program you open to glance at something.

Nothing is installed into Claude Code. No hooks, no settings file is edited, no
wrapper around your terminal — it reads the registry and transcripts Claude Code
already writes, which is why it sees sessions you started anywhere.

## What it does

| | |
| --- | --- |
| **The room** | Every live session as a character. Working sessions sit at a lit desk; ones waiting on you get a placard; the rest get coffee. |
| **The table** | What each session is doing, context left, how long it has been ignored. |
| **[The browser view](#seeing-it-from-another-machine)** | The same room and list on your phone or another computer, behind a passcode. Off by default — `s`. |
| **[The live terminal](#typing-into-a-session-from-somewhere-else)** | Open a session's real terminal from the browser, read it, and type into it — and read the conversation back further than the screen goes. Off by default, and behind a second password. |
| **[The iPhone app](#the-iphone-app)** | A native client for the same server: the office as its home screen, every session's live terminal and history, links you can tap, and new sessions started from the phone. Built from source. |
| **[Notifications](#notifications-on-your-phone--ntfy)** | Your phone buzzes when a session finishes or needs you, through a self-hosted ntfy. Tapping one opens that session in the app. |
| **[The menu bar](#the-menu-bar)** | A glance at the top of the screen says whether anything is working or waiting on you. |
| **[pressroom](#commits-and-deploys)** | What has been committed, pushed, built and deployed, across every repo. |
| **[Codex sessions](#codex)** | OpenAI's Codex alongside Claude Code, read the same way and shown in the same room. Off by default — `x`. |
| **[Keeping the machine awake](#keeping-the-machine-awake)** | Hold off sleep while sessions are working, so a long job survives you walking away. |

## Keys

| key | |
| --- | --- |
| `↑` `↓` | move the selection |
| `⏎` | jump to that session's cmux tab |
| `f` | show only sessions that need you |
| `l` | all labels, or only the ones that need you |
| `a` | keep the machine awake, or let it sleep |
| `x` | show Codex sessions too, or only Claude Code |
| `tab` | cycle room / split / table |
| `?` | what everything on screen means |
| `r` | force a redraw |
| `q` | quit |

`--no-awake` starts with the sleep hold off. `--once` prints a single frame and
exits. `--demo` runs against a fictional office, which is handy for seeing what
this looks like before you have anything running.

It reflows rather than truncating. Identity is never the thing that goes: the
context gauge yields first, then the project name narrows, so a row always tells
you *which* session it is.

<img src="docs/narrow.svg" alt="The same office at 72 columns: desks pack into more rows, the context gauge is dropped and project names shorten, but every session is still listed with its tab number, level, name and status." width="70%">

Press `?` for a panel explaining every status, what the sleep hold does and does
not promise, what a level counts, and how to read the room. Any key closes it.

## What it reads

Nothing is installed and no session is instrumented. Everything is already on
disk:

- `~/.claude/sessions/<pid>.json` — one registry entry per running process
- `~/.claude/projects/<slug>/<sessionId>.jsonl` — the session transcript
- cmux's window layout, for the tab to jump to
- `~/.codex/sessions/**/rollout-*.jsonl` — Codex transcripts, when Codex is on
- `~/.codex/thread-writer-locks/` — which Codex threads are open, when Codex is on

None of those three are documented interfaces, so all of them may change. The
registry has a supported replacement — `claude agents --json` — and guildhall
falls back to it whenever the directory comes back empty, which is the shape
that failure takes: the path moved, or the schema changed and every entry was
discarded. It is the fallback rather than the primary for a measured reason: the
CLI costs ~730ms per call against ~0.6ms to read the directory, and the room
polls every two seconds. The lookup runs in the background and never blocks a
frame, so the cost of the registry breaking is that sessions appear one poll
late. The transcript has no supported equivalent, and everything interesting —
what a session is doing, its context use, its level — comes from there.

## Two things worth knowing

**Status is derived, not reported.** Claude Code writes `busy` on state *change*,
never as a heartbeat, so a session killed mid-turn stays `busy` forever — and a
session that ended its turn on a question reports `idle` even though it is
waiting on you. Guildhall decides whose turn it is from the registry and the
transcript together. See `src/data/state.ts`.

**Levels measure work, not time.** `XP = 25·commits + 3·edits + 15·subagents +
minutes worked`, on an `n³/3` curve. Minutes come from summed turn durations, so
a session left open overnight scores nothing for it. Commits are weighted highest
but cannot be the base — if you gate commits behind approval, your busiest
sessions will have none. The curve is anchored to a measured accumulation rate
(~572 XP/day for the heaviest session observed), which puts a month of hard work
at level 37 and a year at 85. See `src/data/score.ts`.

## Codex

OpenAI's Codex sessions appear in the same room and the same table as Claude Code
ones. **Off by default** — press `x`, flip *Show Codex sessions too* in the menu
bar, or set `"codex": true` in the config. `--codex` and `--no-codex` override it
for one run.

Nothing is installed on the Codex side either. It reads the same two things Codex
already writes:

- `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` — the transcript
- `~/.codex/thread-writer-locks/<id>.lock` — one file per open thread

**Liveness comes from the lock, not from the transcript's age.** Codex removes
the lock when a session ends and holds it open while the session lives, so the
file existing *is* the answer. Age is not: the lock's timestamp is when the
session started and is never refreshed, so a thread quiet since yesterday is
still a thread. Guildhall used to drop those after 24 hours, which meant a Codex
session left open overnight vanished from the room while somebody was sitting in
it. A lock nobody holds — SIGKILL, a power cut — is culled by a sweep once a
minute, which is off the poll path because it costs about 50 cpu-ms against a
3 cpu-ms budget for the whole Codex read.

**Which harness a desk belongs to** is drawn on it: a coral burst for Claude
Code, a teal knot for Codex and a violet star for Qwen Code, in the gap column
beside each desk. The table and the browser list show the same marks in the same
colors. They are drawn here rather than copied, they identify those vendors' own
products, and guildhall claims no affiliation with any of them — see `NOTICE`.

### What works, and what does not

| | |
| --- | --- |
| Reading sessions, state, context, level | yes |
| Today's spend, counted alongside Claude's | yes |
| Sending a message from the browser | yes — `codex queue`, since a Codex session has no cmux tab to type into |
| Starting a Codex session from the browser | **no.** `+ session` always runs Claude Code |
| Seeing that a Codex session is waiting on an approval | **no.** Nothing in the files says so |

The two gaps are deliberate rather than forgotten, and `docs/codex.md` records
why. Starting one is not a small change: the browser waits for the row carrying
the *cmux workspace* it just created, which is what stops it opening an unrelated
session's terminal — and a Codex session has no workspace, so that correlation
does not exist. The alternatives are inference, and inference is what once opened
someone else's terminal mid-conversation.

## Qwen Code

Sessions of Qwen Code — the coding agent a local Qwen model runs under — appear in
the same room, table and browser list, marked with a violet star. **Off by
default**, like Codex: click the `qwen` row in the `?` panel, or set `"qwen": true`
in the config. `--qwen` and `--no-qwen` override it for one run.

Nothing is installed on the Qwen side. It reads what Qwen Code already writes: a
registry file per running process in `~/.qwen/sessions/`, and each session's
transcript under `~/.qwen/projects/`. Which herdr pane a session is in comes from
herdr's own Qwen integration.

| | |
| --- | --- |
| Reading sessions, state, context, history | yes |
| Typing into one, and its keys, from the browser or the phone | yes, when it runs in a herdr pane |
| Seeing that it is waiting to be allowed a tool | yes, read off its screen while a tool call is pending |
| Answering that from away | yes, with the arrows, Enter and Escape, as for Claude Code |
| Sessions in the Qwen4 app's Web Shell (`qwen serve`) | shown, read-only: there is no terminal to type into |
| Starting a Qwen session from the browser | **no.** `+ session` always runs Claude Code |

`docs/qwen.md` has what each part reads and what was measured.

## Keeping the machine awake

While any session is mid-task, guildhall holds a power assertion
(`caffeinate -dims`) so a long build is not lost to a sleeping laptop. It lets go
when the last one stops.

It is **conditional, not a permanent hold**. Enabled means "do not sleep while
something is working", not "never sleep" — with nothing running, your machine
sleeps on its normal schedule. The header says which of the three you are in:

| | |
| --- | --- |
| `● holding awake · work in progress` | something is working, sleep blocked |
| `◐ awake when working · idle, may sleep` | enabled, nothing running, free to sleep |
| `○ sleeps normally · never held` | disabled |

The screen is held on as well as the machine. That was not the original
behavior, and leaving it out was a mistake worth naming: `displaysleep` is
commonly two minutes on battery and the screen lock is commonly immediate, so
the machine stayed up exactly as promised while the display blanked and
locked — which is indistinguishable from the feature not working. Set
`"awakeDisplay": false` in the config file to let the screen sleep on its own
and keep the battery.

One limit remains: **closing the lid still sleeps the machine**, which no power
assertion can override.

Sessions *waiting on you* deliberately do not qualify. Holding the machine open
for a session that is waiting on a human would mean never sleeping again.

Press `a` to arm or disarm it at any time; disarming releases the assertion
immediately. The header shows which of the three states you are in — holding,
armed but idle, or off. Start with `--no-awake` to have it off from the outset.

**The catch:** the room only protects the machine while it is running, which is
the wrong shape for the job — a build runs longest exactly when nobody is
watching a dashboard. `guildhall --guard` is the headless version: same polling
and the same assertion, no rendering, logging each transition.

```
guildhall --guard
2026-08-07 07:56:10  guildhall guard started (pid 1234)
2026-08-07 07:56:10  holding sleep off — orchard, saltmarsh
2026-08-07 08:14:02  released
```

To have it always on, install it as a launch agent:

```
cp contrib/dev.guildhall.guard.plist ~/Library/LaunchAgents/
# edit the two paths inside, then
launchctl load ~/Library/LaunchAgents/dev.guildhall.guard.plist
```

Unlike the room, the guard does not exit when no sessions are live — a machine
with nothing running now is exactly the one that will have something running in
ten minutes.

## Seeing it from another machine

`s` starts a small read-only web server so your other computers and your phone
can watch the same room. It is **off by default** and the choice is remembered.

```
guildhall --serve          # or press s while it is running
```

The browser runs the same office — same planner, same seating, same behavior —
against a JSON feed, so it cannot drift from the terminal. On a phone the room is
hidden and the list carries everything; the office at 100 columns is a smear on a
5-inch screen, and "what is the status" is the question a phone is asking.

<img src="docs/web-room.jpg" alt="The office in a browser: desks on colored carpets with project nameplates down their sides, characters seated at lit monitors, level badges beside each desk, two question-mark placards, and a gold banner reading '⌘3 Needs you'. A header strip counts each state." width="100%">

Underneath it, the same list the terminal shows, grouped by who needs you first.

<img src="docs/web-list.jpg" alt="The session list in a browser, grouped into Needs you, Working, Finished unread, Your turn and Parked. Each row carries a tab number badge, the project name in its carpet color, what the session is doing, its state, context percentage and how long it has been idle." width="100%">

*Both are `--demo`: every project name and sentence above is invented, so the
images never carry anyone's real work.*

**Every session keeps one character** for its whole life, and it is the same one
in the terminal, the browser and the iPhone app — the server deals it and every
client draws what it is told. If you do not like the one a session got, open its
row and press **New character** (on the iPhone, **⋯ → New Character** on the
session's screen): the server picks one no other live session is wearing, and
every screen shows it within a couple of seconds. It changes what everyone sees,
so it asks for the control password, like typing into a session does.

### The port, and more than one server

The default is **4319**, and the reason is worth a line: it was 4318, which is
OpenTelemetry's OTLP/HTTP port by convention, so any machine running a trace
collector already held it. If 4319 collides on your machine, *Random* in the menu
bar settings or `r` at the terminal's port prompt takes a free one. Both use the
same picker — the menu bar through `guildhall --pick-port`, the terminal in
process — and it bind-tests every candidate and stays below 32768, because macOS
hands out ephemeral ports above that and a listener up there works until the day
it does not.

Nothing stops two guildhalls serving at once — the installed service and a
`tools/serve.mjs` watcher, say — and on different ports they never collide, so
nothing used to notice. Each costs about 1% of a core, both are reachable, and
they can be running different builds. So each server announces itself in
`~/.config/guildhall/servers/<pid>.json`, `guildhall --servers` lists them, and
`guildhall --stop-server <pid>` stops one. The menu bar shows the same thing with
a button, and stopping a watcher's child means stopping the watcher — otherwise it
restarts it about nine seconds later.

Who can reach it is one choice with three answers, and the default is **your
Tailscale devices**: this computer and the machines on your tailnet, but not the rest
of your home network. Change it with `w` in the room's settings panel (`?`), "Reachable
on" in the menu bar settings, or `guildhall --share tailscale|network|local`; it takes
effect at once. `network` answers on every network the computer is on, and `local` only
on the computer itself. The room's panel and the `--headless` startup line say who can
reach it and the address to open. It is never meant for the public internet.

**When the machine sleeps, the page says so.** The server lives on the machine
being watched, so a laptop that sleeps once its work finishes takes the feed with
it. The page keeps the last numbers, dims them, and names their age — *"this is
how it looked 40 minutes ago"* — rather than presenting hours-old state as
current, which is the one thing a status page must never do. It reconnects by
itself when the machine wakes; no refresh, no logging in again.

There is nothing to fix beyond that, because a sleeping machine genuinely has
nothing to report: every session is idle by definition. If you want it reachable
around the clock, keep the machine awake in System Settings or run the server
somewhere that never sleeps. `--guard` will not do it — it holds sleep off only
while something is *working*, which is exactly the window that has already closed.

Access needs a four-digit passcode, typed into the page. Press `?` in the
terminal to see the address and the code. It is asked once per device and then
remembered as a session cookie — the code itself is never put in a URL, so it
cannot end up in browser history, a shared link, or a proxy log.

Four digits is ten thousand combinations, which a script would try in under a
second, so the code is not the security — the throttle is. Five wrong answers
from one address and it stops answering, doubling each time up to half an hour.
That turns an exhaustive search from seconds into months. Change the code in
`~/.config/guildhall/passcode`.

**Anyone who gets in can read session titles, the last thing each session said,
filenames being edited and commands that were run** — which is the reason it is
off unless you ask for it.

With control off, nothing it serves can change anything. There is no endpoint that writes, on this
machine or in any session, so the worst case of leaving it on is disclosure, not
damage.

### Leaving it running — the browser view without a terminal

The room and the server started life together, which tied the browser view to a
terminal window somebody had to leave open. `--headless` is that view on its own:
it serves, holds sleep off while sessions work, and draws nothing at all.

```
guildhall --headless
2026-08-19 15:39:06  guildhall headless on 127.0.0.1:4319 (pid 1234) — 0.6.0
```

Run it at login so it survives a reboot, which is the point — a phone checking on
the machine should not depend on whether you happened to leave a terminal open:

```
cp contrib/dev.guildhall.headless.plist ~/Library/LaunchAgents/
# edit the two paths inside first — `which node` prints the one you need
launchctl load ~/Library/LaunchAgents/dev.guildhall.headless.plist
```

It is up when this answers `401`, which is the passcode gate rather than a
failure:

```
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:4319/
```

Two things to get right. **Use the absolute path to `node`** in the plist:
launchd starts with almost no environment, so nvm's PATH does not exist and a
linked `guildhall` is not on it. And **do not run this and `--guard` together** —
headless already holds sleep off, so the pair would poll the same registry twice
and assert the same thing.

The room is then optional. Open `guildhall` in a terminal when you want to watch
it, quit it when you do not, and the browser view carries on either way.

### The menu bar

`npm run install:mac` also builds a small macOS menu bar app, so the answer to
"does anything need me" is a glance at the top of the screen rather than opening
anything.

<img src="docs/menubar.png" alt="The menu bar icon: a green hall glyph with the number of working sessions beside it." width="420">

The icon carries the state, and the shape changes with the color so it does not
depend on color vision:

| | |
|---|---|
| **green** filled hall, with a count | that many sessions are working |
| **orange** warning triangle, with a count | that many are waiting on you |
| plain hall, no count | everything is idle or finished |
| plain hall and a dash | the service is not answering |

Clicking it lists every session grouped by project, foldable, with what each one
is doing, how full its context window is, and its cmux tab — click a row to bring
that terminal to the front. Underneath, the plan's five-hour and weekly quota and
what today has cost, read from Anthropic's usage endpoint and `ccusage` and cached
so the numbers cost nothing to look at.

Settings changes the port — with *Random* for one nothing is listening on —
the passcode, whether the browser may type into sessions, whether Codex sessions
are shown, the screen hold and the label placement, and can start, stop or restart
the service — everything the terminal's `?` panel can do. It sets the control
password too, by handing it to guildhall on stdin rather than hashing it itself,
so there is one implementation of storing that credential.

It also reports two things you cannot otherwise see: another guildhall serving,
with a button to stop it, and whether the process actually doing the serving is
able to type into cmux sessions at all. Both are read from what each server writes
about itself, because this app is not the process doing the serving and would
otherwise be answering a different question.

It needs Xcode to build, is not code-signed, and therefore runs on the machine
that built it — which is why the installer builds it rather than shipping a binary.
Quitting the icon does not stop the browser view; they are separate services.

```
launchctl bootout gui/$(id -u)/dev.guildhall.bar   # stop the icon coming back
```

### Reaching it from anywhere — Tailscale

Put the machines on a [tailnet](https://tailscale.com/) and the default needs no
change: guildhall answers its Tailscale address, from your phone on mobile data too.
(To reach it from a device that is NOT on Tailscale, choose `network`.)

```
brew install --cask tailscale     # then sign in on the Mac and on the phone
tailscale ip -4                   # the 100.x.y.z address to use
```

Open `http://100.x.y.z:4319` on the phone and enter the passcode. The traffic is
encrypted by Tailscale and the machine is never exposed to the public internet —
which is also why **control is refused on a plain LAN**: a shared secret on a
network you hand to guests is not a boundary.

Add it to your phone's home screen and it opens like an app, without browser
chrome.

### Notifications on your phone — ntfy

guildhall can tell your phone when a session **finishes a turn** or **starts
needing you** (a permission prompt, a question, a session stuck before it can
start). It posts to an [ntfy](https://docs.ntfy.sh/) server that you run on the
Mac, the ntfy iOS app subscribes to it over the tailnet, and tapping a
notification opens the guildhall app on that session
(`guildhall://session/<id>?computer=<host>:<port>`). The app switches to the
computer the session is on when it is one you saved there, so a notification from
another computer opens on that computer.

It is off until you configure it, and the text — a project name and what the
session just said — **never goes to a public server**. guildhall refuses any
address that is not this machine, the LAN or the tailnet unless the setting says
`"allowPublicHost": true`.

**1. The server.** Not `brew install ntfy`: on macOS that is the client only, with
no `serve` command. Build the server from ntfy's own source with Go, the way its
Makefile's `cli-darwin-server` target does — the published module leaves out the
two web folders the server embeds, so give it empty ones:

```sh
go mod download heckel.io/ntfy/v2@v2.38.2
cp -R "$(go env GOMODCACHE)/heckel.io/ntfy/v2@v2.38.2" /tmp/ntfy-src && chmod -R u+w /tmp/ntfy-src
cd /tmp/ntfy-src && mkdir -p server/docs server/site && touch server/docs/index.html server/site/app.html
CGO_ENABLED=1 go build -o ~/.local/ntfy-server/ntfy -tags sqlite_omit_load_extension,osusergo,netgo .
```

Then write `~/.config/ntfy/server.yml`:

```yaml
base-url: "http://your-mac.your-tailnet.ts.net:2586"   # the Mac's tailnet name
listen-http: "100.x.y.z:2586"                        # `tailscale ip -4`; tailnet only
upstream-base-url: "https://ntfy.sh"
cache-file: "/Users/you/.config/ntfy/cache.db"
```

`upstream-base-url` is what makes delivery instant on an iPhone. iOS only wakes
an app for Apple's push service, which a self-hosted server cannot reach, so
ntfy.sh relays a wake-up carrying **only a message id** and the phone then fetches
the message itself from your server. Without it, notifications arrive whenever iOS
next lets the app poll, which can be many minutes.

Run it at login with `contrib/dev.guildhall.ntfy.plist` (substitute the paths
first; the header says which). In the ntfy app, add a subscription to your topic
with "Use another server" set to the `base-url` above.

**2. guildhall.** Add this to `~/.config/guildhall/config.json`; a running
guildhall picks it up within a poll:

```json
"notify": { "url": "http://your-mac.your-tailnet.ts.net:2586", "topic": "guildhall-a-long-random-name" }
```

The topic is the only thing between a guesser and your notifications on a server
without access control, so make it long and random. If the server requires a
login, put an access token (`ntfy token add`) in `~/.config/guildhall/ntfy-token`
with `chmod 600` — never in config.json, which is the file people paste when
asking for help. The token must be a single line, in a regular file you own; one
others can read, a symlink, or one with a second line is refused, not used.

A LAN address or a `.local` name works, but it is private only on the network the
Mac is on — on someone else's Wi-Fi the same address is a stranger's machine — so
guildhall says so once in its log. The tailnet name does not have that problem.
A server that answers with a redirect is not followed: the post would go wherever
the redirect points.

Only one guildhall posts, however many are running: the one answering the menu
bar (the room, the headless service and the guard elect it between themselves),
so each event arrives once. A state must hold for about six seconds before it is
announced, so a prompt you answer at the desk, or a turn followed at once by the
next, does not reach your phone. A session that keeps asking without doing any
work in between is announced at most every 30 seconds; a question that comes sooner
is held, not dropped, and sent when the 30 seconds are up if it is still waiting. "Needs you" is sent at high
priority, "done" at the default. When more sessions change at once than can be
sent together (an agent team finishing), you get one notification counting them
instead.

Problems — an address refused, a server not answering — are logged once, never
once per event, by whichever guildhall is posting: the headless service in
`~/Library/Logs/guildhall-headless.log`, the guard in
`~/Library/Logs/guildhall-guard.log`, and the room, which cannot print over its
own picture, in `~/.config/guildhall/notify.log`.

### The iPhone app

`ios/` is a native SwiftUI app for the same server the browser talks to. Everything
it shows comes from the server, so it draws the same sessions, the same characters
and the same states as the terminal and the browser, a couple of seconds apart at
most.

- **The Office is the home screen.** Working sessions type at desks under the
  windows. Anyone who needs you queues at your desk with their question in a bubble.
  The finished and idle are in a live break room, playing, talking and napping on
  the couch. Tap anyone to open their session.
- **The live terminal.** The session's real screen, readable at phone width, with a
  key bar for the keys a prompt needs (Esc, Up, Down, Shift-Tab, Enter and a few
  Ctrl keys), a composer that
  sends text, pictures from the camera roll and slash commands, and **links you can
  tap**. A link that runs off the edge of a row opens whole from either half. The
  ••• menu lists the links on the screen with **Open**, **Copy Link** and **Share**,
  because a link to the Mac's own `localhost` opens nothing on a phone and has to be
  copied instead.
- **History.** The conversation read from the transcript, further back than the
  screen goes, with replies formatted, pictures inline and links tappable.
  Long-press a reply to copy it, copy its code, or open one of its links.
- **New sessions** in any project, or a new project, started from the **+** on the
  home screen. A session closed recently can be reopened in its own cmux tab.
- **New Character**, from the ••• menu on a session's screen.

Watching needs the passcode; typing, starting sessions and changing a character need
the control password too, exactly as in the browser. Both live in the phone's
Keychain, on that device only.

It is not on the App Store. You build it with Xcode and install it over USB or
Wi-Fi with one command. A free Apple ID is enough, but then the app stops opening after seven
days and the same command puts it back. [ios/README.md](ios/README.md) has the
steps, the settings and the tests.

## Commits and deploys

The **pressroom** button in the browser header opens what has actually shipped:
one dense line per repository — branch, commits ahead of the upstream, dirty
files, whether the pipeline passed, whether it is live — and a feed of commits,
pushes, workflow runs and deploys underneath.

`↑3` is the line that earns its place. Every project here deploys by pushing, so
three commits ahead of the upstream is three commits of work that exist on this
laptop and nowhere else.

It reads [pressroom](https://github.com/anthonybo/pressroom), which is a separate
program — guildhall watches sessions, pressroom watches repositories, and the two
answer different questions. Install it and the panel fills; leave it out and the
panel says so rather than sitting empty.

```
cd ~/projects/pressroom && npm link
```

The local half is git only and takes about two seconds. Workflow runs and
Cloudflare deploys take about seventeen, because every Worker repo spawns its own
wrangler, so they are fetched only when you ask — the toggle is remembered.

## Terminals: cmux and herdr

Reading a session's screen, typing into it from the phone, and opening tabs all go
through the terminal the session runs in. guildhall speaks to two:

- **[cmux](https://cmux.dev)**, a Mac app. Everything works, including taps in a
  pane beside the chat and holding a pane at the phone's size.
- **[herdr](https://herdr.ink)**, a terminal multiplexer that runs inside the terminal
  you already use, on macOS, Linux and Windows. Everything works except taps inside a
  pane (herdr has no way to send a click) — a backlog beside the chat is driven with
  its keys instead.

On the Mac both are on, cmux first: new tabs open in cmux, and sessions running in
herdr are found too. Elsewhere herdr is the only one. `GUILDHALL_TERMINALS=herdr,cmux`
picks them and their order. Each lives in its own folder under `src/terminal/`, behind
the interface in `src/terminal/host.ts`; adding another terminal is another folder.

### Running on Windows

Not yet tried on a real Windows machine — the code paths are covered by tests that
fake Windows' tools, and CI runs the checks on Windows. Please report what breaks.

1. Install [Node](https://nodejs.org) 20 or newer, Git, and Claude Code.
2. Install herdr from PowerShell, then open a new window so it is on PATH:
   `powershell -ExecutionPolicy Bypass -c "irm https://herdr.dev/install.ps1 | iex"`
3. In Windows Terminal, run `herdr`, and start your Claude sessions in its panes
   (`claude` at a pane's prompt). Sessions started outside herdr are shown, but
   cannot be typed into.
4. Get guildhall: `git clone`, then `npm install` (which builds it).
5. Set it up: `npm run install:win -- --serve`. That serves the browser and the phone
   at every logon (a hidden launcher in your Startup folder, no admin needed, logging
   to `%LOCALAPPDATA%\guildhall\logs`) and puts the **guildhall icon in the taskbar**,
   built on your PC with the C# compiler Windows already has, so there is nothing else
   to install. Leave out `-- --serve` for the icon alone. Run it again after a
   `git pull` to rebuild and restart both.
6. Set the codes from the icon's right-click menu: **Set the view passcode…** (to
   view) and, to type from elsewhere, **Set the control password…** then **Let the
   browser type into sessions**. The same from a terminal:
   `node dist/main.mjs --set-passcode`, `--set-control-password`, `--set-control on`.
7. The icon: left-click for your sessions (who needs you, who is working, the plan
   quota), right-click for who can reach it, control, Codex and Qwen, keep-awake, and
   starting or stopping the server. It turns orange with a count when a session needs
   you, green while sessions work, and shows a dash when guildhall is not running.
   Windows may tuck a new icon under the ^ by the clock; drag it onto the taskbar to
   keep it in view. The browser address is `http://your-pc:4319` (your Tailscale
   devices by default). `node dist/main.mjs` is the room in a terminal, for watching.
8. Windows Firewall blocks other devices until node is allowed. If its prompt did not
   appear or was dismissed, run once in PowerShell as Administrator:
   `New-NetFirewallRule -DisplayName "guildhall" -Direction Inbound -Protocol TCP -LocalPort 4319 -RemoteAddress 100.64.0.0/10 -Action Allow`
   (`guildhall --share` prints the exact line for your port and choice).
9. For pictures in the phone's and browser's chat, install the
   [image-preview](#typing-into-a-session-from-somewhere-else) plugin as on the Mac,
   **and** tell Claude Code that herdr draws pictures. herdr passes them through, but
   Claude Code's own check misses it and shows only the file name. In
   `%USERPROFILE%\.claude\settings.json`:
   `{ "env": { "CLAUDE_CODE_FORCE_TERMINAL_IMAGES": "1" } }`
   Then start new sessions. Without this, a picture Claude reads is only in History.
   Only set it if you run Claude Code only inside herdr on that machine; a terminal
   without the kitty graphics protocol prints garbage instead of the file name. (The
   plugin documents herdr support; this step has not yet been confirmed on Windows.)

Mac-only pieces stay Mac-only: the menu bar app (the taskbar icon is its Windows counterpart), the iPhone app's build (the phone
itself talks to a Windows server like any other), and `npm run release`.

## Requirements

- Node 20+
- cmux (macOS) or herdr (macOS, Linux, Windows) to see a session's screen and type
  into it; see above. Without either, the room, the table and the scoring still work
  anywhere Claude Code does. Set `GUILDHALL_CMUX` or `GUILDHALL_HERDR` if the binary
  is not in the usual place. The sleep hold works on macOS and Windows.
- A terminal implementing the kitty graphics protocol — Ghostty, kitty, or
  WezTerm — for the sprites. Anything else falls back to half-block rendering.
- The `codex` CLI, only if you switch Codex sessions on. Reading them needs
  nothing but the files it already writes; sending a message to one shells out to
  `codex queue`.
- Xcode, only for the menu bar app, because it is built on the machine that runs
  it rather than shipped as a binary — it is not code-signed, so a build from
  somewhere else would not run. `npm run install:mac` skips it with a message when
  there is no Swift toolchain, and everything else still installs.
- Xcode and XcodeGen, only for the iPhone app, for the same reason: you build and
  sign it yourself. See [ios/README.md](ios/README.md).

## Layout

```
src/
  main.ts          driver: frame loop, input, image transport
  data.ts          joins registry + transcripts + terminal tabs into Sessions
  data/            paths · registry · agents · transcript · digest · state · score · describe
  terminal/        the terminal a session runs in, behind one interface (host.ts)
  terminal/cmux/   cmux: reading its tabs, typing, fit, and whether this process may drive it
  data/codex.ts    Codex sessions, from rollouts and the lock directory
  office.ts        Office — drawing and labels
  office/          model · plan (pure layout) · room (seats, paths) · sim (behavior)
  canvas.ts        half-block pixel canvas
  kitty.ts         graphics protocol, terminal reply demultiplexer
  characters.ts    sprite sheets
  screens.ts       generated monitors and level badges
  logos.ts         the harness marks, one definition for every surface
  props.ts         generated furniture
  table.ts         the detail table
  theme.ts         palette, tiers
  port.ts          which port to use, and how a free one is found
  servers.ts       which guildhalls are serving, and stopping one
  serve.ts, serve/ the browser view's server and its JSON API
  notify.ts        posts to ntfy when a session finishes or needs you
web/               the browser client
swift/             the menu bar app
ios/               the iPhone app (SwiftUI; its own README)
```

`npm test` runs the suite; `npm run check` adds the type check and the rest of the
gates. `npm run dev` runs from source without the build step.

The type check covers `src`, `web` and `tools`. It used to cover only `src`, which
is how the browser client shipped a call that could not work: it built the
compositor's scene without a field the type required, `tsc` had nothing to say
because the directory was not in the program, and the page rendered a working
header over an empty room.

## Documentation images

`npm run docs` regenerates everything in `docs/`, and `npm run release` does it
for you — so the picture cannot lag the program. `npm run check` fails if the
committed images no longer match what the code renders; they are byte-for-byte
deterministic, so any difference means the look changed and nobody regenerated. They are drawn
from the fictional office in `src/demo.ts`, so they are reproducible and contain
nobody's real project names or half-finished sentences.

`tools/shot.ts` composites the same layers the terminal does — the sprites,
workstations and level badges are kitty images and never touch the text grid, so
a plain ANSI capture shows only the half-block fallback, which looks like a
different program. The room is embedded as a raster and every label is real SVG
text on top, which keeps it readable at any zoom.

## Versioning

The header shows `version · commit`, e.g. `v0.2.0 · 616067a`. The commit is read
straight out of `.git` rather than by shelling out, and it is there to answer the
one question a version number cannot: *is the process I am looking at the one I
just built?* A dashboard you leave running for days will happily predate the
feature you are trying to use — which is exactly how a keep-awake can appear to
be running while the process is older than it.

To cut a release:

```
npm run release                              # patch
npm_config_level=minor npm run release       # minor
```

That runs the checks, bumps `package.json`, tags the commit, and pushes with the
tag — so the number and the tag cannot drift apart.

## Credits

Character sprites and the simulation model come from
[pixel-agents](https://github.com/pixel-agents-hq/pixel-agents) (MIT) — see
`assets/characters/LICENSE-pixel-agents.txt`. The room deviates from it in three
deliberate ways, each documented at the top of `src/office.ts`.

Pictures in the live terminal come from the
[image-preview](https://github.com/hedingerm/image-preview) Claude Code plugin by
Manuel Hedinger (MIT), installed separately; guildhall ships none of its code. See
[Pictures](#typing-into-a-session-from-somewhere-else).

## Typing into a session from somewhere else

`"control": true` in the config lets the browser open a session's **real
terminal** — the one already on your screen, not a second copy — read what it is
showing, and type into it. It works through cmux's socket API: `terminal.replay`
to see the screen as a styled grid, and `terminal.input` to type. Press ⌨ on a row
to open it.

**Reading further back than the screen goes.** The terminal shows one screenful and
cannot show more, and that is not guildhall's to fix: Claude Code draws on the
terminal's *alternate* screen, where Ghostty — which cmux embeds — hardcodes
`scrollback-limit = 0`, so the lines are discarded by the emulator before cmux sees
them. Every Claude pane reports `scrollback_rows: 0` against 115 for a plain shell
pane. It is [cmux #2334](https://github.com/manaflow-ai/cmux/issues/2334), and it is
open.

So the history is read from the transcript on disk instead. **☰** in the terminal bar
opens it: the same conversation, styled the same way, links clickable, scrolling up to
page further back. A separate view rather than a replacement, because a transcript
cannot draw a status bar and cannot answer a prompt — both of which are the point of
the live screen. These files reach 119MB, so nothing reads one whole: it seeks to the
end and walks backwards a chunk at a time, about 19ms for the first page.

Rebuilding a scrollback from the screens guildhall already polls was tried and does
not work; the measurements are in `MISTAKES.md`.

**Pictures.** The history shows every image in the conversation, both the ones Claude
read and the ones you pasted, straight from the transcript, so they still show after
their files are gone. They load as you scroll near them, and tapping one opens it full
size.

The live terminal shows them too, when the session draws them. Claude Code does not
preview images in the terminal on its own; the
[image-preview](https://github.com/hedingerm/image-preview) plugin by Manuel Hedinger
(MIT) does, under every image the Read tool opens, using the kitty graphics protocol
that cmux's Ghostty speaks:

```
/plugin marketplace add hedingerm/claude-plugins
/plugin install image-preview@hedingerm
```

Then start a new session. In herdr (and so on Windows) also set
`CLAUDE_CODE_FORCE_TERMINAL_IMAGES=1` in Claude Code's settings `env`: herdr passes
pictures through, but Claude Code's check does not see it and prints only the file
name, so the chat has nothing to draw (step 9 of
[Running on Windows](#running-on-windows)). cmux hands guildhall only the cells a picture covers, never
its pixels, so the browser finds the file from the name printed above the picture and
the path the session's Read was given, and draws that. It serves only an image that
session itself read. Pasted-image thumbnails and the plugin's `/img` viewer have no file
behind them, so the browser shows a `[picture]` line in their place.

Text and the Enter that submits it travel in **one** call. They used to be two —
`send` then `send-key Enter` — and the gap between them was long enough to lose the
Enter, which put the message in Claude Code's prompt and left it sitting there.

Not `claude -p --resume`, which was the obvious alternative and is wrong for
this: it starts a *second* process against the same transcript, so you get two
writers on one conversation and nothing appears in the terminal you are actually
looking at.

**This is the one thing here that can change your machine**, and it is treated
that way. Anyone holding the control token can send text to Claude Code in every
repository you have open, which reaches editing files and running commands. So:

- **A separate credential.** A password you choose, not the four-digit view
  passcode. Watching and typing are different privileges, and a device trusted
  with one has not been trusted with the other. You set it on the machine —
  press `?` then `c` — because that is the trust boundary, and it is stored
  **scrypted**, so the file holds a hash rather than anything anyone can type.
  Eight characters minimum, and the throttle is what actually protects it: five
  wrong tries then a doubling wait, which works out at about 405 guesses a year.
  Eight lowercase letters is 2.1e11 combinations, so that is 260 million years
  to get halfway. The floor was twelve first, which was over-specified — long
  enough to be irritating to type on a phone, which is the one place this
  credential exists to be used. With no password set, control is closed
  rather than open.
- **Off unless you turn it on**, with its own switch independent of `serve`.
- **Loopback or tailnet only.** Never a plain LAN, whatever the config says. A
  shared secret on a network you also hand to guests is not a boundary, and no
  amount of token length fixes being reachable by every device on the subnet.
- **Permission prompts stay yours.** Keys that would answer one are refused, so
  a remote caller cannot approve its own tool use.
- **Every send is printed** above the footer on the machine's own screen. Acting
  here remotely is possible; doing it unseen is not.

A **Claude Code** session must be in a cmux tab. Without one there is no terminal
to address, and guildhall refuses rather than guessing — a wrong guess types into
another project. Addressing is by cmux's workspace UUID, never its position:
`workspace:2` and the second tab are different things.

A **Codex** session has no cmux tab by design, so it is reached a different way:
the message goes to `codex queue` for that thread. Every guard above still
applies — the same password, the same throttle, the same loopback-or-tailnet rule,
the same line printed on this machine's screen.

### cmux only accepts control from processes it started

This one is worth knowing before you turn control on, because the symptom is
confusing: the browser shows every session perfectly and typing into one fails
with *"only processes started inside cmux can connect."*

cmux's socket runs in `access_mode: cmuxOnly`. Processes started inside a cmux
pane inherit a capability and may drive it; anything else may not — and **launchd
starts its jobs with almost no environment**, so the installed service is in the
second group. Reading sessions keeps working either way, because that comes from
files. Only typing is refused.

Two ways out, and guildhall supports both:

- **Run the server from a cmux pane.** A `tools/serve.mjs` watcher started in a
  terminal does this, which is why control can work there and not from the
  service.
- **Give cmux a socket password** — `cmux --help` under *Socket Auth* — and put
  it in `~/.config/guildhall/cmux-password`. It reaches cmux through the child's
  environment, never as an argument, because argv is readable by every process on
  the machine through `ps`.

Guildhall checks which of those applies and says so rather than passing cmux's
error along: the panel names the reason and the remedy, and each server records
its own verdict, since a panel asking on its own behalf would answer a different
question — the menu bar app is not started inside cmux either.
