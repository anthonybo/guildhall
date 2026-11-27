# guildhall for iPhone — plan

A native SwiftUI app doing what the browser view does, with notifications when a session
finishes or needs you. It talks to the same guildhall server the browser does, over the
tailnet, behind the same passcode and control password. Nothing the browser can do is
taken away; the app is another client, not a replacement.

## Decisions, and why

- **Notifications go through a self-hosted ntfy server, not Apple's push service.** The
  Apple ID that signs this app is a free one, and free accounts cannot use APNs at all.
  guildhall posts each event to ntfy running on the Mac; the free ntfy iOS app shows it;
  tapping it opens this app on the session (`guildhall://session/<id>`). Message text stays
  on the tailnet — ntfy.sh only relays a wake-up id (`upstream-base-url`). If the account
  is ever paid, APNs replaces this without changing the app's screens.
- **Fully native, in phases.** Each phase is usable on its own before the next starts.
- **Free provisioning: the install expires after 7 days.** `ios/tools/install.sh`
  reinstalls over Wi-Fi to the paired phone; nothing in the app is lost.
- **XcodeGen** (`ios/project.yml`) generates the project, so several people can add files
  without fighting over `project.pbxproj`. The generated project is not committed.
- **This repo is public.** No team id, no personal bundle id, no host names, no passcodes
  in anything committed. The team is passed at build time.

## Phase 1 — use a session from the phone

| Piece | What | Owner |
|---|---|---|
| API contract | `ios/API.md`: every route phase 1 needs, its auth, request and response shapes, read from the server code | agent |
| Server notifications | guildhall posts to ntfy when a session finishes a turn or starts needing you; opt-in setting; tests | agent |
| App scaffold | project, settings (server address, passcode, control password in the Keychain), deep links, installer, simulator build | agent |
| Session list | live list over the server's event stream, state and what each is doing, tap to open | agent |
| Terminal | the live screen rendered natively from `/api/screen`, the key bar, the composer that sends | agent |
| Integration | everything wired, run in the simulator against the real server, read-only; typing tested on a scratch cmux workspace only | lead |

## Phase 2 — history, starting sessions, attachments

Transcript history with images, the new/reopen session panel, sending pictures and
files, the slash-command menu.

## Phase 3 — the rest

Usage and limits, settings that the browser has, the pixel office, widgets.

## Rules every piece follows

The repo's `CLAUDE.md` applies in full: American English, no file over 500 lines, comments
say why, a test that passes has not been shown to work until the fix is removed and it
fails, nothing personal or secret committed, ask before committing. Never type into a real
session: anything that sends keys or text is tested against a scratch cmux workspace.
