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

**Groundwork tables.** `vault_items` (encrypted secrets — values are always
encrypted before they reach the table), `audit_log` (append-only) and
`sandboxes`/`sandbox_events` exist in the schema but no code uses them yet;
their features arrive in later PRs. `memory_nodes` plus its FTS5 index has a
minimal store (create/get/update/remove/search) with no HTTP route yet.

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
