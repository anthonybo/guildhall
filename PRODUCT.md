# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

One developer running many Claude Code and Codex sessions at once on a Mac, each in a cmux workspace.
They check on them from a terminal room, a browser, a menu bar item and an iPhone app, often away from
the desk.

## Product Purpose

Show at a glance which sessions are working, which need the person, and which are finished, and let
them jump straight in to answer, send a message, press a key or read the history. Success is never
missing a session that is waiting on you, and never having to walk back to the Mac to find out.

## Positioning

A pixel office: every session is a worker at a desk, the same character in every client (terminal,
browser, phone), so a session is recognized by who it is, not by reading a list.

## Operating Context

- Typically 5 to 10 live sessions, up to about 12 on one screen.
- The phone reaches the Mac over a tailnet; notifications come through a self-hosted ntfy.
- Per session, the phone shows: working or waiting, project name, the time badge, and the current tool.

## Capabilities and Constraints

- The Mac is someone's working machine: every client must stay cheap (CPU budgets are enforced; see
  CLAUDE.md "Staying lightweight").
- Characters come from the pixel-agents sprite sheets (MIT); one look per session, kept across clients,
  rerollable.
- Native iPhone app: SwiftUI, iOS 17+.

## Brand Commitments

- The name Guildhall; the pixel office and its six character sheets.
- Gold accent and the "you" pink for a session waiting on the person.

## Product Principles

- Glanceable first: state is read from the room, not from text.
- One identity per session across every client.
- Cheap to watch: nothing animates or polls unless someone is looking.
