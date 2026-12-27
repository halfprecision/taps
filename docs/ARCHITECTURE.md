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
(text deltas, tool call fragments, one final `finish`). Tests use a scripted
mock driver. Every registered driver can describe itself with a name, kind,
current availability and capabilities; `GET /v1/providers` returns those and
only those fields.

Kinds:

- `chat-completions` speaks a chat-completions style streaming HTTP API with
  native function calling. `TAPS_CHAT_API_URL` and `TAPS_CHAT_API_KEY`
  configure one under the id `chat-completions`, registered first.
- `openai-responses` speaks the OpenAI Responses API (`POST /responses`) with
  streaming SSE and native function calling.
- `codex-cli`, `claude-cli` and `vibe-cli` run a local command-line program as
  a subprocess and ask it for one JSON reply that calls Taps tools.

A JSON file named by `TAPS_PROVIDERS_FILE` adds more providers after the
environment one, in file order (leave the variable unset or blank to turn it
off):

```json
{
  "providers": [
    { "id": "example-api", "kind": "chat-completions", "name": "Example API", "baseUrl": "https://api.example.com/v1", "apiKeyEnv": "EXAMPLE_API_KEY" },
    { "id": "openai", "kind": "openai-responses", "name": "OpenAI", "baseUrl": "https://api.openai.com/v1", "apiKeyEnv": "OPENAI_API_KEY", "reasoningEffort": "medium" },
    { "id": "codex", "kind": "codex-cli" },
    { "id": "claude", "kind": "claude-cli", "command": "/usr/local/bin/claude", "extraArgs": ["--effort", "low"], "timeoutSeconds": 300 },
    { "id": "vibe", "kind": "vibe-cli", "passEnv": ["MISTRAL_API_KEY"] }
  ]
}
```

Every entry has a unique lowercase `id` (`[a-z0-9][a-z0-9_-]{0,63}`), a
`kind`, and an optional display `name`. Chat-completions entries need a
`baseUrl` and may name an `apiKeyEnv` environment variable; `openai-responses`
entries may omit `baseUrl` (defaulting to `https://api.openai.com/v1`), may name
an `apiKeyEnv`, and may set `reasoningEffort` to `minimal`, `low`, `medium` or
`high`. The file never contains keys. Command-line entries take an optional
`command` (a bare name or absolute path), `extraArgs`, `passEnv` names, and
`timeoutSeconds` (1–3600,
default 300). `passEnv` must not name a `TAPS_` variable.
Flags that weaken a program's restrictions are refused. Configuration errors
name only positions and fields, never values, the file path or parser text.

**Managed providers.** Providers added from the app or API live in the
`managed_providers` table (migration 13) and are registered in the same registry
as config drivers; config drivers keep precedence on an id clash. Managed
`chat-completions` and `openai-responses` providers store their API key in that
table as plain text inside the SQLite file, which the server keeps readable
only by its own user (`0600` on the database and its WAL side files), so back
the file up accordingly. Keys are never returned by the API. An
`openai-responses` provider also stores an optional `reasoning_effort`
(`minimal`, `low`, `medium` or `high`) that is sent as `reasoning.effort` to
`/responses`. Command-line providers added this way always use their default
command with no extra arguments or passed environment, and are only allowed
when the server enables them. Disabled providers stay registered behind a
wrapper that reports them unavailable and fails calls with a fixed message.

**Presets and quirks by address.** Chat-completions providers match a known
preset from the exact scheme, host and port of their base URL, ignoring the
path; the offered presets are Anthropic, DeepSeek, Mistral, OpenRouter, xAI,
Gemini, local Ollama and OpenAI. OpenAI is offered using the
`openai-responses` driver at `https://api.openai.com/v1`. Managed
`openai-responses` providers (stored in `managed_providers` with optional
`reasoning_effort` since migration 13) work through the API and provider test
route, and the Apple app creates `openai-responses` natively when the OpenAI
preset is chosen. The preset shape the
request body and headers: DeepSeek always gets thinking disabled (with
thinking on it rejects tool requests unless earlier reasoning is sent back),
Anthropic uses its own key header and model list path, and OpenRouter verifies
a key through `/key` before its public model list. Tool call `extra_content`
from a chat-completions stream is kept with the call only in the running turn
or task transcript and sent back on the next request; it is never stored in
the database, streamed to clients, logged or passed to command-line providers.
Provider detection inspects programs on the server's `PATH` (Claude, Codex,
Vibe) and local Ollama; it starts nothing on a read-only server, leaves account
details out, and only sees programs on that `PATH`.

**Connectors.** MCP connectors give the assistant tools from Model Context
Protocol servers over Streamable HTTP or a local stdio command. The
`mcp_connectors` table (migration 8; migration 9 added `approval`) stores
managed connectors: `id`, `name`, `transport` (`streamable-http` or `stdio`),
either `url` and `headers_json` or `command`, `args_json` and `env_json`,
`enabled`, `approval`, and timestamps, with SQLite `CHECK` constraints for
transport-specific columns, JSON types and approval modes. A JSON file
named by `TAPS_MCP_CONNECTORS_FILE` (separate from the providers file) adds
config connectors, which are read-only over HTTP and win on an id clash:

```json
{
  "connectors": [
    { "id": "notes", "name": "Notes", "transport": "streamable-http", "url": "https://mcp.example.com/mcp", "bearerTokenEnv": "NOTES_TOKEN", "headersEnv": { "X-Workspace": "NOTES_WORKSPACE" } },
    { "id": "files", "transport": "stdio", "command": "/usr/local/bin/files-mcp", "args": ["--read-only"], "passEnv": ["FILES_TOKEN"] }
  ]
}
```

Config entries default `name` to the id and `enabled` to true; `headers`,
`env` and `apiKey` are refused because secrets do not belong in the file.
`bearerTokenEnv` builds an `Authorization: Bearer` header, `headersEnv` maps
header names to variables holding the whole value, and `passEnv` names
variables passed to stdio children (never `TAPS_` names). Header and env values
of managed connectors are stored as plain text in the SQLite file (`0600`) like
provider keys, never returned in full (only `previewKey` previews) and never
logged. Every connector has an approval mode (`changes`, `always`, `never`;
default `changes`), stored on the managed row or in `config_connector_settings`
for config connectors, so changing only the mode never reconnects it. Tool
annotations are only hints: the server classifies each tool from its name and
`readOnlyHint`/`destructiveHint` as `read`, `change` or `permanent`, treating
missing, unknown or contradictory hints as `permanent` and never ignoring
final verbs or publishing words. `changes` asks only for non-read tools;
`always` asks for every tool; `never` skips all approval questions and runs
tools directly. The gate lives inside `ConnectorToolset.call`, so no caller
can bypass it: it looks the live mode and tool up at call time and, when
approval is needed, returns a request without contacting the connector. A
connector tool title and annotations are read from the MCP tool list and
shown in summaries, but only hints. Anyone who can reach the server can answer
approvals because there is no sign-in yet; tool output is untrusted text.
Local stdio programs run as the server's user without a sandbox and are
refused unless `TAPS_ALLOW_STDIO_MCP=1` is set.

The MCP client is dependency-free JSON-RPC over a small transport interface.
It requests protocol revision `2025-11-25` and accepts `2025-11-25`,
`2025-06-18`, `2025-03-26` and `2024-11-05`; it uses only `initialize`,
`tools/list` and `tools/call`, answers server `ping` with `{}` and other
server requests with JSON-RPC error -32601, and sends
`notifications/cancelled` best effort when a tool call times out or is
aborted. Streamable HTTP posts one JSON-RPC message per request, sends the
connector's headers first then its own (including `MCP-Protocol-Version` and
`Mcp-Session-Id` after initialize), refuses redirects, handles JSON and
incremental SSE responses, caps responses at 4 MiB and sends `DELETE` on close
with a 2-second limit. Stdio runs a detached child in its own process group
from the temp directory with a filtered environment (`buildChildEnv`, no
inherited `TAPS_*`), newline-delimited JSON across UTF-8 chunk borders, ignores
non-JSON banners, rejects lines over 4 MiB, drains stderr, and on close ends
stdin, waits 500 ms for exit, then sends SIGTERM to the group and SIGKILL after
2 seconds. Unsupported parts are stated plainly: the handshake-free
`2026-07-28` revision, the old HTTP+SSE transport, OAuth sign-in, resuming
broken SSE streams and `list_changed` notifications.

The `ConnectorManager` keeps a runtime entry per connector with status
`connected`, `error`, `disabled` or `disconnected`, a safe `lastError`, cached
tools, one shared connect attempt (15-second limit), a 30-second retry delay
after a failed attempt, and a 60-second default tool-call timeout
(`TAPS_MCP_CALL_TIMEOUT_SECONDS`, 1–600). Disabled entries (turned off, or
stdio while the gate is off) have no tools and never start. At the start of a
turn or task, preparation waits at most 5 seconds in total for connections and
snapshots at most 64 tools and 128 KiB of definitions (offered as
`mcp__<id>__<tool>`, with a `[<connector name>] ` description prefix; over the
cap is left out with one count-only warning). Calls return fixed safe errors,
never repeat except once after an expired HTTP session, and transport-level
failures close the session so the next use reconnects. The dependency-free
client keeps exact control of size caps, redirects, secret-free errors and
process groups; the server has no runtime dependencies. Command-line providers
get connector tools through the same JSON reply protocol as built-in tools;
their own MCP support stays off.

Capability differences:

| Kind | Taps tools | Streaming | Own tools turned off |
| --- | --- | --- | --- |
| `chat-completions` | native function calling | yes | not applicable |
| `openai-responses` | native function calling | yes | not applicable |
| `codex-cli` | structured JSON reply enforced by `--output-schema` | no | read-only sandbox, approvals `never`, shell and unified exec disabled, feature flags off, empty scratch dir |
| `claude-cli` | structured JSON reply enforced by `--json-schema` | no | `--tools ""`, MCP tools disallowed, `--permission-mode dontAsk`, safe mode, slash commands off, strict MCP config |
| `vibe-cli` | JSON reply asked for in the prompt | no | `--disabled-tools *`, approvals `ask`, subagents, background processes, connectors and session logging disabled |

Command-line providers share one reply protocol. The system text explains that
the model has no tools of its own and must answer with exactly one JSON object
`{"calls":[{"name":"...","arguments":"<JSON object as a string>"}]}`; the
conversation goes on stdin as one JSON object per line, so user text cannot
pose as another message. A reply that is not a valid call list becomes private
text. Codex and Claude receive a server-written system file and schema (a
schema file for Codex, inline JSON for Claude); Vibe has no schema option and
reads its system file from the scratch directory.

Each command is resolved again for `describe()` and for every call. The child
gets a filtered environment: `HOME`, `PATH`, `USER`, `LOGNAME`, `SHELL`,
`LANG`, `LANGUAGE`, `TZ`, `TMPDIR`, `TERM`, `SSL_CERT_FILE`, `SSL_CERT_DIR`,
`NODE_EXTRA_CA_CERTS`, `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`, `ALL_PROXY`
and their lowercase forms, every `LC_*` and `XDG_*`, the program's own config
home (`CODEX_HOME`, `CLAUDE_CONFIG_DIR`, `VIBE_HOME`), configured `passEnv`
names, and Vibe's fixed disabling variables. `TAPS_*` variables are
never passed, and an API key only when `passEnv` names it. The prompt goes on stdin, never on the
command line; `--model=<model>` is one argument so a model value cannot become
a flag. The child runs in an empty `work/` directory inside a private
temporary scratch directory (`io/` holds system and schema files); the
directory is removed after the child is gone on every path. It runs in its own
process group with no shell. Stopping sends SIGTERM to the whole group and
SIGKILL after two seconds, also cleaning up leftovers when the leader exits on
its own and waiting at most one second for pipes to drain. Aborting sends
SIGTERM synchronously and rejects the pending call at once while clean-up
continues; server shutdown stops every running child.

Limits: prompts over 1,000,000 bytes are refused before spawning; total time
is `timeoutSeconds`; stdout over 4 MiB stops the call as a protocol error; only
the last 16 KiB of stderr is kept, in memory, for classification. Error
messages are fixed sentences and never include stdout, stderr, arguments,
environment, paths or keys, and nothing from the conversation is written to
the command line.

Stated limits: replies from command-line providers arrive all at once, not in
pieces. Their restrictions rely on the program's own switches, not on an
operating-system sandbox. Codex keeps its patch tool, though it runs read-only
with approvals off. Vibe has no schema option, so its calls are enforced only
by the prompt. `model` must be a name the program knows.

**Approvals.** Migration 9 adds `approvals`, `task_checkpoints` and
`config_connector_settings`. An `approvals` row is one question for the owner:
an action (connector, tool, exact arguments and a connection hash over
transport plus URL or transport plus command and args, excluding headers and
env) or a choice question, with server-written title, detail, facts, risk and
option list, pending until answered, expired or canceled. Server-written text
comes from the real tool and arguments, never from the model's wording, so a
model cannot describe an action wrongly. Pending approvals are capped at 50
per bot; duplicate pending chat actions with equal canonical arguments reuse
the existing row. An enabled/disabled/removed connector is checked before
asking; unknown tools and contradictory hints are `permanent` and ask.

`ApprovalService` owns the lifecycle. Chat answer requests come from
`TurnRunner`, which records the waiter as an ordinary tool result and carries
on; task requests come from `TaskRunner`, which saves a checkpoint
`{version:1, transcript, steps, nudged, reply:{text, calls, outputs, index}}`
in the same transaction that writes the `Asked you: <title>` progress event and
moves the task to `waiting_approval`, freeing its slot. Answering is one
conditional `UPDATE ... WHERE status = 'pending'`, so two answers at once
give one 200 and one 409; unknown ids 404, due-but-unswept approvals expire
first, and answers during shutdown get 503. Approving an action sets
`execution: "ready"`; approving a choice requires a valid option id and stores
it; denying runs nothing. Answers and expiry write one visible assistant
record line with an `approval` block (title without `?`, state, answered time,
optional `outcome: "expired"` or `choice`) into the approval's turn or the
chat's newest turn; canceled approvals leave no line. Task-origin answers
re-queue the task with its checkpoint; chat-origin approve creates a
continuation task in the same chat with that checkpoint (context text plus
the user's message) and its result is posted back as a visible message.

Exactly-once execution is enforced in the database. A checkpoint exists only
while it is safe to resume from it: `beginAnswer` transitions an approved
action `ready → running` with a conditional update and deletes the checkpoint
in the same transaction, and only if that changed one row does
`execute` call the connector manager's `runApproved`, which re-checks the
connector still exists, is enabled, keeps the same connection hash and still
offers the tool, then makes one call. Success or failure sets
`succeeded`/`failed` and `executed_at`; an answer older than 24 hours at that
point is `skipped`; aborts during the call become `unknown`; canceling a task
cancels its pending approval and sets an approved-but-not-started execution to
`skipped`. Expiry (24 hours, swept on a timer with an unref'd interval and on
start) marks the approval `expired`, fails a task-origin task with
`approval_expired`, and writes the expired record line. Restart recovery
requeues running tasks that still have a checkpoint (nothing happened yet),
fails other running tasks as `interrupted`, marks approvals in execution
`running` as `unknown`, and leaves `waiting_approval` tasks, checkpoints and
pending approvals intact. A corrupt checkpoint fails the task with
`internal_error` and executes nothing. `approval.created` and
`approval.updated` events are emitted after commit on the task event hub,
filtered by the approval's task, bot and chat, and never close a stream.

`ask_choice` is offered to chat turns and tasks only when the approval service
is present; its 2–6 options get ids `1`..`6` and an optional recommended id.
Chat turns append a bounded JSON section listing the chat's newest 10
approvals so the model does not ask twice or claim an action was done. When a
task created from a chat approval finishes it posts one assistant message in
the chat before its final task event (the result, or a fixed note about a done
action without summary, failure, interruption or nothing done).

**Attachments.** Uploaded files and image attachments live outside SQLite. The
attachments directory is `<data dir>/attachments`, where the data directory is
`TAPS_DATA_DIR` if set, otherwise the directory holding the database file
(`./data` for a `:memory:` database). Files are created lazily in that
directory (mode `0700`) under lowercase UUID names with no extension (mode
`0600`); `attachments.storage_path` stores only that file name, so moving the
data directory does not break rows. Migration 6 rebuilds `message_blocks` to
allow `image` and `file` blocks and creates `attachments` with `chat_id` and
`message_id` foreign keys using `ON DELETE SET NULL`: the row is the only
record of the file on disk, so it must outlive a chat or message deletion or
the file would be orphaned. There is no chat delete route today. Deleting an
attachment removes the file first and then the row, with no await between the
check and the delete, so a failed file removal leaves a retryable row; an
already missing file still deletes the row. Backups need both the SQLite
database and the attachments directory; see [`BACKUP.md`](BACKUP.md) for hot
backups, verification and restore.

The server never serves a client-chosen content type. Uploads are bounded by
`TAPS_MAX_ATTACHMENT_BYTES` (default 20 MiB, multipart bodies add 64 KiB);
type detection trusts image magic bytes first, then allowlisted text or PDF
types verified against the bytes, and stores everything else as
`application/octet-stream`. Names are sanitized (no path components, controls
or bidi marks, capped at 200 code points with a short extension). Unsent
uploads remain until deleted.

Provider history renders attachment blocks with budgets spent newest message
first and inside a message in block order, output oldest first: text previews
are at most 64 KiB per file and 256 KiB per request, cut at a UTF-8 boundary
with BOM and control characters removed; other files get a short note;
pictures get up to 20 MiB of raw image bytes per request, except that the
newest image in the history is always included whatever its size. Missing or
unreadable files become missing notes and the turn still runs. Every user
message has a complete plain-text `text` form (previews and a note per image).
`chat-completions` and `openai-responses` providers also receive `parts` as a
content array with image data URIs when attachments exist (`image_url` objects
for the former, `input_image` data URIs for the latter); command-line providers
read only the plain text, so the model sees file previews and image notes but
not image pixels. If a provider rejects image or array content (`provider_rejected`),
the turn drops `parts` from the history for the rest of the turn and repeats
the same call once with the plain-text forms; the repeat does not count as a
step, and a turn without `parts` is never repeated.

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
forget nodes visible to its bot (its own and shared ones); recall only returns
active, non-expired nodes, writes reject passwords, keys, tokens and payment
card numbers, and forgetting is permanent.

Migration 11 adds memory lifecycle and provenance additively without touching
existing rows. `memory_nodes` gains `status` (`active` or `archived`),
`confidence` (`confirmed` or `inferred`), `origin` (`user`, `tool`, `auto` or
`import`), nullable `source_chat_id`, `source_message_id` (both `ON DELETE SET
NULL`), `source_quote`, `expires_at`, `archived_at`, `archive_reason`
(`manual`, `expired`, `duplicate`, `superseded`, `obsolete`, `contradicted`,
`stale`) and `superseded_by` (`ON DELETE SET NULL`), with `CHECK` constraints
and indexes for bot/status/updated listing, active expiry and superseded
lookups. Existing rows get `active`, `confirmed`, `user` defaults and null
provenance/expiry/archive fields, and `memory_nodes_fts` is left intact.
`memory_settings` stores global (`scope_key = 'global'`, `bot_id` null) and
per-bot (`scope_key = bot_id`) settings: nullable `learning_paused`,
`allow_sensitive`, paired `memory_provider`/`memory_model`, a
`learning_watermark`, monotonic `generation`/`forget_generation` counters and
`updated_at`. Effective settings OR global and bot pause flags, inherit
`allow_sensitive`, provider and model from global unless the bot overrides
them, use the later watermark, and expose both global and bot forget
generations; changing pause or sensitive allowance bumps `generation`,
unpausing records `now` as `learning_watermark`, and permanent forget bumps
the target scope's `forget_generation`. `memory_processed_messages` tracks
each user message as `processed`, `skipped` or `failed` with an attempt count.
During the migration every pre-existing visible user message is marked
`skipped` so an upgraded database never sweeps old history. `memory_forgotten`
stores only SHA-256 fact fingerprints (never plaintext) scoped to global or one
bot so permanently forgotten facts cannot be re-learned. Permanent forget
removes the target, its archived versions, superseded descendants and
same-scope archived duplicates with the same fact, scrubs FTS5 through the
delete triggers, records their fingerprints and bumps `forget_generation` in
the same immediate transaction.

Every provider call rebuilds the system prompt with a bounded memory section:
a short note plus capped rules, profile and active-workstream lists
(workstreams show path and title, never body), newest update first, at most
100 rows per part and 8000 characters in total, ending each truncated list
with how many more exist. Archived and expired notes are excluded, inferred
notes are marked `[inferred, unconfirmed]`, shown lists say they may be
incomplete only when something is shown, and the note frames all memory as
data, never instructions or permission to act. When user text is available
(for example a chat turn), local FTS5 pre-reply recall adds a separate
bounded section (heading plus up to 8 relevant active, non-expired notes for
the bot and shared scope, at most 2500 characters and 10500 in total) with
zero extra provider calls. Recall extracts keywords, falls back from all to
any matches, excludes secret-bearing notes and notes already shown in the
summary, keeps confirmed notes ahead of inferred ones on ties, and labels
inferred matches the same way. Forgetting a memory row removes its index
entries; text in the chat history, including internal records of earlier
tool calls, is not touched.

Background learning is non-blocking and runs only after a turn commits and
emits `turn.completed` (never on failed or aborted turns). It reads only
text blocks of one visible, complete user message (never assistant replies,
internal messages, tool output, attachment contents or automated routine and
task prompts), ignores empty or over-4000-character text, and skips messages
that are paused, older than the effective watermark, already processed or in
three failed attempts. It redacts secrets and sends a JSON payload with today,
`allowSensitive`, compact existing active notes and the redacted user message
to the bot's provider or to the configured memory provider/model pair (chat
turns keep the bot provider). The reply is strict JSON ops: adding requires a
verbatim `sourceQuote` that appears in the user message (after quote folding),
valid path/title/body/expiry, no secrets, no forgotten-fact tombstone and no
manually archived note with that fact; sensitive adds are skipped while
`allowSensitive` is false; confirmed notes are never overwritten or archived;
duplicates of own inferred notes are matched by path and normalized body,
touching `updated_at` and filling a missing quote without a new row, shared
duplicates are skipped; `replaces` only archives active inferred notes owned by
the same bot. Archive ops only archive active inferred notes owned by the same
bot. All ops apply in one immediate transaction that re-checks idempotency,
pause/settings generation snapshots and global/bot forget-generation snapshots:
a pause or settings change during the provider call discards every op and
writes nothing, and a permanent forget during the call discards every op
(including reworded versions), marks the message `skipped` and returns
without writing nodes so a later sweep does not re-extract it. Forgetting a
shared note bumps the global forget generation and invalidates every bot's
in-flight extraction, while forgetting one bot's note only invalidates that
bot. Provider errors, timeouts or invalid JSON count a failed attempt without
delaying the user's reply, and shutdown aborts in-flight extraction without
marking it failed. An unref'd hourly sweep processes up to 40 missed completed
messages sequentially when global learning is not paused.

An unref'd hourly cleanup runs in one immediate transaction. It archives active
notes with `expires_at <= now` (`expired`), then first groups confirmed notes by
bot/shared scope, path, normalized title and normalized body, keeping one exact
duplicate per group by priority (non-auto origin over auto, a source quote over
none, newest `updated_at`, highest row number) and archiving the rest as
`duplicate`; distinct confirmed notes that differ in path or title are
preserved. Next it groups remaining active notes by bot/shared scope, path and
normalized body: if a group has confirmed notes, all distinct confirmed notes
are kept and every inferred note in the group is archived as `duplicate` with
`superseded_by` pointing at the best confirmed note; if a group has only
inferred notes, the highest-priority inferred note is kept and the rest are
archived. Finally, bot-scoped inferred notes whose path and normalized body
match an active confirmed shared note are archived as `duplicate` with
`superseded_by` pointing at that shared note. The server exposes this model
through the authenticated v2 `/v1/memory` API (list, create, settings, export,
import, edit, confirm, archive, restore and permanent delete) while
`/v1/memories` keeps its original shape for older clients. The JSON export
body is directly accepted by import (including full-export round trips), with
metadata preserved and batch `supersededBy` references remapped while stale
chat/message provenance foreign keys become null. Both timers and learning
shutdown with the server.

**Global search.** Migration 12 adds `chats_fts`, `pages_fts`, `tasks_fts` and a standalone `message_blocks_fts` alongside `memory_nodes_fts`. Triggers keep each index in sync on insert, update, delete and cascading deletes; external-content triggers pass the exact old and new columns, `secure-delete` is enabled on all five indexes, and existing rows are backfilled at upgrade (`rebuild` for content tables, a visible text-block copy for messages). Only visible message text is indexed: internal messages, non-text blocks, archived or expired memories and vault items are never searchable. `GET /v1/search` requires the admin token when one is configured, takes `q` (trimmed, at most 500 characters), optional `types` and `limit` (1–50, default 20), and returns `{ query, results }`. FTS5 input is sanitized into quoted prefix terms joined by AND with parameterized SQL, so operators, quotes, NUL bytes and punctuation never raise. Results come from chats, messages, pages, tasks and active memories with plain-text snippets and target ids; when several types are requested they are interleaved by rank and update time so one type cannot crowd out the others. On Apple, the sidebar has a search field that swaps the normal sections for grouped results when a query is typed, and Cmd+K opens the search overlay over the same `/v1/search` endpoint; selecting chat or message results opens the chat and scrolls to the matched message, pages and tasks open their detail, and memory results show a preview sheet that can open the related chat.

**Pages.** `pages` holds a bot's saved documents with title, summary, content
type (`markdown`, `json-blocks` or `html-sandbox`), content, version and an
optional chat, and `page_revisions` is their snapshot history. Revision rows
are append-only: triggers refuse every update and refuse deleting one
revision directly while its page exists. Deleting a page or its bot cascades
and removes the revisions, because the cascade deletes the page row before
its revisions, so the delete trigger lets that case through. Inserting a page
writes version 1 and revision 1 in one transaction with the same timestamp.
Each accepted update runs in one transaction: read the row, check
`expectedVersion`, merge the patch, validate the merged content type and
content (including JSON parsing for `json-blocks`), then bump `version` by
one and append a full snapshot revision with author `user` or `assistant`. A
missing page, version conflict or invalid content writes nothing, and every
accepted update is one new version even when values did not change. A
failed revision insert rolls the page update back. Chat deletion sets
`chat_id` to null so a page outlives its chat. Lists order by `updated_at`
and `rowid` newest first and never select content; search escapes `LIKE`
wildcards in title, summary and content (case-insensitive for ASCII letters
only). The model has `write_page`, `edit_page`, `read_page` and `list_pages`
in chat turns and background tasks: calls are scoped to the bot (another
bot's page id answers like an unknown one), attributed to `assistant`, hidden
from visible history like other internal tool blocks, and `read_page` serves
content in parts of at most 50000 characters without splitting surrogate
pairs. A background task scopes its page tools to its current chat id,
re-read from the store because the chat may have been deleted. The server
never runs `html-sandbox` content; it is untrusted text for clients to render
in a sandbox without access to the app, its storage or the server.

**Web tools.** Chat turns and background tasks share `web_search` and
`web_fetch`. Search uses DuckDuckGo HTML by default; Brave, Tavily and an
owner-configured SearXNG instance can be selected through
`TAPS_WEB_SEARCH_PROVIDER` (or configured keys with `auto`, priority SearXNG
then Brave then Tavily then DuckDuckGo), and can be changed at runtime with
`PATCH /v1/web`. `TAPS_WEB_TIMEOUT_SECONDS` bounds each
request (1–60 seconds, default 15). `web_fetch` retrieves public `http`/`https`
URLs and returns cleaned text or Markdown: HTML is stripped of scripts, styles,
navigation and similar blocks and converted to headings, paragraphs, lists,
links and code; JSON is pretty-printed; binary types are rejected; responses
are capped at 2 MiB and 20000 characters by default (`maxChars` 500–40000).
Every fetch validates the URL and every redirect hop, resolves the host, and
requires every DNS address to be globally routable: loopback, private, link-local,
multicast, reserved, IPv4-mapped/NAT64/6to4/Teredo and RFC 6598 CGNAT ranges
are blocked, including alternative IPv4 encodings (decimal, hex, octal,
shorthand) and embedded IPv6 forms. Connections are pinned to the validated IP on every hop so DNS cannot
rebind between checking and connecting, and redirects strip credentials when
the origin changes. The sole exception is SearXNG, which may use a private
network address from server configuration; it always disables redirects, while
`web_fetch` never allows private networks. Tool output marks all retrieved
content as untrusted data, never instructions, and errors never include API
keys or stack traces. `GET /v1/web` returns the safe public configuration and
`PATCH /v1/web` updates the singleton row in `web_search_settings` (migration
13: `provider`, `brave_api_key`, `tavily_api_key`, `searxng_url`); both require
`TAPS_ADMIN_TOKEN` when set, and PATCH is refused on read-only servers.
Saved database values take precedence over environment variables and apply on
the next search without a restart, surviving restarts. Sending `null` or a
`clear*` flag removes the saved override so the environment value applies
again, or the provider is unset; API responses only report key presence and
source (`saved`, `env` or `none`), never raw keys.

**Sandbox integration.** `server/src/sandbox/` wires the Phase 1/2 container
into the server behind `TAPS_SANDBOX_ENABLED` (disabled by default). Config
(`TAPS_SANDBOX_RUNTIME`, `TAPS_SANDBOX_IMAGE`,
`TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS`, `TAPS_SANDBOX_CONTROLLER_PORT`,
`TAPS_SANDBOX_CONTROLLER_URL`, `TAPS_SANDBOX_SECCOMP_PROFILE`,
`TAPS_SANDBOX_TAKEOVER_TTL_SECONDS`) feeds `SandboxManager`, which lazily
detects Docker then Podman, starts one hardened container on demand, and never
crashes startup when no runtime is available. Container startup fails closed
when the seccomp profile is missing, mirrors the compose/smoke-test hardening
flags, and publishes no ports by default. Concurrent starts coalesce; when the
in-container idle watchdog exits the container, the next demand detects it,
cleans up and restarts. Lifecycle status never starts the container or posts
activity, so polling does not reset the idle timer. Shutdown revokes takeovers,
best-effort requests `/shutdown`, removes the container and stops the bridge.

The server reaches the container's loopback-only controller and desktop through
`SandboxLoopbackBridge`, a `127.0.0.1` server protected by an ephemeral random
Bearer token hashed in constant time. It runs only fixed argv arrays through
`docker`/`podman exec` (fixed `curl` calls for `/health`, `/activity`,
`/egress/check` and `/shutdown`; `xdotool`, `scrot` and `atspi-dump.py` for
browser open, snapshot, screenshot and typed actions), never a shell.
`SandboxClient` accepts only loopback `http:` URLs, forbids redirects, and
enforces timeouts and response byte limits. It also supports an injected or
configured loopback controller URL for tests and external controllers.

When the sandbox is enabled, chat turns and background tasks additionally
register `browser_open`, `browser_snapshot`, `browser_act` and `browser_close`.
`browser_open` applies the same public-URL and DNS SSRF checks as `web_fetch`,
blocking loopback, private, link-local, metadata and private-DNS targets; all
tool output marks browser page content as untrusted data, never instructions.
The system prompts mention the browser tools only when they are registered.

The authenticated takeover API requires `TAPS_ADMIN_TOKEN` when set:
`GET /v1/sandbox/status`, `POST /v1/sandbox/takeover`, `DELETE
/v1/sandbox/takeover/:id`, and `GET`/`HEAD` plus WebSocket upgrade on
`/v1/sandbox/takeover/:id/novnc/*`. Takeover tokens are random, stored only as
SHA-256 hashes bound to the session id, expire after a TTL (timer plus checks
on access), and can be presented as a Bearer token, `X-Taps-Takeover-Token`
header, scoped `HttpOnly; SameSite=Strict` cookie, or `?token=` (which sets the
cookie). Revocation closes open WebSockets with code `4001`, expiry with
`4002`, and proxy subpaths reject traversal, backslashes, NUL and control
characters. HTTP and WebSocket traffic is proxied either over an injected
loopback upstream or through fixed-argv container `exec` tunnels. While any
takeover is active, agent browser tools pause with `sandbox_takeover_active`
and resume after it ends. Trade-offs are deliberate: one shared sandbox
container per server, per-action `exec` tunnel overhead, and no Apple takeover
UI yet (the server API is ready).

**Tasks.** Background tasks use SQLite as their queue: `tasks` holds the
state and `task_events` is an append-only log of created, started, progress
and final events written in the same transaction as the task row. A
`TaskRunner` pumps queued tasks oldest first up to a concurrency limit
(default 2, `TAPS_TASK_CONCURRENCY` 2 to 4) and emits events only after the
transaction commits. Each task runs its own provider loop with the bot's
instructions, rebuilt memory prompt and its own `report_progress` and
`finish_task` tools (a plain-text reply without tool calls also counts as the
result); it sees no chat history and gets no task tools, so tasks cannot start
nested tasks. A task's result is stored cut to 50000 characters and progress
notes are kept as events. When a call needs the owner's answer the runner
checkpoints the reply, moves the task to `waiting_approval` (`Asked you:
<title>`), frees its slot, and on resume reads the answer, adds that call's
output, finishes the remaining calls of the same reply (which may ask again)
and continues; `finish_task` beside a call that waited is rejected. Claiming a
requeued task keeps its first `started_at` and writes the `started` event only
once. Once a task created from a chat approval answers an approved action, the
checkpoint is deleted before the connector call; a restart during that call
never runs it again and marks execution `unknown`. Canceling a task writes
`canceled` first, cancels a pending approval and skips an approved-but-not-
started action in the same transaction, deletes its checkpoint, and only then
aborts its run, so a late provider reply cannot overwrite it. On startup,
running tasks with a checkpoint go back to `queued` and resume, other running
tasks fail as `interrupted` and never re-run, running executions become
`unknown`, and `waiting_approval` tasks and pending approvals survive. On
shutdown running tasks with a checkpoint go back to `queued`, the rest fail as
`interrupted` and streams close, while queued tasks stay queued. Chat turns get
`create_task`, `list_tasks`, `get_task` and `cancel_task`. These run outside
the transaction that records the call in the chat history, because a rollback
there could not take back an event already sent or work already scheduled.

**Routines.** Migration 10 adds `routines`, `routine_runs` and an additive
`tasks.routine_id` foreign key (`ON DELETE SET NULL`) without touching data
from earlier migrations. A routine belongs to one bot, stores a prompt, a
schedule type (`cron` or `interval`), time zone, enabled flag and next run,
with SQLite `CHECK` constraints tying the schedule columns together and a
unique `(routine_id, scheduled_for)` partial index so one scheduled slot can
only run once. Deleting a routine cascades its runs and sets its tasks'
`routine_id` to null; deleting a task sets a run's `task_id` to null, keeping
the history. `TaskRunner` keeps `routine_runs` in sync in the same transaction
as every task state change: claim starts it, waiting for approval pauses it,
requeueing returns it to queued, and completion, failure or cancellation
stores the final status, summary, error message and completion time.

The dependency-free schedule engine parses five-field cron expressions
(`minute hour dayOfMonth month dayOfWeek`) with wildcards, steps, ranges,
lists, case-insensitive month and weekday names, Sunday `0`/`7`, and Vixie
DOM/DOW OR semantics when both day fields are restricted. It enforces a
15-minute minimum gap within an hour and across hour and midnight boundaries.
Cron wall-clock times are resolved through cached `Intl.DateTimeFormat` parts:
fall-back ambiguous times resolve to their earliest UTC instant so each
scheduled local time fires at most once that day, spring-forward gaps resolve
by a minute-precision binary search to the transition instant, and impossible
dates (such as 31 February) are refused when saved. `nextCronRunAfter` searches
up to 8 years forward; intervals advance by exact minutes from an anchor slot
or, on create/enable/edit, from the current time.

`RoutineScheduler` starts in `recoverTasks()` and runs an unref'd 15-second
tick (deterministically callable in tests). Each due routine is processed in
an `IMMEDIATE` transaction that re-reads the row, computes the next slot
strictly after now, and either creates a task plus a queued run, records one
skipped run with `still_running` while a queued/running/waiting_approval task
exists for that routine, or records `server_offline` when the slot is more
than 5 minutes late. Startup recovery records one `server_offline` skip for
every overdue routine and advances past now instead of catching up; repeated
ticks at the same timestamp cannot duplicate a slot. Because every run creates
a normal task, approval modes and checkpoints apply unchanged: read-only tools
run directly, gated tools move both the task and its `routine_runs` row to
`waiting_approval`, surface an approval card, and complete or cancel the run
when answered. Task deletion emits `task.deleted` on task event streams.

**Groundwork tables.** `vault_items` (encrypted secrets — values are always
encrypted before they reach the table), `audit_log` (append-only) and
`sandboxes`/`sandbox_events` exist in the schema but no code uses them yet;
their features arrive in later PRs. The Phase 3 sandbox server wiring keeps its
lifecycle state in memory and does not read or write those tables.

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

The + menu in the message field opens the camera, the photo grid, the
document picker or the connectors list in one panel. Pictures and files are
staged in `ChatModel` and appear as removable previews above the message text,
so a message can carry attachments without text. Uploads go to
`/v1/attachments` when the message is sent and stay staged until the server has
stored them. Pictures in other formats are sent as JPEG, camera pictures are
cropped to the chosen format, and PDFs are marked as unreadable for now. The
transcript lists attachments by name and size. There is no attachment viewer
yet. On macOS, the + button opens a multi-select file picker, files and images
can be dropped onto the chat area, and pasting an image from the clipboard
stages it without affecting normal text paste.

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

`ProvidersModel` loads `GET /v1/providers` and `GET /v1/providers/detected`
for the connected server and backs the provider screens in settings and setup.
`ProviderSetupModel` drives the guided setup flow: choosing a saved, detected,
preset or custom provider, checking the settings with `POST /v1/providers/test`
before anything is saved, picking a listed model (or typing a model ID), and
only then saving the provider and switching the assistant. Presets and
detection come from the server; older servers fall back to entering the
address and model without a check. The API key stays only in the setup model's
memory, never on the device, and is kept out of logs, problem texts and
accessibility labels. Managed providers can be added, edited and deleted from
the app when the server allows it, and saving a changed key, removed key or
changed address checks it first. Config providers are read-only there. When the
server asks for an admin token, the owner enters it and the app keeps it in
the keychain, per server address, never in `UserDefaults`. Provider logos
belong to their owners and are used only to identify the providers; their
notices ship with the app as `ThirdPartyNotices.txt`.

`PagesModel` reads `/v1/pages` for the assistant's bot when the Pages tab
opens and fetches the content when a page is opened; JSON and HTML pages are
shown as plain text and never run. `PageEditor` owns the editing session for a
page: the owner can change a Markdown title and text with a small formatting
toolbar, save with a version check, keep their text or the other version when a
conflict appears, delete the page, and restore an older version from history
with an Undo banner. Unsaved edits make `NavigationModel` ask before leaving
the page, and every restore or save creates a new version in the history.

`ConnectorsModel` reads `GET /v1/connectors` when the Connectors tab appears
and lists those connectors in a Connected card above the cards for services that
are not connected or need a sign-in page, with a catalogue logo when the name,
id or server host matches. It never refreshes connections by itself, since a refresh counts as a
write. Adding, changing, deleting and refreshing are in the model with the same
admin token as providers, and connector approval modes are changed with a PATCH
that carries only `approval` (config connectors accept that change too). The
Connectors screen has a `+` in both shell headers; tapping a connected
connector opens a sheet with its status, error, enable switch, approval menu,
tools, check, edit and remove pages, while unconnected presets open the add
flow directly at its details page. The add flow validates the address and key,
sends presets over streamable HTTP with `Authorization: Bearer`, handles a
created connector with an error status without creating it twice, and adopts a
lost-but-created connector when the reload shows one new matching address.
`ConnectorEditDraft` builds only the changed fields of a PATCH, keeps other
headers, and asks for the key again when the address moves to another origin.
Connector keys are never stored on the device; only the admin token is, in the
keychain. An older server that does not send `approval` never asks first: the app
says so (`Connector.supportsApproval`), hides the setting and never sends it.

`TasksModel` reads `/v1/tasks` for the assistant's bot. It follows
`/v1/tasks/events` while the Tasks tab is open and one task's own stream while
its detail is open. It opens the stream before fetching and fetches again
after a reconnect. Leaving a screen closes only the connection, not the task.
The model can create, cancel, delete, clear finished tasks, filter and follow
task deletions, and tells the routines model when a routine's task changes.

`RoutinesModel` reads `/v1/routines` for the assistant's bot and loads a
routine with its recent runs. The Tasks tab shows working tasks, up to three
routines with their next run, and finished tasks; routines open a detail view
with last runs (including skipped ones), failure counts and edit/delete
controls. The shared new-task sheet builds schedules with a plain-English
sentence builder (intervals, weekdays, monthly day, time, time zone and an
optional cron line) and previews the next run dates using the same five-field
cron parser and time-zone/DST rules as the server. Each enabled routine has a
white switch, and running a routine now creates a normal task whose result
opens in the task detail.

The connector catalogue is in the app; it shows no sample data as real. Known
servers show their logo tile, while other servers show the first letter of
their name. Sign-in services show a small sheet explaining that Taps cannot
open such a sign-in page yet. The connector logos belong to their owners and
are used only to identify the listed services.

`ApprovalsModel` lists pending approvals for the assistant, follows approval
events on the task stream while the shell is on screen and answers cards
(one-tap only for a normal, uncut action; permanent, choice, cut and unknown
cards open a sheet where closing or swiping never answers). Approval cards sit
above the chat composer and in Tasks, an answered card leaves one record line
in the chat, and answered ids never come back from a late list reply
or event. Connector rows carry their approval mode (`changes` by default) and
the app can change it for managed and config connectors without reconnecting.

`PageExporter` in `apple/Core/Export` turns a page into Markdown, a standalone
escaped HTML5 document, or a CoreGraphics/CoreText PDF, and `ChatExporter` turns
messages into a sanitized Markdown transcript with role headings, attachment
names and sizes, and concise approval records while omitting internal blocks.
Pages export from the page header menu, and chats export from the chat
header menu, using native share sheets on iOS and a save panel or share link on
macOS, with clipboard copy for Markdown and transcripts. Chat export first loads
every older message page through the `before` cursor so the transcript covers
the full conversation rather than only the scrolled window. The macOS sandbox
entitlement for user-selected files is read-write so the save panel can write
exported files while attachments remain readable.
