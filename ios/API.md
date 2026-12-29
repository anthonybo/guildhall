# guildhall HTTP API — contract for the iOS client

Read from the server code at commit `c6ab0e1` (v0.15.0). Every claim cites `file:line` so
it can be checked; when the code moves, re-check the citation rather than trusting this
file. Where something could not be confirmed without driving cmux or the control password,
it says **unverified**.

The server is plain HTTP on the Mac (default port 4319, `src/port.ts:41`), reached over the
tailnet. All JSON bodies are UTF-8; every JSON reply carries `cache-control: no-store`
(`src/serve/http.ts:108-110`).

---

## 0. Two secrets, two gates

| | View passcode | Control password |
|---|---|---|
| What | 4 digits | passphrase, 8+ chars, scrypt-hashed on the Mac (`src/controlauth.ts:57,82-102`) |
| Grants | the session list and the live feed | the screen, history, and every action |
| Sent as | exchanged once for a session id, then `Authorization: Bearer <sid>` or cookie `gh_sid` | header `x-guildhall-control: <password>` on **every** request |
| Throttle | per IP: 5 free tries, then 15 s doubling to 30 min (`src/auth.ts:195-222`) | same, plus forgiven after 15 min with no tries (`src/controlauth.ts:177-216`) |

### 0.1 Getting a view session

```
POST /auth
Content-Type: application/x-www-form-urlencoded

code=1234
```

- Success: `303 See Other`, `Location: /`, `Set-Cookie: gh_sid=<sid>; Path=/; HttpOnly;
  SameSite=Lax; Max-Age=31536000` (`src/serve.ts:220-227`). **Turn off redirect following**
  for this request (URLSession delegate), read `gh_sid` out of `Set-Cookie`, store it in the
  Keychain. The sid is `<nonce>.<hmac>`, never the passcode (`src/auth.ts:126-129`).
- Wrong code: `401` **HTML** (`src/serve.ts:216-218`). Locked: `429` HTML; the wait is only
  in the HTML, so say "wait" and do not retry automatically (`src/serve.ts:212-213`).
- Then send `Authorization: Bearer <sid>` on every request — checked before the cookie
  (`src/serve/http.ts:73-78`).
- The sid never expires; it dies only when the passcode is changed on the Mac, which rotates
  the signing key (`src/auth.ts:77-88,141-146`). Server restarts keep it (`src/auth.ts:98-109`).

### 0.2 Which gate each route is behind

The router checks in this order (`src/serve.ts:204-311`):

1. `POST /auth` (above).
2. **POST action routes** — `/api/send`, `/api/spawn`, `/api/upload`, `/api/click`,
   `/api/key`, `/api/fit`, `/api/look` (`src/serve.ts:47-55`). These are dispatched **before**
   the view-session check, so they need only the control password. Send the Bearer anyway.
3. Any other non-GET/HEAD: `405`, `Allow` header lists the POST routes, body `read-only`
   (`src/serve.ts:234-240`).
4. **View check** for everything else. No/invalid sid: `401` **HTML** login page
   (`src/serve.ts:242-245`).
5. View-only routes: `/api/usage`, `/api/sessions`, `/api/press`, `/api/stream`.
6. **Control reads** — `/api/screen`, `/api/transcript`, `/api/image`,
   `/api/history-image`, `/api/commands`, `/api/projects`, `/api/closed`
   (`src/serve.ts:59-67,287-288`). These need the view sid **and** the control password.

**A 401 on a control read can mean either secret.** Tell them apart by content type:
`text/html` = view session invalid (re-enter passcode); JSON
`{"error":"wrong control password"}` = control password wrong.

### 0.3 The control gate, in order

Every control route runs the same guards in this order (e.g. `src/serve/control.ts:59-69`,
`src/serve/reads.ts:30-37`). All replies JSON `{"error": string}`:

| Status | `error` | Meaning |
|---|---|---|
| 403 | `control is off` | the Mac has not enabled control; a setting, not a credential problem (`src/serve/http.ts:24-27`) |
| 403 | `control is loopback or tailnet only` | caller's IP is not 127.0.0.1/::1 or 100.64.0.0/10 (`src/controlauth.ts:233-240`). A LAN address is always refused |
| 503 | `<why>. <fix>` | the server cannot drive cmux at all (`src/serve/http.ts:65-70`). Not checked on `/api/send` for a pane-less Codex session, `/api/upload`, `/api/transcript`, `/api/image`, `/api/history-image`, `/api/commands` |
| 429 | `too many wrong tries, wait Ns` | control lockout (`src/serve/control.ts:67-68`) |
| 401 | `wrong control password` | header missing or wrong; **this counts as a failed try** (`src/controlauth.ts:198-217`) |

`/api/projects` and `/api/closed` used to skip the 429 check and answer **401** while
locked; they check it like the others now (`src/serve/reads.ts` `projectsRoute`, `closedRoute`).

**Critical: stop on the first 401/403/429.** Every request with a wrong password burns a
try. The browser once kept polling the screen with a stale password every 2 s and locked
the phone out for 30 minutes at a time; it now stops all polling until the user re-enters
the password (`web/termpass.ts:9-24`). Do the same: one refusal ends every timer that sends
the header.

Each control request runs scrypt (~50 ms, `src/controlauth.ts:59-61`); that is the cost of
the 2 s screen poll and is accepted.

Every action is announced on the Mac's own screen (`src/serve/control.ts:147-149`).

Any route can answer `500 {"error":"failed"}` if a handler throws (`src/serve.ts:190-201`).

---

# Phase 1

## 1. `GET /api/sessions` — view

One snapshot (`src/serve.ts:107-115,263-266`):

```ts
{
  sessions: Session[]
  at: number            // server time, ms since epoch
  version: string       // "0.15.0 · c6ab0e1" — number, " · ", commit
  update: string | null // a newer version is available, else null (src/update.ts:33-36)
  client: string        // fingerprint of the web bundle; the browser reloads when it changes. iOS: ignore
}
```

The same object is the payload of every stream message. `node dist/main.mjs --sessions`
prints exactly this (`src/serve.ts:95-107`); the example below is from it, with names and
ids replaced.

### Session (`src/data/types.ts:15-106`)

| Field | Type | Meaning |
|---|---|---|
| `id` | string | Claude Code session UUID (Codex: thread UUID). The key for every route |
| `pid` | number | process id |
| `name` | string | registry name, or `proj` (`src/data.ts:147`) |
| `proj` | string | short project name (`src/data.ts:138`) |
| `away?` | string | project it is working in, when not yet renamed to it (`types.ts:20-27`) |
| `distinct?` | string | discriminator, present only when two live sessions share a name (`types.ts:28-37`) |
| `cwd` | string | absolute working directory |
| `state` | State | see below |
| `waitingFor?` | string | why it is blocked, e.g. `"answer a question"`, `"a prompt before it can start"` (`src/data.ts:153,242`) |
| `stale` | number | ms since the registry last wrote about it. Ages on the feed may be up to 30 s old (§2) |
| `title` | string | what the session is about (AI title, else name) (`src/data.ts:155`) |
| `doing` | string | one line: what it is doing now |
| `short` | string | a few words of the same; may be `""` |
| `last` | string | first sentence of the last thing it said |
| `ctxUsed`, `ctxLimit` | number | context tokens used / 200000 or 1000000 (`src/data.ts:159-161`) |
| `host?` | string | the terminal host the tab is in (`"cmux"`), present whenever `tab` is. Server routing; a client ignores it (`src/data/types.ts:50-52`) |
| `tab?` | number | cmux tab number |
| `workspace?` | string | cmux workspace UUID. **Absent = no terminal**: screen/key/click/fit answer 404 (`types.ts:54-56`) |
| `surface?` | string | the session's own pane UUID |
| `panes?` | `{surface, title}[]` | every pane in the tab **including the session's own**, only when there are 2+ (`src/terminal/index.ts:95-102`) |
| `deferred?` | string | a send will be queued behind a background job; echoed back as `note` on send (`types.ts:63-77`, `src/data.ts:320`) |
| `unread` | boolean | cmux shows the tab unread. **Missing on "waiting to start" rows without a seat field** — treat as optional (`src/data.ts:233-256`) |
| `palette`, `hueShift` | number | character look (office view only) |
| `toolKind` | `'edit'\|'read'\|'run'\|'search'\|'agent'\|'think'` | class of current tool |
| `turns`, `level`, `xp` | number | work counters |
| `agents?` | string | subagents in words, e.g. `"2 running now · 9 dispatched in all"` (`src/data.ts:79-84`) |
| `team?` | `{name, members: {name, color?, type?, active, pane?, pid?}[]}` | agent team it leads (`src/data/teams.ts:38-50`) |
| `agent?` | `'codex'` | absent for Claude Code. Must be optional in the model (`types.ts:97-105`) |

UUIDs from cmux are upper-case here; compare them case-insensitively (`web/app.ts:330`).

### `state` (`src/data/types.ts:3-13`, derived in `src/data/state.ts:25-44`)

Sorted by urgency, `RANK` 0 to 6:

| state | Whose move | Derived from |
|---|---|---|
| `error` | yours | the transcript shows an API error or failed stop |
| `needs` | yours | registry says `waiting`, or a question was asked and it is not busy; also every "waiting to start" row |
| `working` | Claude's | registry `busy`, and it or the transcript wrote within 45 min (`src/data/score.ts:57`) |
| `shell` | Claude's | running a shell command, same 45-min rule |
| `review` | yours | finished, tab unread, finished < 2 h ago |
| `done` | nobody | finished < 30 min ago (`src/data/score.ts:59`) |
| `parked` | nobody | idle longer than that |

For notifications: "finished a turn" is a transition into `review`/`done`; "needs you" is a
transition into `needs`/`error`.

**"Waiting to start" rows** (`src/data.ts:212-258`): a `claude` process in a cmux tab that
has not registered yet, usually stuck on the folder-trust prompt. `state: "needs"`,
`waitingFor: "a prompt before it can start"`, `short: "waiting to start"`, `stale: 0`.
Open its terminal and answer with `down` / `enter`.

### Example (trimmed, anonymized)

```json
{
  "sessions": [
    {
      "id": "00000000-0000-4000-8000-000000000001", "pid": 12345,
      "name": "example-project-80", "proj": "example-project",
      "cwd": "/Users/you/projects/example-project",
      "state": "parked", "stale": 230983983,
      "title": "Plan the site redesign",
      "doing": "The site preview is down again.", "short": "",
      "last": "The site preview is down again.",
      "ctxUsed": 104993, "ctxLimit": 200000,
      "tab": 7, "workspace": "0E95D790-0000-4000-8000-000000000001", "unread": false,
      "surface": "2A03F0DE-0000-4000-8000-000000000001",
      "panes": [
        { "surface": "2A03F0DE-0000-4000-8000-000000000001", "title": "Plan the site redesign" },
        { "surface": "02C53F18-0000-4000-8000-000000000002", "title": "~/projects/example-project" }
      ],
      "toolKind": "run", "turns": 1190, "agents": "145 dispatched",
      "level": 47, "xp": 35619, "palette": 3, "hueShift": 0
    }
  ],
  "at": 1795724065252,
  "version": "0.15.0 · c6ab0e1",
  "update": null,
  "client": "177224:1795722307444;46036:1793116438404;12113:1793116283810;",
  "grantsWaiting": 0
}
```

`grantsWaiting` (optional): how many computers are waiting for a control approval — see
§9.3. Absent when control is off and from a `--demo` server.

## 2. `GET /api/stream` — view, Server-Sent Events

`src/serve.ts:290-308`, push logic `src/serve.ts:127-170`.

- Headers: `content-type: text/event-stream`, `cache-control: no-cache, no-transform`.
- **No event names, no `id:`, no `retry:`.** Every message is a default `message` event:
  `data: <one line of JSON, the /api/sessions object>\n\n`.
- First message immediately on connect (`src/serve.ts:298`).
- After that the server checks every 2 s and pushes only when something other than `at` and
  `stale` changed, **or** 30 s have passed since the last push (`src/serve.ts:163-168`). So
  an idle office sends ~2 messages a minute; `stale` on screen can lag up to 30 s — add local
  elapsed time if you show ages.
- Heartbeat: a comment line `: ping\n\n` every 25 s (`src/serve.ts:300-302`). Ignore it; use
  it as liveness. No data and no ping for ~60 s means the connection is dead.
- Unauthenticated: `401` HTML, never an event stream.

**Reconnect, as the browser does it** (`web/app.ts:224-297`): on error, close, and after a
delay (1 s, doubling, max 30 s) probe `GET /api/sessions`. A `401` means signed out — go
to passcode entry; any other reply means the Mac is awake — reopen the stream and reset the
delay to 1 s; a network failure keeps the last data on screen, marked stale, and retries.
On return to foreground, probe at once if not live (`web/app.ts:371-375`). Show the age of
the data on its own 1 s timer, not driven by the feed (`web/app.ts:206-221,384`).

## 3. `GET /api/screen?id=<sessionId>[&pane=<surfaceId>]` — view + control

What the terminal shows right now, as a styled grid (`src/serve/reads.ts:30-80`).

| Param | |
|---|---|
| `id` | session id; must have a `workspace` or `404 {"error":"no such session, or it is not in a cmux tab"}` |
| `pane` | optional: another pane of the same tab, one of `panes[].surface`. Unknown: `404 {"error":"no such pane in this tab"}`. View only — keys and sends always go to the session's own pane |

**There is no `lines` or scrollback parameter.** The reply is the visible screen only.
Claude Code draws on the alternate screen, which keeps no scrollback (`src/serve/reads.ts:85-89`);
older conversation comes from `/api/transcript`.

**Caching:** the reply has an `ETag` covering only what is drawn (`src/serve/reads.ts:225-251`).
Send it back as `If-None-Match`; unchanged → `304` with no body (`reads.ts:66-70`). Forget
the tag when switching session or pane, and after an error (`web/termpoll.ts:71-91`).
**Send `Accept-Encoding: gzip`** (URLSession does by default): ~51 KB → ~4 KB (`reads.ts:71-77`).

Other errors: `400 {"error": <cmux's words>}` when the read fails (`reads.ts:50`), plus the
control-gate table.

### Grid format

The body is cmux's `terminal.replay` reply passed through unchanged (`src/terminal/cmux/rpc.ts:100-102`,
`reads.ts:40-42`). The client reads only `render_grid` (`web/termpoll.ts:92`):

```ts
type Grid = {
  rows: number              // terminal height in cells
  columns: number           // terminal width in cells
  styles: Style[]           // style table, looked up by id
  row_spans: Span[]         // runs of text, NOT in guaranteed order
  terminal_foreground?: string   // default fg
  terminal_background?: string   // default bg
}
type Style = {
  id: number
  foreground?: string; background?: string     // absent = terminal default
  bold?: boolean; faint?: boolean; italic?: boolean
  underline?: boolean; strikethrough?: boolean
  inverse?: boolean; invisible?: boolean
}
type Span = { row: number; column: number; style_id: number; text: string }  // row/column 0-based
```

(`web/cell.ts:8-10`.) cmux also sends other fields, which must be ignored:
`render_revision` and `terminal_theme_revision` change on every read
(`src/serve/reads.ts:228-233`), `foreground_source`/`background_source` on styles
(`web/reflow.ts:20`). Decode leniently.

How to draw it (`web/grid.ts:250-258,386-440`, `web/cell.ts:41-57`):

- Group spans by `row`, sort each row by `column`. Pad a gap between `column`s with spaces;
  a row with no spans is blank. Advance by **characters**, not UTF-16 units (`[...text].length`).
- Colors: `fg = inverse ? (bg ?? terminal_background) : fg`, and the reverse for bg. Do not
  paint a background equal to `terminal_background`. `faint` = 70% opacity; `invisible` =
  hidden. Colors are CSS color strings; the test fixture uses `#fff`/`#000`
  (`src/serve.control.test.ts:191`). Real values are **unverified** here (no live read was
  made); expect `#rrggbb` and parse `#rgb` too.
- **There is no cursor field.** The cursor, and a selected list row, appear as `inverse`
  cells.
- **Images:** a run of `U+10EEEE` characters (kitty placeholder) marks a picture
  (`web/picture.ts:1-11`). Consecutive rows of them are one picture; the file name printed on
  the line above (or two above) names it, and `GET /api/image` fetches it
  (`web/picture.ts:29-70`). Draw a placeholder box if you skip this.
- URLs in text are made tappable by the browser (`web/cell.ts:20-39`).

Example (shape from the types and the test fixture; values illustrative, not a live capture):

```json
{
  "render_grid": {
    "rows": 3, "columns": 40,
    "terminal_foreground": "#e6e6e6", "terminal_background": "#1c1c1c",
    "styles": [ { "id": 0 }, { "id": 1, "foreground": "#d77757", "bold": true }, { "id": 2, "inverse": true } ],
    "row_spans": [
      { "row": 0, "column": 0, "style_id": 1, "text": "⏺" },
      { "row": 0, "column": 2, "style_id": 0, "text": "Done. The tests pass." },
      { "row": 2, "column": 0, "style_id": 0, "text": "❯ " },
      { "row": 2, "column": 2, "style_id": 2, "text": " " }
    ],
    "render_revision": 7, "terminal_theme_revision": 1204
  }
}
```

### Polling, as the browser does it (`web/termpoll.ts`, `web/terminal.ts:160-165`)

- Every **2 s** while the terminal is open (`web/terminal.ts:165`), with `If-None-Match`.
- **Never overlap reads.** If one is in flight, set "again" and run one more when it lands
  (`web/termpoll.ts:48-64`). Overlapping reads once starved the send (`web/termstate.ts:87-102`).
- Skip a poll while a send is in flight (`web/termpoll.ts:49`).
- Drop a reply whose pane no longer matches what is being viewed (`web/termpoll.ts:71-74`).
- Redraw only when `row_spans` changed, so a text selection survives (`web/termpoll.ts:93-102`).
- After a key press: wait 120 ms, wait for any in-flight poll, then poll (`web/termpoll.ts:35-45`).
- Request deadline 20 s (`web/termstate.ts:227-243`).

## 4. `POST /api/key` — control

```json
{ "id": "<sessionId>", "key": "down" }
```

Pressed into the session's own pane (`src/serve/control.ts:338-359`). Case-insensitive
(`src/control.ts:247`). The complete list — anything else is
`400 {"error":"not an answerable key: …"}` (`src/control.ts:214-250`):

| key | What | Browser button |
|---|---|---|
| `up`, `down` | move the caret in a list prompt | ▲ ▼ |
| `enter` | choose / confirm | ⏎ |
| `escape` | cancel the prompt | esc |
| `ctrl+enter` | send a queued message now, interrupting the turn | ⌃⏎ now |
| `shift+tab` | cycle permission mode: manual, accept edits, plan, auto | ⇧⇥ mode |
| `ctrl+b` | move a running shell command to the background | ⌃B bg |
| `ctrl+o` | toggle the detailed transcript | ⌃O log |

(`web/termform.ts:196-239`.) No letters, no `ctrl+c`/`ctrl+d` (`src/control.ts:235-236`).
All of them are "remote" — every route here is remote by definition; there is no separate
local-only set.

Replies: `200 {"ok":true}`; `400 {"error"}`; `404` no workspace; plus the gate table.

In the browser, ⏎ with text in the compose box sends the text instead
(`web/termform.ts:207-220`), and "⌃⏎ now" with text sends it then presses `ctrl+enter`
(`web/termform.ts:248-254,326`).

**`GET /api/press` is not a key press.** It is the commits/deploys feed (view gate;
`?deploys=1` adds the slow part, ~17 s) returning `PressSnapshot`
(`src/serve.ts:268-285`, `src/data/types.ts:136-197`). Phase 3 at most.

## 5. `POST /api/send` — control

```json
{ "id": "<sessionId>", "text": "one line of text", "key": "<idempotency key>" }
```

`src/serve/control.ts:59-158`.

| Field | |
|---|---|
| `id` | session id |
| `text` | **one line**: a `\r` or `\n` is refused (`src/ask.ts:24`). Trimmed; empty refused. Max 20 000 chars (`src/ask.ts:28,58`); Codex queue path max 4 000 and no control characters (`src/control.ts:290-313`) |
| `key` | optional, 8–128 chars. Generate once per composed message (browser: 16 random bytes, hex; `web/termstate.ts:211-223`) and **reuse it for every retry of that message**. Cleared only after a confirmed success (`web/termform.ts:281,320`) |

**Idempotency** (`src/serve/control.ts:78-108`, `src/once.ts:37-42`): for 2 min the server
remembers each key. A retry of a finished send gets the **byte-identical** original reply;
a retry while it is still running gets `202 {"ok":true,"note":"already sending that message"}`.
A refusal before anything was typed (404) releases the key. A timeout or network error is
**not** evidence the message failed — retry with the same key, never a new one
(`web/termform.ts:310-318`).

Replies:

| Status | Body |
|---|---|
| 200 | `{"ok":true}`, or `{"ok":true,"note":"queued — …"}` when `deferred` is set. Show the note |
| 202 | `{"ok":true,"note":"already sending that message"}` |
| 400 | `{"error":"bad json"}`, or the reason it did not go in (e.g. `send one line at a time`, `too long — …`, `the message did not arrive — check the session at the machine before sending it again`, `the message is in the session but would not submit — check it at the machine`) (`src/ask.ts:17-57,200-205`) |
| 404 | `no such session` / `no such session, or it is not in a cmux tab` |
| 503, 401, 403, 429 | gate table |

**How long it takes.** The text is typed in 512-char pieces 20 ms apart, then the server
reads the screen and presses Enter until it sees the text leave the input box
(`src/ask.ts:78-105,145-206`). Claude pane: waits 250+400+700+1000+1500 ms, up to 3 Enters,
so usually well under 5 s. **Codex pane:** the schedule switches to 250…5500 ms (~18.5 s of
waits) and up to 6 Enters, because Codex ignores Enter for seconds after a long paste —
measured 21.4 s for 2 900 chars (`src/ask.ts:160-178`, `web/termform.ts:301-303`). **Use a
35 s timeout**, as the browser does. Each cmux call itself has a 5 s timeout
(`src/terminal/cmux/rpc.ts:21`).

A Codex session **with no `workspace`** goes through `codex queue` instead of typing — still
this route, same gates, no cmux check (`src/serve/control.ts:141-146`).

Do not poll the screen while a send is in flight; poll once after it returns
(`web/termpoll.ts:49`, `web/termform.ts:342`).

## 6. `POST /api/click` — control

```json
{ "id": "<sessionId>", "pane": "<surfaceId>", "row": 4, "col": 10 }
```

A left click at a 0-based cell of **another** pane in the session's tab — e.g. a backlog TUI
beside the chat (`src/serve/control.ts:270-299`). The session's own pane is refused:
`404 {"error":"no such pane beside this session"}`. `row`/`col` integers 0…999 else
`400 {"error":"not a cell"}` (`src/terminal/cmux/index.ts:100-103`). Programs that did not ask for
mouse input receive nothing. The browser repaints 250 ms later (`web/terminal.ts:104-111`).

## 7. `POST /api/fit` — control

```json
{ "id": "<sessionId>", "on": true, "cols": 120, "rows": 40 }
{ "id": "<sessionId>", "on": false }
```

Resizes the session's real terminal to `cols`×`rows` for **everyone**, including its pane
on the Mac, which shows it cut off meanwhile (`src/serve/control.ts:309-336`, `src/terminal/cmux/fit.ts`).
Each must be an integer, 20…1000 cols and 20…500 rows, else `400 {"error":"not a terminal size"}`
(`src/terminal/cmux/fit.ts:60-67`). `404` if the session has no `workspace` or `surface`.

- **It is a lease.** The server lets go automatically if not renewed within 30 s
  (`src/terminal/cmux/fit.ts:33,118-120`, swept every 10 s, `src/serve.ts:176`). The browser re-sends
  `on:true` every 10 s while visible (`web/termfit.ts:17-18,60-66`), sends `on:false` when
  hidden, closed or switched away, and re-sends on resize, debounced 300 ms
  (`web/termfit.ts:89-113`).
- **The browser offers it only on a desktop, never on a phone** (`web/termfit.ts:74-78`); on
  a phone it reflows the grid locally instead. Its size: cell width measured from 15 px
  monospace, `cols = floor((width − 24) / cellWidth)`, `rows = floor(height / (15 × 1.25))`
  (`web/termfit.ts:15-34`). An iOS client can skip `/api/fit` in phase 1.

## 8. `POST /api/look` — control

```json
{ "id": "<sessionId>" }
```

A different character for one session: the server picks, at random, one of its 36 looks
(six sprite sheets at six hues) that no other live session is wearing, and keeps it for the
session's life in `looks.json` beside the config, shared by every guildhall process
(`src/serve/control.ts` `lookRoute`, `src/data/looks.ts`). Needs no cmux, so it works for
a session whose terminal cannot be read.

- `200 {"ok":true,"palette":4,"hueShift":110}` — the new look. Every client draws
  `palette`/`hueShift` from the feed, so it appears everywhere on the next push (~2 s); the
  reply is only so the client that asked can show it first.
- `404 {"error":"no such session"}` — not a live session (it ended, or it is a
  `starting-…` row, which wears no look of its own yet).
- `400 {"error":"bad json"}`; `401`/`403`/`429` from the control gate as in §0.3.
- **Never retry it**, even after a timeout: each request is a new random look. The iOS
  client sends one per press (`ios/Guildhall/Net/LookAPI.swift`), as the browser does
  (`web/look.ts`).

## 9. Control grants — another computer asks, the owner approves (`src/grants.ts`, `src/serve/grants.ts`)

Another computer (the owner's Mac, where an agent works) asks this machine for control
**without** the control password; the owner approves it here with a duration. The grant is
a token bound to the asking computer's address, kept in memory only (a server restart
revokes every grant), and stored here only as its sha256.

**The phone uses the four owner routes (9.3-9.6)**, all behind the full control gate of
§0.3 exactly like `/api/look`: view sid (for `GET /api/grants`; the POSTs, like every
action route, are dispatched before the view check) **and** `x-guildhall-control`. Same
order, same lockout accounting. One addition: a request that carries `x-guildhall-grant`
is refused `403 {"error":"a grant cannot manage grants; use the control password"}` — a
grant can never list, approve, deny or revoke grants. The phone never sends that header.

Durations are minutes and are **rounded down** to one of `15`, `60`, `480`; anything
unusable is `60`.

### 9.1 `POST /api/grant/request` — no credential (the asking computer)

`{"label"?: string, "minutes"?: number}` → `200 {"id": "<32 hex>", "code": "4821", "minutes": 60}`.
Only from loopback or the tailnet; `403 control is off`, `403 control is loopback or
tailnet only`, `429 too many requests, wait a minute` (5/min per address), `429 too many
requests waiting` (16 at once), `400 bad json`. A new request from the same address
replaces its earlier pending one. `label` is cleaned to 40 letters/digits/simple
punctuation, with any run of four or more digits removed so it cannot pass for a code, and
is a **claim**: show the code first and the label last, as "says it is …"; `from` is the fact.

Refused `403` unless it comes from a program rather than a web page: no `Origin` header,
`content-type: application/json`, and a `Host` naming this machine (loopback, its Tailscale
IP, its host name or MagicDNS name). The poll in 9.2 makes the same Origin and Host checks.
This stops a page in the owner's browser, or a DNS-rebinding page, from asking as
`127.0.0.1`.

Announced on this machine's screen (logged, when the headless service holds the port), and
by up to **two** ntfy notifications, each sent only where notifications are set up:

- **From the computer being asked** (its own `notify` settings): title `A computer asks to
  control this one`, message `code 4821 — <from> · says it is "<label>"`, priority 4, tag
  `key`, `click: guildhall://grants?computer=<its host name>:<its port>` — the host name's
  first label, lowercased (its MagicDNS name unless renamed in the Tailscale admin console).
  A host name that is not a valid DNS label falls back to the bare `guildhall://grants`.
- **From the asking computer** (`guildhall --on <host> request`, its own `notify` settings —
  usually the Mac the phone already listens to, which is the point: the computer being asked
  often has none): title `<host> — a computer asks for control`, message
  `code 4821 · <asking computer's host name> asks for 60 min`, priority 4, tag `key`,
  `click: guildhall://grants?computer=<host>:<port>`, where `<host>:<port>` is the target as
  the command line resolved it. With no notify settings it prints that the phone was not
  notified and that approval is in the target's browser or the app.

**The link form, exactly:** `guildhall://grants?computer=<host>:<port>` — host lowercased,
the port always written out (`4319` included), percent-encoded as needed (host names are
`[a-z0-9.-]`, so in practice nothing is). The app opens its Control requests screen for the
computer that matches `<host>:<port>`; bare `guildhall://grants` (or a computer it does not
know) opens the screen without choosing one. No id in the link: it fetches 9.3.

**The link is only a pointer.** Anyone who can post to the ntfy topic can send one. The app
must never treat the code in a notification as the code to compare: approval runs against
that computer's own `GET /api/grants` with that computer's control password, and the code
shown for approval comes from that list.

### 9.2 `GET /api/grant/request?id=<id>` — no credential (the asking computer)

Answered only to the address that made the request; anyone else gets `404`.
`{"state":"pending","code":"4821"}` · `{"state":"denied"}` · `{"state":"expired"}` ·
`{"state":"approved","token":"<43 chars base64url>","expires":<ms epoch>}` — the token is
returned **once**, then the request is gone (`404`). Requests wait 15 minutes.

### 9.3 `GET /api/grants` — view + control (phone)

```json
{
  "pending": [{ "id": "…", "from": "<tailnet ip>", "label": "mac-mini", "code": "4821", "minutes": 60, "ageMs": 12000 }],
  "active":  [{ "id": "…", "from": "<tailnet ip>", "label": "mac-mini", "expires": 1797267465609 }]
}
```

Never a token or a hash. `from` is the IP as this machine saw it (IPv4-mapped prefix
removed).

**`grantsWaiting` in `/api/sessions` and `/api/stream`.** A client with only the view sid
cannot read this route, so the session payload carries `"grantsWaiting": <n>` — how many
requests are pending, and nothing else (no id, code, label or address). Present only while
control is on, and never from a `--demo` server; absent means "not known", not zero. The
browser uses it to show "N computers asking for control — enter the control password to
review" before it holds the password; the app can do the same, then fetch this route. An `active` entry may be one approved but not yet collected by the requester.
Poll it modestly (the browser: every 5 s while visible) and **stop on the first
401/403/429** as in §0.3. Show the `code` large: the owner approves only if it matches what
the asking computer printed.

### 9.4 `POST /api/grant/approve` — control (phone)

`{"id": "<pending id>", "minutes": 15|60|480}` → `200 {"ok":true,"expires":<ms epoch>}`.
`minutes` omitted = **60**, never what was asked for: the asking side does not choose how
long it is trusted. Preselect at most an hour in the UI, as the browser does. `404 {"error":"no such request"}` (gone, expired,
already answered); `429 {"error":"too many grants at once, revoke one"}` (16 active);
`400 bad json`.

### 9.5 `POST /api/grant/deny` — control (phone)

`{"id": "<pending id>"}` → `200 {"ok":true}`; `404 {"error":"no such request"}`.

### 9.6 `POST /api/grant/revoke` — control (phone)

`{"id": "<active id>"}` → `200 {"ok":true}`; `404 {"error":"no such grant"}`. Takes effect on
the grant's next request.

### 9.7 Using a grant (the asking computer)

Header `x-guildhall-grant: <token>` instead of both the view sid and
`x-guildhall-control`, on every read and action route in §0.2 (not on 9.3-9.6). Valid only
while unexpired, not revoked, and **from the address it was given to**. What a grant does
is announced on this machine's screen as `grant <label>` instead of `remote`.

- A bad, expired, revoked or replayed token counts as a wrong control password toward the
  lockout, **per address**. A requester that keeps using a revoked grant locks its own
  address out of control for a while, the password included.
- Every grant and request ends when the control password changes, when control is switched
  off (switching it back on revives none), and when the server restarts.
- The grant is bound to an address, not a program: **any process on the requester machine**
  that can read its stored grant (`~/.config/guildhall/grants/<host>_<port>.json`, mode 600)
  can use it. That is by design; approve only computers whose every process you would let type.

---

# Phases 2 and 3

All are control-gated (view sid + control password) unless noted.

### `GET /api/transcript?id=<id>[&before=<n>|&after=<n>|&mine=1]` (`src/serve/reads.ts:95-127`)

- No cursor: newest page. `before=<cursor>`: the page before it. Integer or `400 bad cursor`.
- Page (`src/data/history.ts:70-82`): `{ entries: Entry[], cursor: number | null, size: number, end?: number }`
  — `cursor` null at the start of the file; `end` on the newest page.
- `after=<end>`: what was written since → `{ entries, end }` or `{ reset: true }` (reload the
  newest page) (`src/data/history.ts:110`). The browser polls this every 3 s while the
  history is open (`web/transcript.ts:433`).
- `mine=1`: `{ items: { at: string, text: string, line: number, queued?: true }[] }`
  (`src/data/mine.ts:18-26`).
- Entry (`src/data/history.ts:24-68`): `{ at: string, role: 'user'|'assistant',
  kind: 'text'|'thinking'|'tool'|'result'|'image', text: string, image?: string, line?: number,
  queued?: true, tool?: string, id?: string, for?: string, error?: true, before?: string, after?: string }`.
  A result's `for` matches its call's `id`; `before`/`after` carry an edit's old and new text.
- `404 no such session` / `no transcript on disk for that session`.

### `GET /api/history-image?id=<id>&ref=<entry.image>` (`src/serve/reads.ts:160-172`)

Raw image bytes, `content-type` from the image. `ref` is `<offset>:<n>`
(`src/data/history.ts:311-313`). `404 no image there`.

### `GET /api/image?id=<id>&name=<file name>` (`src/serve/reads.ts:136-154`)

A picture the terminal is drawing, by the file name printed above it (§3). Raw bytes.
`404 no image by that name in this session` / `the image is gone`. Fetch once per name and
cache; the browser keeps 24 (`web/termimages.ts:1-50`).

### `POST /api/upload` (`src/serve/control.ts:250-268`)

Body: **raw image bytes** (not JSON, not multipart). Type is sniffed from the bytes: PNG,
JPEG, GIF or WebP only (`src/upload.ts:33-45,64-66`) — no other file types. Max 10 MB, else
`413` (`src/upload.ts:23`). Reply `{ ok: true, path: string }`: an absolute path on the Mac,
kept 7 days (`src/upload.ts:27`). Insert that path into the message text and send it with
`/api/send`; Claude reads the file (`web/attach.ts:53-63,110-111`). No 503 check here.

### `GET /api/closed` (`src/serve/reads.ts:216-223`)

`{ closed: { id: string, cwd: string, proj: string, at: number, title: string, tab?: number }[] }`
(`src/data/closed.ts:27-39`), at most 12 (`closed.ts:197`). `tab` set when it will reopen in
the tab it left behind.

### `GET /api/projects` (`src/serve/reads.ts:197-206`)

`{ projects: { dir: string, label: string, live: boolean }[] }` (`src/data/projects.ts:33`) —
the only directories `/api/spawn` accepts.

### `POST /api/spawn` (`src/serve/control.ts:160-232`)

| Body | Does |
|---|---|
| `{ "dir": "<projects[].dir>" }` | new empty session there (no prompt is passed) |
| `{ "dir": "<closed[].cwd>", "resume": "<closed[].id>" }` | reopen a closed session; `resume` must be a UUID (`src/control.ts:89`) |
| `{ "create": "<name>" }` | make a new project folder, then start there. Name `^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$` (`src/data/projects.ts:88-99`) |

- `dir` must be one the server offered, else `400 {"error":"not a directory this machine offered"}`
  (`src/control.ts:84`).
- `409 {"error":"that session is already open, or opening"}` for `resume` when that
  conversation is live, starting, or was reopened by this server in the last 2 min
  (`src/serve/control.ts:208-209,234-248`). Not an error to retry: refresh the list.
- `200 { ok: true, workspace: string, surface?: string, dir: string }`. It may reuse an
  existing idle tab (then `surface` is set) or open a new one (`control.ts:212-231`).
- Use a 30 s timeout (`web/newsession.ts:358-394`).

**Waiting for the new session** (`web/app.ts:315-343,159-187`): the reply comes when the tab
exists, but the session only appears on a later feed message — `claude` takes 25–30 s to
register. On each stream message, look for a session whose `workspace` equals the returned
one (case-insensitive) and, if `surface` was returned, whose `surface` matches; fall back to
`cwd == dir` with a `workspace` for an old server. Take the one with the smallest `stale`.
Open its terminal when found. Give up after **75 s** and tell the user to check the tab. A
session stuck on the trust prompt shows up within that window as a "waiting to start" row
(§1), so it is found, not timed out.

### `GET /api/commands[?id=<id>]` (`src/serve/reads.ts:185-195`)

`{ commands: { name: string, description: string, scope: 'skill'|'user'|'project'|'plugin'|'built-in' }[] }`
(`src/data/commands.ts:21-27`). `name` has no slash. With `id`, includes that project's own
commands. The browser fetches it once per terminal open (`web/slashmenu.ts:134`).

### `GET /api/usage` — view only (`src/serve.ts:247-261`)

`{ limits: { kind: string, model?: string, percent?: number, resetsAt?: string }[], at: number,
cost?: number, claudeCost?: number, codexCost?: number, costAt?: number, codexCostAt?: number,
error?: string }` (`src/data/usage.ts:29-71`). Before the first fetch: `{limits: [], at: 0}` —
render as absent, not zero. Cached; refreshes behind the request (quota every 5 min,
`usage.ts:80`). Polling every few minutes is plenty.

---

## Desktop (B-07, B-34)

All behind the control gate exactly as `/api/screen` is (`src/serve/desktop.ts` `refused`).
Windows only for now: another computer answers **503** `{"error": "not on this computer yet: …"}`,
which `GuildhallAPI.control` raises as `cmuxUnavailable(reason)` — show the reason. The
computer starts its capture helper on the first request and stops it 10 s after the last.

### `GET /api/desktop/screens`

`{ screens: { i, x, y, w, h, primary }[] }`. Windows' order; the main screen is not always 0.

### `GET /api/desktop/frame?screen=<i|-1>&w=<px>[&crop=<x,y,w,h>]` (`If-None-Match`)

`image/jpeg` with an `ETag`, or **304** when the screen has not changed. `-1` is every screen
side by side; `w` is rounded up to a step of 160 (320–3840). **503** `{"error":"locked"}` while
the lock screen or an admin prompt is up — keep asking, it clears. Ask for the next picture
only when the last has arrived; the server allows one capture per screen per 300 ms however
many ask. The app waits 0.5 s (0.3 s full screen), doubling on each 304 up to 2 s.

`crop` (B-40) is a part of the screen in ten-thousandths of its width and height; `w` is then
the width of that part's picture, never more than its real pixels, and the answer carries
`x-desktop-crop`. A server from before it ignores `crop` and sends the whole screen without that
header. **400** when the part is empty or runs past the edge. Ask when a zoom or move settles.

### `GET /api/desktop/stream?screen=<i|-1>&w=<px>[&crop=<x,y,w,h>][&fps=<1-30>]` (B-50, B-51)

The same screen as a film: one answer that stays open and carries packet after packet, each
`length u32 · taken f64 (ms) · kind u8 · body`, big-endian. Kind **1** is a JPEG, **2** a sign of
life (nothing changed, sent about once a second), **3** says why there is no picture (`locked`), **4** that the
line does not carry this size: ask again for a smaller one.
Show each picture at the pace of its `taken` time, a moment later, not as it lands. The answer ends
after a minute at most; ask again. `crop` is as for a single picture. **404** from a server before
it: ask for single pictures. `src/desktop/film.ts` sends it; `web/film.ts` and `DesktopFilm.swift` play it.

### `GET /api/desktop/procs`

`{ procs: { pid, name, title: string|null, mb, cpu: number|null, locked: string|null }[] }`:
the programs in the computer owner's own session. `cpu` is a share of the whole machine since
the previous list (null on the first); `locked` is why the server will not end it.

### `POST /api/desktop/kill` `{ pid, name }`

**200** `{ok:true}`; **403** when protected; **409** `{"error": …}` when it had already exited,
the pid is now a different program, or Windows refused. Never retry: the person presses again.
Announced on the computer like a send.

### `GET /api/desktop/usage` (B-37; browser only so far)

`{ cpu, cores: number[], mem: {used, total}, disks: {name, used, total}[], load: number|null, uptime, model }`:
`cpu` and each of `cores` are percent busy (0-100) since the previous reading; sizes are bytes;
`load` is the 1-minute load average (null on Windows); `uptime` is seconds. Works on every
platform, with no helper. Readings under a second apart are shared; ask every 2 s while a
person is looking and not at all otherwise, as nothing is read between asks.

---

## Must not miss

Stop control traffic on the first 401/403/429 (§0.3). A 401 on a control read is either
secret — branch on content type (§0.2). Reuse the send `key` on retry; a timeout is not a
failure (§5). One line per message (§5). No scrollback, no cursor field (§3). Never overlap
screen polls; use ETag and gzip (§3). `GET /api/press` is pressroom, not keys (§4).

## Not determined here

- Real color string format and exact extra fields in a live `terminal.replay` reply — needs
  a screen read with the control password, which this pass did not do.
- Whether `/api/fit` is useful from a phone at all: the browser never sends it there.
