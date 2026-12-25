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
