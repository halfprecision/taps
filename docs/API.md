# HTTP API

The server listens on `TAPS_HOST` / `TAPS_PORT` (default `127.0.0.1:8787`).

**There is no sign-in yet.** Anyone who can reach the port can read and write
everything. Keep the server on a loopback address or a trusted private network
until authentication lands.

All `/v1` bodies are JSON (`Content-Type: application/json`) and all shapes are
camelCase. Errors are always:

```json
{ "error": "<code>", "message": "<sentence>" }
```

| Status | Code | Meaning |
| --- | --- | --- |
| 400 | `invalid_json` | The body is not valid JSON. |
| 400 | `invalid_request` | A field is missing, mistyped, out of range, or unknown. |
| 404 | `not_found` | Unknown id or unknown `/v1` path (any method). |
| 405 | `method_not_allowed` | Known path, wrong method; see the `Allow` header. |
| 409 | `turn_in_progress` | The chat already has a running turn. |
| 413 | `payload_too_large` | Body over 1 MiB. The response body may be empty, so rely on the status. |
| 415 | `unsupported_media_type` | Body routes need `application/json`. |
| 500 | `internal_error` | Unexpected failure; details are logged server-side only. |
| 503 | `shutting_down` | The server is shutting down and refuses new turns. |

## Routes

| Route | Result |
| --- | --- |
| `GET /health` | `{status, version, uptimeSeconds}` (also `HEAD`). |
| `GET /v1/providers` | `{providers: [Provider]}` — the registered provider drivers with name, kind, availability and capabilities. |
| `GET /v1/bots` | `{bots}` — oldest first. |
| `POST /v1/bots` `{name, instructions?, provider, model}` | 201 `{bot}`. `provider` must be registered and available. |
| `GET /v1/bots/:id` | `{bot}`. |
| `PATCH /v1/bots/:id` | `{bot}` — any subset of `name`, `instructions`, `provider`, `model`; at least one field. |
| `GET /v1/chats?botId=` | `{chats}` — most recently active first; `botId` filters. |
| `POST /v1/chats` `{botId, title?}` | 201 `{chat}`; unknown bot → 404. |
| `GET /v1/chats/:id` | `{chat}`. |
| `PATCH /v1/chats/:id` `{title}` | `{chat}`. A new title does not change `updatedAt`, which is the last activity. |
| `GET /v1/chats/:id/messages?limit=&before=` | `{messages, nextBefore}` — see below. |
| `POST /v1/chats/:id/messages` `{text}` | 200 `text/event-stream` — runs a turn, see below. |
| `GET /v1/memories?botId=&path=&q=&limit=` | `{memories}` — see Memory below. |
| `POST /v1/memories` `{botId, path, title, body}` | 201 `{memory}`; `botId` is a bot id or `null` for a shared memory. Unknown bot → 404. |
| `GET /v1/memories/:id` | `{memory}`. |
| `PATCH /v1/memories/:id` | `{memory}` — any of `path`, `title`, `body`; at least one field. |
| `DELETE /v1/memories/:id` | 204, empty body. Permanent. |

Field limits (checked after trimming): name 1–100, title 0–200, provider/model
1–200, instructions 0–50000, message text 1–32000 and not blank (stored
untrimmed). Memory path 1–8 segments (each `[a-z0-9][a-z0-9_-]{0,63}`),
at most 200 characters; memory title 1–200, body 1–4000, search query `q`
1–500. Unknown body fields are rejected.

## Shapes

```ts
Provider = {
  id, name,
  kind: "chat-completions" | "codex-cli" | "claude-cli" | "vibe-cli",
  available: boolean,
  capabilities: { toolCalls: "native" | "structured" | "prompt", streaming: boolean }
}
Bot   = { id, name, instructions, provider, model, createdAt, updatedAt }
Chat  = { id, botId, title, createdAt, updatedAt }
Memory = { id, botId: string | null, path, title, body, createdAt, updatedAt }
Message = {
  id, chatId, turnId, seq, role: "user" | "assistant",
  status: "streaming" | "complete" | "failed" | "aborted",
  blocks: Block[], createdAt, completedAt,
  turn?: { id, status, error: { code, message } | null }   // user messages only
}
Block =
  | { type: "text", text }
  | { type: "tool_call", callId, name, arguments }
  | { type: "tool_result", callId, name, ok, output }
  | { type: "status", state: "info" | "working" | "done" | "error", text }
  | { type: "approval", approvalId, title, state: "pending" | "approved" | "denied" }
```

`status` and `approval` blocks are validated and storable but nothing produces
them yet. Internal messages (tool bookkeeping) are never exposed.

## Providers

`GET /v1/providers` never includes URLs, commands, paths, arguments,
environment variable names or keys. A provider entry is available when the
server can use it: chat-completions providers are always available, while a
command-line provider is available only when its configured command resolves
to an executable regular file (an absolute path, or a bare name found on the
server's `PATH`). Availability is checked on every `GET /v1/providers` and
when a bot is created or changed, so it can change while the server runs.

`POST /v1/bots` requires a registered, available `provider`; an unknown one
gets 400 `invalid_request` `Unknown provider "<id>".`, an unavailable one gets
400 `invalid_request` `Provider "<id>" is not available.`. `PATCH /v1/bots/:id`
checks the provider only when `provider` is in the body, so renaming a bot
whose configured provider is currently unavailable still works.

To switch a bot's provider, send `PATCH /v1/bots/:id` with the new `provider`
and, if the new program needs one, the matching `model`. The next turn uses the
new provider; existing chats and messages are kept.

## Memory

Long-term memories are nodes in a path tree. Several nodes may share a path.
Paths are 1–8 `/`-joined segments, each matching `[a-z0-9][a-z0-9_-]{0,63}`,
at most 200 characters in total, with no leading, trailing or double slash.
They are never lowercased or repaired: bad input is refused. Title and body are
trimmed and limited to 200 and 4000 characters; a body is replaced whole by an
update.

`botId: null` means the memory is shared by all bots; a bot's own nodes have
its `botId`. `POST /v1/memories` requires `botId` explicitly (a string or
`null`). `GET /v1/memories` without `botId` returns every bot's memories;
with `botId` it returns that bot's own plus shared ones. `PATCH` takes any
subset of `path`, `title`, `body` and sets `updatedAt` to now; `botId` never
changes. `DELETE` is permanent: it removes the node and its search index
entries.

On `GET /v1/memories`, `path` is either a path for exactly that path (for
example `world`), or the same path with one trailing slash for every node
below it (for example `world/`, which excludes `world` itself). Empty query
parameters count as absent. `q` searches with all words required and returns
best matches first; without `q` memories come newest updated first. `limit` is
1–200 (default 50). At most 200 memories come back per request and there is no
paging yet. Bad `path`, `q` over 500 characters, a bad `limit`, unknown or
mistyped fields → 400 `invalid_request`; an unknown id or `POST` bot → 404;
wrong methods → 405 with `Allow`.

## Listing messages

`GET /v1/chats/:id/messages` returns **visible** messages only, ascending `seq`.
`limit` is 1–200 (default 50). Without `before` you get the newest page;
`before` is an exclusive `seq`. `nextBefore` is the `seq` to pass for the next
older page, or `null` when the page is the oldest. User messages carry their
`turn`, so a client reading history can see that a turn failed.

## Sending a message (SSE)

`POST /v1/chats/:id/messages` with `{ "text": "..." }` validates everything
first (bad requests get JSON errors, not a stream), then runs a turn and
streams it as Server-Sent Events:

- Headers: `Content-Type: text/event-stream; charset=utf-8`,
  `Cache-Control: no-store`, `X-Accel-Buffering: no`.
- Each event: `id: <1,2,3…>`, `event: <type>`, `data: <one-line JSON>` (the JSON
  repeats `type`), then a blank line. A `: ping` comment is sent every 15 s.
- The stream closes after `turn.completed` or `turn.failed`.

```
turn.started      {turnId, chatId, message}   message = the stored user message
message.started   {turnId, message}           blocks: []
block.started     {turnId, messageId, index, block}
block.delta       {turnId, messageId, index, delta: {type: "text", text}}
block.completed   {turnId, messageId, index, block}
message.completed {turnId, message}           authoritative, replaces the deltas
message.failed    {turnId, message, error}
turn.completed    {turnId}
turn.failed       {turnId, error: {code, message}}
```

Example stream for one user message and one assistant reply:

```
id: 1
event: turn.started
data: {"type":"turn.started","turnId":"t1","chatId":"c1","message":{...user message...}}

id: 2
event: message.started
data: {"type":"message.started","turnId":"t1","message":{...assistant message, blocks: []...}}

id: 3
event: block.started
data: {"type":"block.started","turnId":"t1","messageId":"m2","index":0,"block":{"type":"text","text":""}}

id: 4
event: block.delta
data: {"type":"block.delta","turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"Hel"}}

id: 5
event: block.delta
data: {"type":"block.delta","turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"lo"}}

id: 6
event: block.completed
data: {"type":"block.completed","turnId":"t1","messageId":"m2","index":0,"block":{"type":"text","text":"Hello"}}

id: 7
event: message.completed
data: {"type":"message.completed","turnId":"t1","message":{...status "complete", blocks [{type:"text","text":"Hello"}]...}}

id: 8
event: turn.completed
data: {"type":"turn.completed","turnId":"t1"}
```

**Disconnecting aborts the turn.** If the client closes the connection (or
cancels the stream), the in-flight turn is aborted: streaming messages are
stored as `aborted` with their partial text and the turn ends `aborted`. Read
the message history afterwards to see what was stored; the chat can be used
again immediately. Provider failures are not HTTP errors — the stream stays
200 and ends with `turn.failed`, and the failed state is visible in history.

## Turns and the send_message tool

The model reaches the user **only** through the `send_message` tool. Any plain
text the model writes alongside its tool calls is private working text: never
stored, never streamed, never logged. A reply whose calls are all valid
`send_message` calls completes the turn; anything else (unknown tools, invalid
arguments) is fed back to the model as a tool result and the turn continues,
up to 8 provider calls per turn.

Two memory tools, `recall_memory` and `update_memory`, search and change the
model's long-term memory. Their calls and results are recorded in an internal
message that is never returned by the message API and never shown on the
event stream. A memory call never ends the turn, even beside a valid
`send_message` call: the tool result goes back to the model and it keeps
working within the same step limit. The system prompt for every provider call
includes a bounded list of rules, profile facts and active workstreams, so a
memory written in one step is visible in the next step's prompt.
