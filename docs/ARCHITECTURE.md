# Architecture

Taps has three parts:

- **Server** (`server/`): TypeScript on Bun. Owns bots, chats, memory in SQLite with FTS5, routines, and tools. Apple clients talk to it over REST and Server-Sent Events.
- **Apple app** (`apple/`): one SwiftUI codebase for iPhone, iPad, and Mac.
- **Sandbox** (`sandbox/`): an on-demand browser and desktop environment for computer-use tasks, kept separate so heavy browser workloads never slow the core server down.

Model providers plug in behind one driver interface, either through direct HTTP APIs or through command-line tools.

## Server core

**Turns.** Sending a message opens a turn: one running turn per chat, at most
8 provider calls per turn. Every state change is written to SQLite before its
SSE event is emitted, so history always matches what was streamed. A client
disconnect (or server shutdown) aborts the turn in place; on startup, turns left
running by a previous process are failed as `interrupted`.

**send_message.** The model talks to the user only through an explicit
`send_message` tool. Its `text` argument becomes the visible assistant message,
streamed as `block.delta` events while the arguments arrive. Everything else
the model writes is private working text — never stored, never streamed.
Unknown tools and invalid arguments go back to the model as tool results, and
the turn continues.

**Provider drivers.** `ProviderDriver` streams one model call as typed events
(text deltas, tool call fragments, one final `finish`). The first driver,
`chat-completions`, speaks a chat-completions style streaming HTTP API; tests
use a scripted mock driver. Providers are configured with `TAPS_CHAT_API_URL`
and `TAPS_CHAT_API_KEY` and registered in `src/index.ts`.

**Memory.** `memory_nodes` holds long-term memories in a path tree. Paths are
1–8 lowercase slash-separated segments (`[a-z0-9][a-z0-9_-]{0,63}`), at most
200 characters, with no leading, trailing or double slash; several nodes may
share a path. A node belongs to one bot or, when `bot_id` is null, to all
bots. A path filter names either one exact path or, with a trailing slash,
everything below it (a SQL range, not `LIKE`, because `_` is a wildcard there).
An external-content FTS5 index over title, body and path is kept in sync by
triggers and ranks with `bm25` weights 4.0, 1.0, 2.0; search requires all
terms first and the tools retry any term when that finds nothing. `secure_delete`
is on and the FTS index uses `secure-delete`, so updating, forgetting or
cascade-deleting a bot removes old words from the index file. The tools
`recall_memory` and `update_memory` let the model search, write, update and
forget nodes visible to its bot (its own and shared ones). Every provider call
rebuilds the system prompt with a bounded memory section: a short note plus
capped rules, profile and active-workstream lists (workstreams show path and
title, never body), newest update first, at most 100 rows per part and 8000
characters in total, ending each truncated list with how many more exist.
Forgetting removes the memory row and its index entries; text in the chat
history, including internal records of earlier tool calls, is not touched.

**Groundwork tables.** `vault_items` (encrypted secrets — values are always
encrypted before they reach the table), `audit_log` (append-only) and
`sandboxes`/`sandbox_events` exist in the schema but no code uses them yet;
their features arrive in later PRs.

## Apple app

`apple/Core` builds as `TapsCore`, a static library shared by the app and its
tests. It holds the design tokens, the API models, the HTTP client with its
event stream parser, and the first-start code.

The first-start code looks for the one assistant. If the server has none, it
reports that setup is needed, because making one takes a provider and a model.
The main chat is the one this device chose before, otherwise the oldest chat,
otherwise a new one titled `Main chat`. The choice is kept on the device, per
server address, because the server has no mark for it.

Stopping a turn means closing the HTTP connection to the stream; the server
aborts the turn when it sees the disconnect. The minimum deployment targets are
iOS 26, iPadOS 26, and macOS 26.

State lives in `TapsCore`, in `apple/Core/State`: `AppModel` owns the launch
phases, the server connection and the navigation model; `SessionModel` owns the
main chat, the side chats and their cached `ChatModel`s; `SetupModel` and
`SettingsModel` drive setup and settings; `Transcript` applies live turn events
and merges pages of history. Views live in `apple/App` and read those models, so
rotating or resizing the window loses nothing. The tests run the state without
an app host.

The server address is kept on the device in `UserDefaults` under
`serverAddress`; the main chat choice is kept per address. Plain `http` is
allowed for local networks through `NSAllowsLocalNetworking` and for private
network names under `ts.net`, not for arbitrary hosts. There is no sign-in yet,
so the app keeps the server on the owner's own network.

Tasks, Pages and Connectors are shells until the server has routes for them.
Their empty screens and the connector catalogue are in the app; they show no
sample data as real. The connector logos belong to their owners and are used
only to identify the listed services; connecting is not available yet.
