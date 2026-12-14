# guildhall for iPhone

A native SwiftUI client for the guildhall server, the same server the browser view
talks to. See [PLAN.md](PLAN.md) for what it will do and why; this file is about
building it.

## What you need

- Xcode 26 (the iOS 17+ SDK) and an iPhone simulator runtime.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- To put it on a phone: an Apple ID added in Xcode > Settings > Accounts. A free one
  is enough.

## Building and testing

The Xcode project is generated from `project.yml` and is not committed. Generate it
whenever files are added or `project.yml` changes:

```
cd ios && xcodegen generate && open Guildhall.xcodeproj
```

Run every test in a simulator (it generates the project first, and picks the newest
available iPhone simulator itself):

```
ios/tools/test.sh          # unit and UI tests
ios/tools/test.sh unit     # unit tests only
ios/tools/test.sh ui       # UI tests only
```

The tests never contact a real guildhall server or touch the simulator's own
settings: UI tests launch the app with `-ui-testing`, which gives it blank settings
stored under separate names.

A second set runs against a real server, a throwaway one: `ios/tools/e2e.sh` starts
`guildhall --headless --demo` on 127.0.0.1 with its own config directory and a
passcode made for the run, then runs `test.sh e2e`. `terminal`, `links` and `tour`
also need a scratch Claude session in a scratch cmux workspace, and skip themselves
without one. `terminal` types into that session, so it is never pointed at a real
one. `links` and `tour` only tap.

`ios/tools/make-icon.swift` redraws the app icon from the same sprite sheets: one worker's
head and shoulders on the browser's gold, plus the dark and tinted variants iOS 18 shows
(run with `swift`; the PNGs are committed).

The worker sprites on the home screen and in the app icon are the office's own `assets/characters/char_0..5.png`
from [pixel-agents](https://github.com/pixel-agents-hq/pixel-agents) (MIT), copied into the
asset catalog as data sets so their bytes reach the app unconverted. The license ships in
the app as `Characters/LICENSE-pixel-agents.txt`. If the office's sheets change, copy them
again: `CharacterSpriteTests` holds the phone's frames to the office's pixel for pixel.

## Putting it on your iPhone

1. First time only: plug the iPhone in, trust this Mac, and turn on
   Settings > Privacy & Security > Developer Mode on the phone.
2. Run `ios/tools/install.sh`. It reads your team from Xcode's preferences, builds,
   and installs over USB or, once paired, Wi-Fi. If Apple says the bundle id is
   taken, pass your own: `ios/tools/install.sh "" com.example.guildhall`.
3. First time only: on the phone, Settings > General > VPN & Device Management,
   trust your developer profile.

**With a free Apple ID the app stops opening after 7 days.** Run
`ios/tools/install.sh` again; settings and passwords survive a reinstall. A paid
developer account makes it a year.

The team id is passed to `xcodebuild` at install time and never written into the
project, because this repository is public.

## Settings, and where they live

Open the gear on the home screen. The app keeps a list of computers (the Mac, the
Windows PC, …), each with its own address and codes. One is in use: the sessions list,
terminals and history show it. Switch from the desktop-computer menu on the home screen
(it also has Add computer… and Manage…), or in Settings. Control requests come from every
computer that has a control password, whichever is in use.

| Setting | Stored in | Notes |
|---|---|---|
| Computers: id, name, address | UserDefaults (`computers`, `currentComputer`) | address as `mymac.tailnet-name.ts.net`, `mymac`, or a full `http://…` URL. Port 4319 is assumed for http when none is given. An empty name shows the host's first label |
| Passcode | Keychain, service `dev.guildhall.app`, account `passcode <computer id>` | opens the view |
| Control password | Keychain, service `dev.guildhall.app`, account `controlPassword <computer id>` | allows actions |

Builds before computers kept one address (`serverAddress`) and the accounts `passcode` and
`controlPassword`. The first launch of a newer build copies them into the first computer,
saves the list only once the copies read back, and leaves the old items in place so an
older build reinstalled over it still works.

The passcode is sent once, to `POST /auth`, and exchanged for a session id that is
kept in the Keychain (one per computer and address) and sent as `Authorization: Bearer`.
The control password goes only on control routes, and the first refusal from a
computer's control gate stops that computer's control traffic until the password is
changed (API.md §0.3). Each computer has its own latch: a refusal on the PC does not stop
the Mac.

Keychain items are this-device-only (not synced to iCloud) and readable after the
first unlock.

Plain http is allowed only to `*.ts.net` names, unqualified names such as `mymac`,
`.local` names and local IP addresses. A Tailscale `100.x` address over plain http
is refused by iOS, so use the Mac's MagicDNS name; `project.yml` explains why and
the unit tests check it.

## Deep links

`guildhall://session/<id>` opens a session, where `<id>` is a session UUID or
`starting-<pid>`. `guildhall://grants` opens Control requests (also in Settings, under
Control): other computers asking to control this Mac, each with the code it printed, to
approve for 15 minutes, an hour or 8 hours, or deny; and the ones that have control, to
revoke. Requests are grouped by computer, and the confirmation names the computer being
given away. `guildhall://grants?computer=<host>[:<port>]` (port 4319 when omitted) shows
only that computer, matched against the saved ones by host (any case) and port; a bare name
such as `desktop-a1b2c3d` also matches one saved full MagicDNS name if exactly one fits.
An unknown computer gets an "Add <host>:<port>" button. The link only chooses the
computer: the code shown always comes from that computer's own list. Anything else is
refused and the home screen says so.

While the sessions list is on screen and the app is in front, every computer with both codes
is also asked every 10 s (and at once on coming back). A waiting request puts a red banner at
the top of the home screen, one line per request with its code (three, then "and N more"),
each opening Control requests on that computer, and a count on the computer button and beside
Control requests in Settings. A computer that refuses its control password is not asked again
until Try again or a new password. The app icon carries the count only if notifications were
already allowed; the app never asks for that.

## Not done yet

- Still missing against the browser: the "You" list of your own messages and the
  Conversation/Everything switch in history; and a new session found after the panel is
  closed does not open by itself.
- Usage and limits, the browser's other settings, widgets (phase 3).
