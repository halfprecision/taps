# HTTP API

The server listens on `TAPS_HOST` / `TAPS_PORT` (default `127.0.0.1:8787`).

**There is no sign-in yet.** Anyone who can reach the port can read and write
everything. Keep the server on a loopback address or a trusted private network
until authentication lands. Without `TAPS_ADMIN_TOKEN`, anyone who can reach
the port can also add, change and delete managed providers and connectors. The
admin token protects provider and connector changes and every `/v1/memory`
request, not chats or legacy `/v1/memories`, and it travels in clear text over
plain `http`.

Most `/v1` bodies are JSON (`Content-Type: application/json`); uploads to
`/v1/attachments` are raw or `multipart/form-data` instead (see Attachments).
All shapes are camelCase. Errors are always:

```json
{ "error": "<code>", "message": "<sentence>" }
```

| Status | Code | Meaning |
| --- | --- | --- |
| 400 | `invalid_json` | The body is not valid JSON. |
| 400 | `invalid_request` | A field is missing, mistyped, out of range, or unknown. |
| 400 | `api_key_required` | A provider with a saved key was pointed at a new server without a key. |
| 400 | `headers_required` | A connector with saved headers was pointed at a new server without naming those headers again. |
| 401 | `admin_token_required` | The server needs an admin token for provider/connector changes or `/v1/memory`; carries `WWW-Authenticate: Bearer`. |
| 401 | `admin_token_invalid` | The presented admin token is wrong; carries `WWW-Authenticate: Bearer`. |
| 403 | `cli_providers_disabled` | Command-line providers are not allowed on this server. |
| 403 | `config_readonly` | Provider and connector settings are read-only on this server. |
| 403 | `connector_read_only` | The connector is set in the server's configuration file. |
| 403 | `stdio_connectors_disabled` | Local command connectors are not allowed on this server. |
| 404 | `not_found` | Unknown id or unknown `/v1` path (any method). |
| 405 | `method_not_allowed` | Known path, wrong method; see the `Allow` header. |
| 409 | `attachment_in_use` | The attachment is linked to a message and cannot be deleted. |
| 409 | `turn_in_progress` | The chat already has a running turn. |
| 409 | `provider_in_use` | A provider is used by a bot or answering a turn, or a background task is using it. |
| 409 | `provider_read_only` | A provider is set in the server's configuration file. |
| 409 | `provider_exists` | That command-line provider is already added. |
| 409 | `too_many_providers` | The server already stores the maximum number of managed providers. |
| 409 | `connector_exists` | A connector with that id already exists. |
| 409 | `connector_disabled` | The connector is turned off and cannot be refreshed. |
| 409 | `too_many_connectors` | The server already stores the maximum number of managed connectors. |
| 409 | `task_finished` | The task has already finished and cannot be canceled. |
| 409 | `task_active` | The task has not finished yet and cannot be deleted. |
| 409 | `too_many_routines` | The bot already has the maximum of 100 routines. |
| 409 | `approval_answered` | This approval was already answered. |
| 409 | `approval_expired` | This approval has expired. |
| 409 | `approval_canceled` | This approval was canceled. |
| 409 | `duplicate_memory` | An active memory with the same path, normalized title and body already exists in that scope. |
| 409 | `invalid_state` | The memory is archived when it must be active, or active when it must be archived. |
| 409 | `version_conflict` | The page is not at `expectedVersion`; see Pages. |
| 413 | `payload_too_large` | Body over the limit for the route. JSON bodies are limited to 1 MiB; uploads have their own limits below. A body far over the limit may get an empty response body, so rely on the status. |
| 415 | `unsupported_media_type` | JSON body routes need `application/json`. Upload routes accept any media type. |
| 429 | `too_many_checks` | More than four provider checks are running at once. |
| 500 | `internal_error` | Unexpected failure; details are logged server-side only. |
| 503 | `shutting_down` | The server is shutting down and refuses new turns and tasks. |

## Routes

| Route | Result |
| --- | --- |
| `GET /health` | `{status, version, uptimeSeconds}` (also `HEAD`). |
| `GET /v1/providers` | `{providers, presets, canManageProviders, requiresAdminToken, cliProviders}` — configured and managed providers, see Providers below. |
| `POST /v1/providers` | 201 `{provider}` — add a managed provider. |
| `GET /v1/providers/detected` | `{detected}` — providers found on the server, see Setting up a provider. |
| `POST /v1/providers/test` | 200 — test provider settings without saving them, see Setting up a provider. |
| `PATCH /v1/providers/:id` | `{provider}` — change a managed provider; at least one field. |
| `DELETE /v1/providers/:id` | 204, empty body. Refused while a bot, a running turn or a running background task uses the provider. |
| `GET /v1/connectors` | `{connectors, canManageConnectors, requiresAdminToken, stdioConnectorsAllowed}` — configured and managed MCP connectors; never connects. |
| `POST /v1/connectors` | 201 `{connector}` — add a managed connector. When enabled, waits for its first connection attempt; a failed attempt is still 201 with `status: "error"`. |
| `PATCH /v1/connectors/:id` | `{connector}` — change a managed connector; at least one field. Waits for the connection when it reconnects. |
| `DELETE /v1/connectors/:id` | 204, empty body. Closes the connection. |
| `POST /v1/connectors/:id/refresh` | 200 `{connector}` — close the connection and connect again; works for config connectors too. Failure to connect is still 200 with `status: "error"`. |
| `GET /v1/bots` | `{bots}` — oldest first. |
| `POST /v1/bots` `{name, instructions?, provider, model}` | 201 `{bot}`. `provider` must be registered and available. |
| `GET /v1/bots/:id` | `{bot}`. |
| `PATCH /v1/bots/:id` | `{bot}` — any subset of `name`, `instructions`, `provider`, `model`; at least one field. |
| `GET /v1/chats?botId=` | `{chats}` — most recently active first; `botId` filters. |
| `POST /v1/chats` `{botId, title?}` | 201 `{chat}`; unknown bot → 404. |
| `GET /v1/chats/:id` | `{chat}`. |
| `PATCH /v1/chats/:id` `{title}` | `{chat}`. A new title does not change `updatedAt`, which is the last activity. |
| `GET /v1/chats/:id/messages?limit=&before=` | `{messages, nextBefore}` — see below. |
| `POST /v1/chats/:id/messages` `{text?, attachmentIds?}` | 200 `text/event-stream` — runs a turn, see below. |
| `POST /v1/attachments?chatId=` | 201 `{attachment}` — raw or multipart upload, see Attachments. |
| `GET /v1/attachments/:id` | The file bytes with `Content-Type`, `Content-Length`, `X-Content-Type-Options: nosniff` and `Content-Disposition`. |
| `DELETE /v1/attachments/:id` | 204, empty body. 409 `attachment_in_use` when linked to a message. |
| `GET /v1/memories?botId=&path=&q=&limit=` | `{memories}` — v1 memory list, see Memory below. |
| `POST /v1/memories` `{botId, path, title, body}` | 201 `{memory}`; `botId` is a bot id or `null` for a shared memory. Unknown bot → 404. |
| `GET /v1/memories/:id` | `{memory}`. |
| `PATCH /v1/memories/:id` | `{memory}` — any of `path`, `title`, `body`; at least one field. |
| `DELETE /v1/memories/:id` | 204, empty body. Permanent. |
| `GET /v1/memory?botId=&scope=&status=&confidence=&path=&q=&includeExpired=&limit=` | `{memories}` — v2 memory list, see Memory below. |
| `POST /v1/memory` `{botId, path, title, body, expiresAt?}` | 201 `{memory}`; v2 shape. Unknown bot → 404, duplicate → 409 `duplicate_memory`. |
| `GET /v1/memory/settings?botId=` | `{settings}` — effective global or bot memory settings. |
| `PATCH /v1/memory/settings?botId=` | `{settings}` — change settings; `botId` may also be in the body. |
| `GET /v1/memory/export?botId=&includeArchived=&includeShared=` | `{version, exportedAt, botId, settings, memories}` — JSON export. |
| `POST /v1/memory/import` `{botId?, memories}` | `{imported, memories}` — transactional import; accepts export JSON directly. |
| `GET /v1/memory/:id?botId=` | `{memory}` — v2 shape; bot isolation enforced when `botId` is given. |
| `PATCH /v1/memory/:id?botId=` | `{memory}` — any of `path`, `title`, `body`, `expiresAt`; archives the old version as superseded. |
| `POST /v1/memory/:id/confirm?botId=` | `{memory}` — mark confirmed. |
| `POST /v1/memory/:id/archive?botId=` | `{memory}` — archive with reason `manual`. |
| `POST /v1/memory/:id/restore?botId=` | `{memory}` — restore an archived memory. |
| `DELETE /v1/memory/:id?botId=` | 204, empty body. Permanent forget with tombstones. |
| `GET /v1/tasks?status=&botId=&chatId=&routineId=&limit=` | `{tasks}` — newest first, see Tasks below. |
| `POST /v1/tasks` `{botId, title, prompt, chatId?}` | 201 `{task}`; `chatId` is a chat id or `null`. |
| `GET /v1/tasks/events?botId=&chatId=` | 200 `text/event-stream` — all matching task events; stays open. |
| `GET /v1/tasks/:id` | `{task, events}` — newest 200 events, ascending. |
| `DELETE /v1/tasks/:id` | 204, empty body. Finished tasks only; unfinished → 409 `task_active`. |
| `POST /v1/tasks/:id/cancel` | 200 `{task}`; no body needed. Unknown → 404, finished → 409 `task_finished`. |
| `GET /v1/tasks/:id/events` | 200 `text/event-stream` — one task, starting with its current state. |
| `GET /v1/approvals?status=&botId=&chatId=&taskId=&limit=` | `{approvals}` — see Approvals below. |
| `GET /v1/approvals/:id` | `{approval}` with `arguments` for actions. |
| `POST /v1/approvals/:id/answer` `{decision, optionId?}` | `{approval}` — approve or deny a pending approval. |
| `POST /v1/approvals/:id/cancel` | `{approval}` — cancel a pending approval. |
| `GET /v1/pages?botId=&chatId=&q=&limit=` | `{pages}` — newest updated first, see Pages below. |
| `POST /v1/pages` `{botId, title, content, chatId?, summary?, contentType?}` | 201 `{page}`; `chatId` is a chat id or `null`. |
| `GET /v1/pages/:id` | `{page}`. |
| `PATCH /v1/pages/:id` `{title?, summary?, contentType?, content?, expectedVersion?}` | `{page}` — at least one content field; every accepted patch is one new version. |
| `DELETE /v1/pages/:id` | 204, empty body. Removes the page and its revisions. |
| `GET /v1/pages/:id/revisions?limit=&before=` | `{revisions}` — newest version first, without content. |
| `GET /v1/pages/:id/revisions/:version` | `{revision}` with content. |
| `GET /v1/routines?botId=&limit=` | `{routines}` — enabled first, then next run, see Routines below. |
| `POST /v1/routines` `{botId, title, prompt, schedule, timeZone, enabled?}` | 201 `{routine}`. |
| `GET /v1/routines/:id` | `{routine}`. |
| `PATCH /v1/routines/:id` | `{routine}` — any subset of `title`, `prompt`, `schedule`, `timeZone`, `enabled`; at least one field. |
| `DELETE /v1/routines/:id` | 204, empty body. Removes its runs and keeps its tasks with `routineId: null`. |
| `POST /v1/routines/:id/run` | 201 `{task}` — start one manual run now; no body needed. |
| `GET /v1/routines/:id/runs?limit=` | `{runs}` — newest first. |

Field limits (checked after trimming): name 1–100, title 0–200, provider/model
1–200, instructions 0–50000, message text 1–32000 and not blank (stored
untrimmed). With attachments, message text may be absent, empty or blank and
is at most 32000 characters when present. `attachmentIds` is 1–10 distinct
non-blank strings; `[]` counts as absent. Memory path 1–8 segments (each
`[a-z0-9][a-z0-9_-]{0,63}`), at most 200 characters; memory title 1–200,
body 1–4000, search query `q` 1–500. Task title 1–200, prompt 1–32000,
summary 1–500. Routine title 1–200, prompt 1–32000, `everyMinutes` a
whole number 15–43200, cron expression 1–100 after trimming, time zone
1–100 with no whitespace. Page title 1–200, summary 0–500, content 0–200000 (stored
untrimmed), search query `q` 1–500, `contentType` one of `markdown`,
`json-blocks`, `html-sandbox`, `expectedVersion` a safe integer of at least 1;
page text fields reject NUL characters. Unknown body fields are rejected.

## Shapes

```ts
Provider =
  | {
      id, name,
      kind: "chat-completions" | "codex-cli" | "claude-cli" | "vibe-cli",
      available: boolean,
      capabilities: { toolCalls: "native" | "structured" | "prompt", streaming: boolean },
      preset: string | null,
      source: "config"
    }
  | {
      id, name,
      kind: "chat-completions" | "codex-cli" | "claude-cli" | "vibe-cli",
      available: boolean,
      capabilities: { toolCalls: "native" | "structured" | "prompt", streaming: boolean },
      preset: string | null,
      source: "managed",
      enabled: boolean,
      defaultModel: string | null,
      // chat-completions only:
      baseUrl: string,
      hasApiKey: boolean,
      apiKeyPreview: string | null
    }
ProviderPreset = {
  id: string, name: string, kind: "chat-completions",
  baseUrl: string, key: "required" | "none", keyUrl: string | null
}
ProviderModel = { id: string, name: string }
CommandProvider = { kind: "codex-cli" | "claude-cli" | "vibe-cli", name: string, available: boolean }
ProviderListing = {
  providers: Provider[],
  presets: ProviderPreset[],
  canManageProviders: boolean,
  requiresAdminToken: boolean,
  cliProviders: CommandProvider[]
}
DetectedProvider = {
  id: string, kind: "chat-completions" | "codex-cli" | "claude-cli" | "vibe-cli",
  preset: string | null, name: string, baseUrl: string | null,
  state: "ready" | "unverified" | "needs_step" | "not_allowed",
  reason: "signed_out" | "command_missing" | "no_models" | "cli_disabled" | null,
  message: string | null,
  models: ProviderModel[], suggestedModel: string | null,
  providerId: string | null
}
ProviderTestSuccess = {
  ok: true, keyVerified: boolean, reply: "received" | "not_tested",
  models: ProviderModel[], suggestedModel: string | null, modelsTruncated: boolean
}
ProviderTestFailure = { ok: false, error: { code: string, message: string } }
ConnectorTool = { name, description, offeredAs, access: "read" | "change" | "permanent" }
ConnectorKeyPreview = { name, preview }
Connector =
  | {
      id, name,
      transport: "streamable-http" | "stdio",
      enabled: boolean,
      approval: "changes" | "always" | "never",
      source: "config",
      status: "connected" | "error" | "disabled" | "disconnected",
      lastError: string | null,
      tools: ConnectorTool[]
    }
  | {
      id, name,
      transport: "streamable-http",
      enabled: boolean, approval: "changes" | "always" | "never", source: "managed",
      status: "connected" | "error" | "disabled" | "disconnected",
      lastError: string | null, tools: ConnectorTool[],
      url: string, headers: ConnectorKeyPreview[],
      createdAt, updatedAt
    }
  | {
      id, name,
      transport: "stdio",
      enabled: boolean, approval: "changes" | "always" | "never", source: "managed",
      status: "connected" | "error" | "disabled" | "disconnected",
      lastError: string | null, tools: ConnectorTool[],
      command: string, args: string[], env: ConnectorKeyPreview[],
      createdAt, updatedAt
    }
ConnectorListing = {
  connectors: Connector[],
  canManageConnectors: boolean,
  requiresAdminToken: boolean,
  stdioConnectorsAllowed: boolean
}
Bot   = { id, name, instructions, provider, model, createdAt, updatedAt }
Chat  = { id, botId, title, createdAt, updatedAt }
Memory = { id, botId: string | null, path, title, body, createdAt, updatedAt }
MemoryV2 = {
  id, botId: string | null, path, title, body,
  status: "active" | "archived",
  confidence: "confirmed" | "inferred",
  provenance: {
    origin: "user" | "tool" | "auto" | "import",
    sourceChatId: string | null, sourceMessageId: string | null,
    sourceQuote: string | null
  },
  expiresAt: string | null, archivedAt: string | null,
  archiveReason: "manual" | "expired" | "duplicate" | "superseded" | "obsolete" | "contradicted" | "stale" | null,
  supersededBy: string | null, createdAt, updatedAt
}
MemorySettings = {
  scopeKey: "global" | string, botId: string | null,
  learningPaused: boolean, allowSensitive: boolean,
  memoryProvider: string | null, memoryModel: string | null,
  learningWatermark: string | null, generation: number,
  forgetGeneration: number, updatedAt: string | null
}
Attachment = {
  id, chatId: string | null, messageId: string | null,
  filename, mimeType, sizeBytes, sha256, createdAt
}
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
  | {
      type: "approval", approvalId, title,
      state: "pending" | "approved" | "denied",
      answeredAt?, outcome?: "expired", choice?
    }
  | { type: "image", attachmentId, mimeType, filename, sizeBytes }
  | { type: "file", attachmentId, mimeType, filename, sizeBytes }
Approval = {
  id, botId, chatId: string | null, taskId: string | null,
  kind: "action" | "choice", title, detail,
  facts: { label, value }[], factsCut: boolean,
  connectorId: string | null, connectorName: string | null, toolName: string | null,
  actionLabel, risk: "normal" | "permanent",
  options: { id, label, detail }[],
  recommendedOptionId: string | null, selectedOptionId: string | null,
  status: "pending" | "approved" | "denied" | "expired" | "canceled",
  execution: "none" | "ready" | "running" | "succeeded" | "failed" | "unknown" | "skipped",
  createdAt, expiresAt, answeredAt: string | null
}
TaskListItem = {
  id, botId, chatId: string | null, routineId: string | null, title,
  status: "queued" | "running" | "waiting_approval" | "completed" | "failed" | "canceled",
  summary: string | null, error: { code, message } | null,
  createdAt, updatedAt, startedAt: string | null, completedAt: string | null
}
Task = TaskListItem & { prompt, result: string | null }
RoutineSchedule =
  | { type: "cron", expression }
  | { type: "interval", everyMinutes }
RoutineRun = {
  id, routineId, taskId: string | null,
  trigger: "scheduled" | "manual",
  status: "queued" | "running" | "waiting_approval" | "completed" | "failed" | "canceled" | "skipped",
  scheduledFor: string | null, skipReason: "still_running" | "server_offline" | null,
  summary: string | null, errorMessage: string | null,
  startedAt, completedAt: string | null
}
Routine = {
  id, botId, title, prompt, schedule: RoutineSchedule, timeZone,
  enabled: boolean, nextRunAt: string | null, lastRun: RoutineRun | null,
  createdAt, updatedAt
}
TaskEventRecord = {
  id: number, taskId,
  type: "created" | "started" | "progress" | "completed" | "failed" | "canceled",
  message, createdAt
}
PageListItem = {
  id, botId, chatId: string | null, title, summary,
  contentType: "markdown" | "json-blocks" | "html-sandbox",
  version, createdAt, updatedAt
}
Page = PageListItem & { content }
PageRevisionListItem = {
  pageId, version, title, summary, contentType,
  author: "user" | "assistant", createdAt
}
PageRevision = PageRevisionListItem & { content }
```

`image` is used when the stored MIME type is one of the four image types
(`image/jpeg`, `image/png`, `image/webp`, `image/gif`), otherwise `file`.
`sizeBytes` is a non-negative safe integer. `approval` blocks are the record
lines written when an approval is approved, denied or expires; `answeredAt` is
present for answers, `outcome: "expired"` for expiry, and `choice` carries the
chosen option label for choice cards. `status` blocks are validated and
storable but nothing produces them yet. Older rows without the new optional
approval fields still parse. Internal messages (tool bookkeeping) are never
exposed.

## Attachments

Uploads are not JSON. `POST /v1/attachments` accepts either:

- `multipart/form-data` with exactly one file field named `file` (must be a
  file), an optional single string field `chatId`, and no other fields. The
  multipart body is limited to `TAPS_MAX_ATTACHMENT_BYTES + 64 KiB`.
- any other body as raw bytes limited to `TAPS_MAX_ATTACHMENT_BYTES` (default
  20 MiB, 20971520; `TAPS_MAX_ATTACHMENT_BYTES` is 1 to 104857600). The
  declared `Content-Type` is optional. The name comes from `X-Filename`, which
  is percent-decoded as UTF-8 and falls back to the raw header if decoding
  fails; without the header the name is `file`.

`?chatId=` works for both forms and blank counts as absent. If both the query
parameter and the multipart field are given and differ, the request is 400
`invalid_request`; an unknown chat is 404 `not_found`. A query `chatId` is
checked before the body is read. An empty file is 400 `invalid_request` "The
file is empty.". A file over the limit is 413 `payload_too_large` with a
message naming the limit in bytes. Uploads are accepted for slow connections
(the request timeout is raised to 120 seconds).

Names are reduced to a plain file name: path separators, `%2F`/`%5C`,
controls, line separators and bidi marks are removed, `..` and blanks become
`file`, and long names are capped at 200 code points while keeping a short
extension. The stored MIME type is chosen from the bytes, not from the client:
JPEG, PNG, GIF and WebP magic bytes win; otherwise an allowlisted type
(`text/plain`, `text/markdown`, `text/csv`, `application/json`,
`application/pdf`) is taken from the declared type or a known extension
(`.txt`, `.md`, `.markdown`, `.csv`, `.json`, `.pdf`), but text must have no
NUL and be valid UTF-8 and PDF must start with `%PDF-`. Everything else,
including HTML, SVG and a mislabelled image, is stored as
`application/octet-stream`. A client-chosen type is never served.

`attachment` in the response has no storage path. Files are stored under a
UUID name inside the attachments directory (`<data dir>/attachments`), so
unsent uploads stay on disk and in the database until deleted.
`GET /v1/attachments/:id` returns the stored bytes with the exact stored
`Content-Type`, the correct `Content-Length`, `X-Content-Type-Options:
nosniff`, and `Content-Disposition`: `inline` for the four image types and
`attachment` otherwise, with an ASCII fallback `filename` plus RFC 5987
`filename*=UTF-8''...`. A missing row or missing file on disk is 404.
`DELETE /v1/attachments/:id` returns 204 and removes the file and row; a file
already missing still succeeds, an unknown id is 404, and an attachment linked
to a message is 409 `attachment_in_use` ("The attachment belongs to a
message."). Wrong methods get 405 with `Allow` (`POST` on the collection;
`GET, DELETE` on an item).

The server-wide request body guard is `2 * TAPS_MAX_ATTACHMENT_BYTES + 1 MiB`;
handlers enforce the real limit so oversized requests get a JSON
`payload_too_large` error. JSON routes still enforce 1 MiB themselves and
return the same 413 JSON error over HTTP, including for chunked bodies without
`Content-Length`.

## Providers

`GET /v1/providers` returns every registered provider with `id`, `name`,
`kind`, `available`, `capabilities` and `source`, plus `preset`: the preset id
whose base URL has the same origin as the provider's URL (ignoring the path),
or `null` for unknown addresses, command-line providers and drivers without a
preset. Providers from environment variables or `TAPS_PROVIDERS_FILE` have
`source: "config"` and never include URLs, commands, paths, arguments,
environment variable names or keys. Managed providers have `source: "managed"`
and add `enabled`, `defaultModel`, and for `chat-completions` only `baseUrl`,
`hasApiKey` and `apiKeyPreview` (`null` without a key; for keys of at least 16
characters the first 3 and last 4 characters, otherwise just `...`). Created
and updated provider responses carry the same `preset`. Managed command-line
providers do not carry `baseUrl`, `hasApiKey` or `apiKeyPreview`. Drivers
without `describe` return just `{ id, preset: null, source: "config" }`. Config
entries come first, then managed ones in insertion order.

The listing also has `presets`: the offered provider presets (see Setting up a
provider below), or `[]` on a read-only server; `canManageProviders` (false
only when the server is read-only), `requiresAdminToken` (a token is set and
the server is not read-only) and `cliProviders`, which lists the three
command-line kinds with their default names and whether their command is on the
server's `PATH`; `cliProviders` is empty unless command-line providers are
allowed and the server is not read-only.

A provider entry is available when the server can use it: enabled
chat-completions providers are always available, while a command-line provider
is available only when its command resolves to an executable regular file (an
absolute path, or a bare name found on the server's `PATH`). A disabled
provider, and a command-line provider while command-line providers are not
allowed, is unavailable and fails any turn with `provider_rejected` `This
provider is turned off.` Availability is checked on every `GET /v1/providers`
and when a bot is created or changed, so it can change while the server runs.

`POST /v1/bots` requires a registered, available `provider`; an unknown one
gets 400 `invalid_request` `Unknown provider "<id>".`, an unavailable one gets
400 `invalid_request` `Provider "<id>" is not available.`. `PATCH /v1/bots/:id`
checks the provider only when `provider` is in the body, so renaming a bot
whose configured provider is currently unavailable still works.

To switch a bot's provider, send `PATCH /v1/bots/:id` with the new `provider`
and, if the new program needs one, the matching `model`. The next turn uses the
new provider; existing chats and messages are kept.

### Managing providers

Providers have two sources. `config` providers come from `TAPS_CHAT_API_URL` /
`TAPS_CHAT_API_KEY` and `TAPS_PROVIDERS_FILE`, are read-only over HTTP, and
win on an id clash (a stored row with the same id is ignored until the config
entry goes away). `managed` providers are stored in SQLite and set up from an
app or the API. `POST /v1/providers` makes one; `PATCH /v1/providers/:id`
changes one; `DELETE /v1/providers/:id` removes one. PATCH or DELETE on a
config id gets 409 `provider_read_only`; an unknown id gets 404. The server
makes the id from the name for chat-completions (lowercase letters and digits
with runs of other characters turned into `-`, at most 48 characters, `provider`
if empty), or uses the kind itself for command-line kinds, adding `-2`, `-3`,
and so on when taken, when the base is `chat-completions`, or when the id is
`detected` or `test`.

`POST /v1/providers` requires `kind`, one of `chat-completions`, `codex-cli`,
`claude-cli` or `vibe-cli`. Chat-completions fields are `name` (required,
1–100), `baseUrl` (required, 1–2000, an http or https URL without user info,
query or fragment), optional `apiKey`, `defaultModel` (1–200) and `enabled`
(default true). Command-line fields are `kind`, optional `name` (default from
the server), `defaultModel` and `enabled`. Any other field is refused with 400
`invalid_request`, including `command`, `args`, `extraArgs`, `passEnv`, `env`,
`timeoutSeconds`, `id`, and `baseUrl` or `apiKey` on a command-line provider.
`null` for `apiKey` or `defaultModel` counts as absent on POST. `apiKey` is
trimmed, 1–2000 characters of visible ASCII only, and error messages never
include it.

`PATCH /v1/providers/:id` accepts any subset of `name`, `defaultModel` (a
string, or `null` to clear), `enabled`, and for chat-completions `baseUrl` and
`apiKey` (a string replaces, `null` removes, omitted keeps). At least one field
is required. `kind` and `id` cannot change. A saved key is write-only: it never
appears in a response. Changing `baseUrl` to a different origin (scheme, host
and port) while `apiKey` is omitted gets 400 `api_key_required` `Enter the API
key again when you change the server of a provider.` so a saved key cannot be
sent to a new host; a path change on the same origin keeps the key. Adding an
`apiKey` with the new `baseUrl`, or removing the key with `null`, is accepted.
Changing `defaultModel` only changes what clients prefill; it changes no bot.

Command-line providers are off unless `TAPS_ALLOW_CLI_PROVIDERS` is on. While
off, creating one gets 403 `cli_providers_disabled` and turning one back on
gets the same 403; renaming, disabling and deleting still work. Only the
program's default command is used: nothing from the request or database
reaches the command, its arguments or its environment, and it runs with the
same fixed restrictions as a configured command-line provider. Creating one
needs its command installed on the server (else 400 `invalid_request` `That
command-line tool is not installed on the server.`), only one managed provider
of each command-line kind is allowed (else 409 `provider_exists`), and at most
32 managed providers can be stored (else 409 `too_many_providers`).

`DELETE /v1/providers/:id` returns 204. If a bot uses the provider it gets 409
`provider_in_use` with the number of bots and a request to switch them first;
with only a running turn it gets 409 `provider_in_use` `This provider is
answering right now. Try again in a moment.`; while a running background task
still uses the provider, it gets 409 `provider_in_use` `A background task is
using this provider. Try again when it has finished.`. Nothing changes on
refusal. Disabling a provider that is in use is allowed; its next turns fail
with the fixed `This provider is turned off.` message. Managed provider writes
take effect from the next model call.

Provider and connector changes are open when `TAPS_ADMIN_TOKEN` is unset. When
it is set, every `POST`, `PATCH` and `DELETE` on provider routes and every
`POST`, `PATCH`, `DELETE` and refresh on connector routes needs either
`Authorization: Bearer <token>` (scheme case-insensitive) or
`X-Taps-Admin-Token: <token>`; reads on those routes never need it, and every
`/v1/memory` request of any method needs a token too. A missing token header
gets 401 `admin_token_required` (the message says providers, connectors or
memory); a wrong one gets 401 `admin_token_invalid`, both with
`WWW-Authenticate: Bearer`. The token protects provider and connector changes
and `/v1/memory`, not chats or legacy `/v1/memories`, and travels in clear over
plain `http`, so keep the server on a trusted network.
`TAPS_CONFIG_READONLY=1` makes all provider and connector writes, including
connector refreshes, return 403 `config_readonly` even with the right token,
and hides command-line providers from the listing.

### Setting up a provider

`presets` in the provider listing are the offered chat-completions addresses:
`anthropic`, `deepseek`, `mistral`, `openrouter`, `xai`, `gemini` (all keys
required, each with a `keyUrl` where a key can be made) and `ollama` (no key,
for a local Ollama server at `http://127.0.0.1:11434/v1`). A preset matches on
exact scheme, host name and port, ignoring the path; look-alike hosts and plain
HTTP for HTTPS presets do not match. OpenAI (`https://api.openai.com`) is
recognised on entries but is not offered, because this driver cannot use its
newest models with tools yet.

`GET /v1/providers/detected` needs no admin token and returns `{detected}`:
providers found on the server, in the order Claude, Codex, Mistral Vibe, then
Ollama. Only what is found is included. Each entry has `id`, `kind`, `preset`,
`name`, `baseUrl` (Ollama only), `state`, `reason`, `message`, `models`,
`suggestedModel` and `providerId`. States are `ready`, `unverified`,
`needs_step` and `not_allowed`; reasons are `signed_out`, `command_missing`,
`no_models` and `cli_disabled`. Command-line programs are found on the server's
`PATH`. When command-line providers are turned off, a found program is reported
`not_allowed` and is not started. Claude and Codex sign-in status is checked;
Vibe is never started, and only the editor version (`vibe-acp`) is reported
`command_missing`. Ollama is probed on its local base URL; its absence or an
error leaves it out, and no models is `needs_step` with `no_models`. Detection
never returns account names, e-mail addresses, plans, paths or program output,
keeps the result for 15 seconds, and is always empty on a read-only server.
`providerId` is computed fresh on every request (not cached) and picks the
first matching registered provider: for a command-line kind the first one of
that kind, preferring an enabled managed one; for Ollama the first provider
whose address matches the Ollama preset. It is `null` when no provider has
been added yet.

`POST /v1/providers/test` checks settings without saving anything. It takes
one of three JSON bodies and refuses unknown fields:

- `{kind: "chat-completions", baseUrl, apiKey?, model?}` — `apiKey` may be a
  string or `null` (none).
- `{kind: "claude-cli" | "codex-cli" | "vibe-cli", model?}` — refused with 403
  `cli_providers_disabled` while command-line providers are off, and 400
  `invalid_request` when the command is missing, like creating one.
- `{providerId, apiKey?, baseUrl?, model?}` — tests a registered provider by
  id; `kind` is refused here, unknown ids are 404. `apiKey` omitted uses the
  saved key (for managed chat-completions providers), `null` tests without a
  key. `baseUrl` or `apiKey` on a config provider is 409 `provider_read_only`;
  on a command-line provider it is 400. A new origin with a saved key and no
  `apiKey` in the body is 400 `api_key_required`. Disabled saved providers can
  still be tested.

The check always answers 200 with either
`{ok: true, keyVerified, reply, models, suggestedModel, modelsTruncated}` or
`{ok: false, error: {code, message}}`; a failed check is not an HTTP error.
Without `model`, chat-completions endpoints list their models (`reply` is
`not_tested`) and command-line providers report sign-in state (`ready` gives
`keyVerified: true`; `unverified` gives `false`; `needs_step` becomes
`provider_auth` with its message). With `model`, the server makes one small
real call — the user message is `Reply with the single word OK.` and the
`send_message` tool is offered — which may cost a little on a paid provider.
A non-blank text delta or tool call counts as `reply: "received"` and stops
the stream; anything else is `model_not_usable`. `keyVerified` is `true` when
a key was sent to a known preset other than Ollama and the models list call
succeeded, or when a model call succeeded; otherwise it is `false` (for
example for a custom URL, Ollama, or a Claude sign-in that could not be
checked). Errors use the provider failure codes (`provider_auth`,
`provider_rate_limited`, `provider_rejected`, `provider_unavailable`,
`provider_timeout`, `provider_protocol`, `provider_unreachable`), except that
a `provider_rejected` answer with HTTP 402 becomes `provider_credit` (`The
provider asks for more credit.`), and `provider_rejected` or
`provider_protocol` during the model call becomes `model_not_usable`
(`This model can't be used with Taps. Choose another one.`). Upstream bodies,
keys and program output never appear in responses or logs. A model check has
45 seconds in total; client disconnects abort the upstream request or command.
At most four checks run at once; another gets 429 `too_many_checks` (`Too many
checks are running. Try again in a moment.`).

The paths `/v1/providers/detected` and `/v1/providers/test` accept only `GET`
and `POST` respectively; other methods get 405 with the matching `Allow`
(`PATCH` and `DELETE` still work when an older database already has a stored
provider with that id, and otherwise get 405). Provider ids `detected` and
`test` are never created for new providers.

## Connectors

MCP connectors give the assistant tools from Model Context Protocol servers,
either over Streamable HTTP or from a local stdio program. Each connector's
tools are offered to the model as `mcp__<id>__<tool>` and their description
starts with `[<connector name>] `. Names are sanitised; when characters change
or the name would exceed 64 characters, the tool part is cut and suffixed with
a hash of the original tool name. Calls are mapped back through a table, never
by parsing the offered name.

Sources are `config` (from `TAPS_MCP_CONNECTORS_FILE`, read-only over HTTP and
winning on an id clash; an ignored stored row with the same id logs one warning)
and `managed` (stored in the `mcp_connectors` table). Config connectors never
expose their URL, command, arguments, header names or environment names.
Managed connectors expose `url` and `args` in full — these are not secret —
plus header or env names with `preview` values made like `apiKeyPreview`
(first 3 and last 4 characters when at least 16 characters, otherwise `...`).
Header and env values are stored as plain text in the SQLite file (`0600`, like
provider keys) and are never returned or logged. Secrets belong in headers or
env, never in URLs or arguments.

Each connector has an `approval` mode: `changes` (default), `always` or `never`.
Tool annotations are only hints and the server classifies every tool as `read`,
`change` or `permanent`: a read-only, non-destructive tool without a final verb
is `read`; a non-destructive tool without final or publishing words is `change`;
missing, unknown or contradictory hints fall back to `permanent`. Final verbs
(`delete`, `remove`, `destroy`, `drop`, `purge`, `erase`, `wipe`, `send`, `pay`,
`purchase`, `buy`, `transfer`, `cancel`, `revoke`) and publishing words (`post`,
`publish`, `reply`, `forward`, `share`, `submit`, `merge`, `deploy`, `invite`,
`email`, `unsubscribe`, `archive`) never classify as `read`. Under `changes`
only `read` tools run directly; `always` asks before every tool; `never` skips
all approval questions and runs tools directly. Before any tool that needs
approval reaches the connector, the server returns an approval request instead
of calling it. Approved actions run later after re-checking that the connector
still exists, is enabled, its connection address is unchanged and it still
offers the tool. A change of only the approval mode never reconnects the
connector. Anyone who can reach the server can answer approvals (there is no
sign-in yet). Tool output is untrusted text. Local stdio programs run as the
server's user without a sandbox; they are refused unless
`TAPS_ALLOW_STDIO_MCP=1` is set. `TAPS_*` variables are never inherited by
stdio children; only the allowlisted environment, `passEnv` names from the
config file and the connector's own `env` are passed.

Statuses are `connected`, `error`, `disabled` and `disconnected`. `disabled`
means `enabled` is false, or the connector uses stdio while the gate is off
(then `lastError` is `Local command connectors are turned off on this server.`);
a disabled connector has no tools and is never started. `disconnected` means
not tried yet or its first attempt is in progress. `error` has a safe
`lastError` sentence and keeps any cached tools for display. After a failed
connection attempt, automatic attempts wait 30 seconds before retrying, while
tool calls and refresh retry at once; a connection lost during use is opened
again at the start of the next turn or task.
Connecting initializes, lists tools and sends `notifications/initialized`, with
a 15-second connect limit; tool calls default to 60 seconds
(`TAPS_MCP_CALL_TIMEOUT_SECONDS`, 1–600). A tool call that times out or is
aborted sends `notifications/cancelled` best effort; `initialize` is never
cancelled that way.

Limits: connector ids are 1–24 characters matching
`^[a-z0-9]+(?:[-_][a-z0-9]+)*$`; names 1–100 characters; URLs are http or
https without user info, query or fragment, 1–2000 characters (loopback and
private addresses are allowed on purpose); headers are at most 32, token names
up to 100 characters, duplicates ignoring case refused, the headers the client
sets itself refused (`Host`, `Content-Length`, `Content-Type`, `Accept`,
`Connection`, `Keep-Alive`, `Transfer-Encoding`, `TE`, `Trailer`, `Upgrade`,
`Expect`, `Proxy-Connection`, `Mcp-Session-Id`, `Mcp-Protocol-Version`,
`Last-Event-ID`), values trimmed to 1–4000 printable ASCII characters; env at
most 32, names up to 100 characters, values 0–4000 characters without NUL;
commands are a bare name or absolute path, 1–500 characters; args are at most
64 strings of up to 4000 characters without NUL. At most 32 connectors may be
configured and at most 32 stored. One model request carries at most 64
connector tools and 128 KiB of definitions (name, description and parameters as
JSON), taken in connector order then server order; anything over is left out
with one warning naming only counts. Tool lists stop at 20 pages or 128 tools
and a repeated cursor is a protocol error; tool schemas must be objects with
`type: "object"` and at most 16 KiB as JSON; descriptions are cut to 1024
characters. Responses are capped at 4 MiB, and tool output is made well-formed
and cut to 50 000 characters with `… [cut]`.

The config file named by `TAPS_MCP_CONNECTORS_FILE` is separate from the
providers file and looks like:

```json
{
  "connectors": [
    {
      "id": "notes",
      "name": "Notes",
      "transport": "streamable-http",
      "url": "https://mcp.example.com/mcp",
      "bearerTokenEnv": "NOTES_TOKEN",
      "headersEnv": { "X-Workspace": "NOTES_WORKSPACE" }
    },
    {
      "id": "files",
      "transport": "stdio",
      "command": "/usr/local/bin/files-mcp",
      "args": ["--read-only"],
      "passEnv": ["FILES_TOKEN"],
      "enabled": true
    }
  ]
}
```

`name` defaults to the id and `enabled` defaults to true; unknown fields are
refused. `headers`, `env` and `apiKey` are refused with a message that secrets
do not belong in the file. `bearerTokenEnv` sends `Authorization: Bearer
<value>`; `headersEnv` maps header names to variables holding the whole value;
both for `Authorization` is refused, and unset or blank variables are errors.
`passEnv` names variables to pass to stdio children and must not start with
`TAPS_`. Errors name only positions and fields, never values, the path or
parser text.

Transports. Streamable HTTP posts one JSON-RPC message per request with the
connector's headers first and ours winning: `Content-Type: application/json`,
`Accept: application/json, text/event-stream`, and after initialize
`MCP-Protocol-Version` plus `Mcp-Session-Id` when the server gave one (visible
ASCII, at most 1000 characters). Redirects are never followed (any 3xx is a
protocol error) so stored headers cannot travel to another address. 401/403
are auth errors, 404 while a session id was sent is session expiry, 408/504
are timeouts, a JSON-RPC error with our id is an RPC error, other 5xx/429 are
unreachable and the rest are protocol errors. JSON bodies and Server-Sent
Events (CRLF/LF/CR, multi-line data, comments, a BOM and events split across
chunks) are supported; the body is cancelled once our response arrives.
Closing aborts in-flight requests and sends `DELETE` best effort with a 2-second
limit. Stdio runs the command in its own process group with no shell from the
OS temp directory and newline-delimited JSON on stdin/stdout; non-JSON lines
are ignored, stderr is drained and discarded, and a line or unfinished buffer
over 4 MiB kills the child with `too_large`. Closing ends stdin, waits up to
500 ms for exit, sends SIGTERM to the group and SIGKILL after 2 seconds, and
resolves when the group is gone (bounded). Protocol revisions: we request
`2025-11-25` and accept `2025-11-25`, `2025-06-18`, `2025-03-26` and
`2024-11-05`. Servers that speak only the handshake-free `2026-07-28`
revision, the old HTTP+SSE transport, OAuth sign-in, resuming broken SSE
streams and `list_changed` notifications are not supported.

`GET /v1/connectors` is open and never connects. `POST /v1/connectors` takes
`name` (1–100), `transport` (`streamable-http` or `stdio`), optional `id`,
`enabled` (default true), optional `approval` (`changes`, `always` or `never`,
default `changes`), and either `url` plus optional `headers` (object of
strings) or `command` plus optional `args` and `env`; fields of the other
transport are unknown fields. An invalid `approval` is 400 `invalid_request`
with message `Field "approval" must be changes, always or never.`. Without `id` it is made from the name
(lowercase, other runs turned into `-`, trimmed, cut to 20 characters,
`connector` if empty, then `-2`, `-3`, and so on; the result must satisfy the
id rule). An explicit id taken by a stored or config connector is 409
`connector_exists`, and more than 32 stored connectors is 409
`too_many_connectors`. When enabled the answer waits for the first connection
attempt, so it includes the status and tools; a failed attempt is still 201
with `status: "error"`.

`PATCH /v1/connectors/:id` accepts any subset of `name`, `enabled`, `approval`,
`url` and `headers`, or `command`, `args` and `env`; at least one field is
required, and `id` and `transport` cannot change. On a config connector PATCH is
allowed only when `approval` is the only field; any other field stays 403
`connector_read_only`. The config connector's mode is stored in
`config_connector_settings` and survives restarts. `headers` and `env` are merge patches:
an omitted entry is kept, `null` removes it, a string sets it; header names
match ignoring case and the new spelling wins. `headers: null` or `env: null`
removes all entries. Limits are checked on the merged result. Changing `url`
to a different origin while stored headers would be kept requires every
stored header to be named in the patch (set or `null`) or all removed, else
400 `headers_required` `Enter the headers again when you change the server of
a connector.`. When the connector reconnects, the answer waits for the
attempt like POST.

`DELETE /v1/connectors/:id` returns 204 and closes the connection. `POST
/v1/connectors/:id/refresh` needs no body (any body is ignored), works for
config connectors too, counts as a write for the admin gate and read-only
refusal, returns 409 `connector_disabled` when the connector is not enabled,
and still answers 200 with `status: "error"` if connecting fails. Write check
order is: admin gate; for PATCH/DELETE config ids get 403 `connector_read_only`
(not for refresh); unknown ids 404; read the body (PATCH); re-read the row
after the body arrived; the stdio gate; validation. While the stdio gate is
off, creating a stdio connector, any PATCH of a stdio connector and refreshing
a stdio connector get 403 `stdio_connectors_disabled` `Local command
connectors are not allowed on this server.`; DELETE still works. Error
messages never contain a header or env value. Unknown methods get 405 with
`Allow`, and POST, PATCH and refresh raise the request timeout to 60 seconds.

## Memory

Long-term memories are nodes in a path tree. Several nodes may share a path.
Paths are 1–8 `/`-joined segments, each matching `[a-z0-9][a-z0-9_-]{0,63}`,
at most 200 characters in total, with no leading, trailing or double slash.
They are never lowercased or repaired: bad input is refused. Title and body are
trimmed and limited to 200 and 4000 characters; a body is replaced whole by an
update. `expiresAt` is `null`, a real `YYYY-MM-DD` date (normalized to that day's
`T23:59:59.999Z`) or an ISO 8601 datetime with timezone (normalized to UTC).
Secrets, passwords, API keys, tokens, private keys and payment card numbers are
refused.

### Legacy v1 `/v1/memories`

`botId: null` means the memory is shared by all bots; a bot's own nodes have
its `botId`. `POST /v1/memories` requires `botId` explicitly (a string or
`null`). `GET /v1/memories` without `botId` returns every bot's active
memories; with `botId` it returns that bot's own plus shared ones. `PATCH`
takes any subset of `path`, `title`, `body` and sets `updatedAt` to now;
`botId` never changes. `DELETE` is permanent and records a forgotten tombstone.
These routes keep the original seven-field projection
(`id, botId, path, title, body, createdAt, updatedAt`), so older clients see
the same shape. On `GET /v1/memories`, `path` is either a path for exactly that
path (for example `world`), or the same path with one trailing slash for every
node below it (for example `world/`, which excludes `world` itself). Empty
query parameters count as absent. `q` searches with all words required and
returns best matches first; without `q` memories come newest updated first.
`limit` is 1–200 (default 50).

### v2 `/v1/memory`

Every `/v1/memory` response item uses `MemoryV2` (above) with `provenance`
origin, source chat/message and source quote, lifecycle fields and
`status`/`confidence`. When an admin token is configured, every `/v1/memory`
request of any method requires that token (401 `admin_token_required` or
`admin_token_invalid` with `WWW-Authenticate: Bearer`). Without a token all
routes are open like the rest of the local server.

`GET /v1/memory` filters active memories by default (`status=active`; also
`archived` or `all`), accepts `confidence=confirmed|inferred`, `path` (exact
or trailing-slash prefix), `q` 1–500 characters (all words first), and `limit`
1–200 (default 50). `includeExpired` defaults to `false` when `status=active`
and `true` otherwise. Without `botId` the list covers all bots and shared
nodes; with `botId` it covers that bot plus shared, `scope=bot` narrows to the
bot only, `scope=shared` to shared only, and `scope=all` to everything.
`scope=bot` without `botId` is 400.

`POST /v1/memory` takes `{botId, path, title, body, expiresAt?}` with `botId`
explicit as a string or `null`; unknown bots are 404, and an active duplicate in
the same scope with the same path, normalized title and normalized body is 409
`duplicate_memory` (distinct notes may share a body when their path or title
differs). Successes return 201 `{memory}` with `origin: "user"`,
`confidence: "confirmed"` and `status: "active"`.

`GET /v1/memory/:id` returns one memory. Optional `?botId=` enforces isolation:
another bot's node is 404, while a shared node remains visible. `PATCH` accepts
any subset of `path`, `title`, `body`, `expiresAt` (at least one) and rejects
archived notes with 409 `invalid_state`; changing title or body saves the old
version as an archived `superseded` snapshot pointing `supersededBy` at the
active node and marks the active node `confirmed`. `POST .../confirm` marks an
active node confirmed, `POST .../archive` archives with reason `manual`,
`POST .../restore` restores an archived node as active and confirmed (409
`duplicate_memory` if an unrelated active node has the same path, normalized
title and normalized body; an exact duplicate that itself superseded the
restored snapshot is archived as superseded), and
`DELETE .../:id` permanently forgets the node, its archived versions and
tombstones, returning 204. Lifecycle calls on the wrong state get 409
`invalid_state`.

`GET /v1/memory/settings` (optional `?botId=`) returns effective
`MemorySettings`. `PATCH /v1/memory/settings` accepts `botId` in the query or
body (must match when both are given), any of `learningPaused` and
`allowSensitive` (`boolean | null`), and paired `memoryProvider`/`memoryModel`
(both non-empty strings 1–200 or both `null`; a configured provider must exist
and be available). Global pause applies to every bot; per-bot pause ORs with
global; `allowSensitive`, provider and model inherit from global unless
overridden. Changing pause flags or `allowSensitive` bumps `generation`, and
unpausing records a watermark so earlier messages are not learned later.

`GET /v1/memory/export` returns
`{version: 2, exportedAt, botId, settings, memories}` using the full
`MemoryV2` shape. With `?botId=` it exports only that bot's memories (404 for
unknown bot); `includeShared=true` adds shared nodes and
`includeArchived=false` omits archived ones (default includes archived). The
full export output is accepted directly by `POST /v1/memory/import`, so a full
export followed by an import round-trips every memory.

`POST /v1/memory/import` accepts optional top-level keys `version` (must be
`2` when present), `exportedAt` (non-empty string), `botId`, `settings`
(ignored JSON object) and required `memories` (0–500 items). A simple import
may use `{botId?, memories}` with item fields `{path, title, body, expiresAt?}`;
a full-export import also carries `id`, `status`, `confidence`, `provenance`
(`origin`, `sourceChatId`, `sourceMessageId`, `sourceQuote`), `archivedAt`,
`archiveReason`, `supersededBy`, `createdAt` and `updatedAt`; unknown keys are
rejected. Top-level isolation: a non-null `botId` requires every item to omit
it or match it; `botId: null` with `version: 2` keeps each item's own `botId`
(verifying non-null bots exist, else 404) and defaults omitted item botIds to
shared `null`; `botId: null` without `version` is an explicit shared import
requiring items to omit `botId` or use `null`; with top-level `botId` omitted
every item must name its own `botId` (non-null must exist, else 404). Every
item is validated first and any unknown bot, invalid field or secret in title,
body or `sourceQuote` rejects the whole request with zero writes.

Metadata is preserved on import: `status`, `confidence`, `expiresAt`,
`origin`, `sourceQuote`, `archivedAt`, `archiveReason`, `createdAt` and
`updatedAt`. Archived items default `archivedAt` to the import time and
`archiveReason` to `manual` when omitted/null; active items reject non-null
archive metadata. Old source chat/message IDs are never required to exist:
inside the transaction `sourceChatId` is kept only when that chat exists and
belongs to the item's bot (or the item is shared), and `sourceMessageId` only
when that message exists in that verified chat; otherwise they become `null`.
`id` is used only to remap `supersededBy` references within the batch; new
rows get fresh IDs, and `supersededBy` resolves to a batch-mapped ID or an
existing `memory_nodes` ID, else `null`.

Import dedupe preserves distinct notes: for active confirmed items an exact
existing confirmed note (same bot, path, normalized title and normalized body)
counts as `existing` and stays untouched. Importing an inferred item never
overrides a confirmed note: an exact confirmed match or any confirmed note with
the same path and body counts as `existing`. A confirmed item matching an
active inferred note with the same path and body upgrades that note to
confirmed (counts as `confirmed`, clearing a forgotten tombstone); an incoming
inferred item matching an active inferred note with the same path and body
counts as `existing`. Otherwise the active item is inserted preserving its
confidence and provenance (clearing a forgotten tombstone when confirmed).
An archived item matching an existing archived note with the same scope, path,
normalized title, normalized body and archive reason counts as `existing`;
otherwise it is inserted with archived metadata. Responses are
`{imported: {added, confirmed, existing}, memories}`.

Wrong methods get 405 with an `Allow` header; unknown routes get 404. Bad
`path`, `q`, `status`, `confidence`, `scope`, `includeExpired`, `includeArchived`,
`includeShared` or `limit` values on routes that accept them, secrets, unknown
or mistyped fields, and bad JSON return 400 with the usual error shape.

## Tasks

A task is background work for one bot: a queued prompt that runs on its own
without a chat turn. `tasks` and `task_events` are stored in SQLite and the
database is the queue. At most two tasks run at once by default (configurable
with `TAPS_TASK_CONCURRENCY`, 2 to 4). A task sees only its own prompt, the
bot's instructions, long-term memory and saved pages; it gets no chat history
and cannot create tasks. Enabled MCP connector tools are prepared once when the run starts
and appended after the task's own tools; connector output is returned to the
model in the task conversation, tasks store no tool-call blocks, and canceling
a task during a connector call leaves it canceled and stops the run promptly.

Statuses are `queued`, `running`, `waiting_approval`, `completed`, `failed`
and `canceled`. A task waits in `waiting_approval` when one of its tool calls
needs the owner's answer; its slot is freed while it waits, its checkpoint is
kept, a `progress` event `Asked you: <title>` is recorded, and answering the
approval puts it back to `queued` (progress `You approved: <title>`,
`You said no: <title>` or `You chose: <label>`) so it resumes its transcript.
`completed`, `failed` and `canceled` are finished states and always set
`completedAt`. A failed task has an `error: {code, message}`; failure codes
include the provider codes, `provider_not_configured`, `step_limit`,
`output_truncated`, `content_filtered`, `no_reply`, `internal_error`,
`approval_expired` (`Nobody answered within 24 hours, so nothing was done.`)
and `interrupted`. A
completed task's stored result is cut to 50000 characters with `… [cut]`; a
missing summary defaults to the result with whitespace collapsed and cut to
500 the same way.

`POST /v1/tasks` validates `{botId, title, prompt, chatId?}`. `chatId` is a
chat id or `null` (no chat). An unknown bot or chat is 404 `not_found`; a chat
that belongs to another bot is 400 `invalid_request` with message
`The chat belongs to another bot.`. `GET /v1/tasks` returns `{tasks}` newest
first; `status`, `botId`, `chatId` and `routineId` filter it (empty parameters
count as absent), `limit` is 1–200 (default 50), and a bad `status` is 400
naming the allowed values. Every task carries `routineId`: the routine that
created it, or `null` for a task started directly or a routine that has been
deleted. Unknown bot or chat filters simply return an empty list.
`GET /v1/tasks/:id` returns `{task, events}` with the newest 200 event records
in ascending `id` order.

`POST /v1/tasks/:id/cancel` needs no body. A `queued`, `running` or
`waiting_approval` task becomes `canceled` at once; a running task's provider
call is aborted and can never write a later state over `canceled`. Canceling a
task also cancels its pending approval and marks an approved-but-not-started
action `skipped` in the same transaction. Canceling a finished task is 409
`task_finished` (`The task has already finished.`);
an unknown id is 404. `DELETE /v1/tasks/:id` is only for finished tasks:
unfinished ones are 409 `task_active` (`The task has not finished. Cancel it
first.`), unknown ones are 404, and a finished one is removed with its events
and returns 204. Wrong methods get 405 with `Allow`.

When the server restarts, a `running` task that still has its checkpoint goes
back to `queued` (nothing has happened since) and resumes; other running tasks
are failed with code `interrupted` and message `The server restarted while the
task was running.`, and never run again, because their work may already have
had side effects. An approval in execution `running` becomes `unknown`. `queued`
tasks resume and `waiting_approval` tasks and pending approvals survive. On
shutdown, running tasks with a checkpoint go back to `queued`, other running
tasks are failed as `interrupted` with `The server stopped while the task was
running.`, their streams close, queued tasks stay queued, and new tasks are
refused with 503 `shutting_down`. A corrupt checkpoint fails the task with
`internal_error` and executes nothing.

### Task events (SSE)

Task streams use the same headers and `id`/`event`/`data` framing as turn
streams, send `: connected` as an open comment at once, ping every 15 seconds,
and close when the server shuts down. Disconnecting does not affect the task. Event
payloads:

```
task.created   {type, task}   task = TaskListItem (no prompt or result)
task.updated   {type, task}   a task became running
task.progress  {type, taskId, botId, chatId, event: TaskEventRecord}
task.completed {type, task}
task.failed    {type, task}
task.canceled  {type, task}
task.deleted   {type, taskId, botId, chatId}   after a finished task is deleted
approval.created {type, approval}   approval = Approval shape
approval.updated {type, approval}
```

Approval events use the approval's `taskId`, `botId` and `chatId` for stream
filters, apply to both `/v1/tasks/events` and `/v1/tasks/:id/events`, and never
close a stream.

`GET /v1/tasks/events?botId=&chatId=` streams live events for all matching
tasks with no first state and stays open. `GET /v1/tasks/:id/events` first
sends the current state (`task.updated`, or the matching final event when the
task is already finished) and closes after `task.completed`, `task.failed`,
`task.canceled` or `task.deleted`. Both filters take empty parameters as
absent and unknown ids on the per-task stream are a JSON 404.

To avoid missing an event, open the stream first and then fetch the task list
or task; events that arrive while fetching are already on the stream. Use the
`event.id` in `task.progress` to skip duplicate progress notes, and fetch
again after a reconnect, because streams do not replay missed events.

## Routines

A routine is a saved prompt with a schedule for one bot. Its runs create
ordinary background tasks with `routineId` set, so connector approvals, task
events and task history work the same way as any other task. Each routine
stores `schedule` (`{type: "cron", expression}` or `{type: "interval",
everyMinutes}`), `timeZone`, `enabled`, `nextRunAt`, and its newest
`lastRun`.

- Titles are 1–200 characters and prompts 1–32000 after trimming. Interval
  schedules are whole minutes from 15 to 43200. Cron schedules are five
  fields (`minute hour dayOfMonth month dayOfWeek`) supporting `*`, `*/step`,
  `N`, `N-M`, `N-M/step` and comma lists, three-letter month and weekday
  names, Sunday `0` and `7`, and the usual OR rule when both day fields are
  restricted. A schedule may not fire more often than every 15 minutes,
  including across hour and midnight boundaries; otherwise the server answers
  400 `invalid_request` with `Schedule cannot run more often than every 15
  minutes.`. A cron expression with no upcoming match (such as 31 February)
  is rejected. `timeZone` must be a named time zone with no whitespace and
  no leading `+` or `-`. Unknown schedule keys and unknown fields are 400.
- `POST /v1/routines` checks that the bot exists (404), refuses a bot that
  already has 100 routines (409 `too_many_routines`), defaults `enabled` to
  `true`, computes `nextRunAt` when enabled and stores `null` when paused.
  `GET /v1/routines` orders enabled routines first, then by next run, newest
  created first; `botId` filters it and `limit` is 1–200 (default 50).
- `PATCH /v1/routines/:id` takes any subset of `title`, `prompt`,
  `schedule`, `timeZone` and `enabled`, with at least one field. Disabling
  clears `nextRunAt`. Enabling a paused routine, changing the schedule or
  changing the time zone recomputes `nextRunAt` from the current time; changing
  only title, prompt or an already-true `enabled` keeps the existing next run.
- `DELETE /v1/routines/:id` removes the routine and its runs; its tasks stay
  and get `routineId: null`. Deleting a task keeps its routine run with
  `taskId: null`. Deleting a bot or routine also removes its runs.
- `POST /v1/routines/:id/run` needs no body and creates a task and a manual run
  immediately without changing `nextRunAt` or `enabled`. It returns 201
  `{task}`, 404 for an unknown routine and 503 `shutting_down` while the server
  stops. `GET /v1/routines/:id/runs` returns `{runs}` newest first, with
  `limit` 1–200 (default 50); unknown routines are 404.
- Scheduled runs are checked by an unref'd 15-second scheduler. A run records
  one row in `routine_runs` and advances `nextRunAt` to the next slot strictly
  after the current time, never catching up missed slots. If the previous task
  for that routine is still `queued`, `running` or `waiting_approval`, the slot
  is recorded as `skipped` with `skipReason: "still_running"`. If a slot is
  past its 5-minute grace window, or was due when the server starts, it is
  recorded once as `skipped` with `skipReason: "server_offline"` and no task is
  created. A unique `(routineId, scheduledFor)` slot prevents duplicate runs,
  and manual runs have no scheduled slot.
- DST transitions use local wall-clock times: a skipped spring-forward time
  runs once at the transition, and an ambiguous fall-back time runs once at
  its first occurrence. Wrong methods get 405 with the exact `Allow` header
  (`GET, POST` on the collection; `GET, PATCH, DELETE` on a routine; `POST`
  on `run`; `GET` on `runs`).

## Pages

Pages are saved documents for one bot, such as reports, dashboards or
documents. Each page has a `contentType`:

- `markdown`: plain markdown text.
- `json-blocks`: `content` must be valid JSON; the server checks it with JSON
  parsing, and empty content is invalid.
- `html-sandbox`: one self-contained HTML document.

**`html-sandbox` is untrusted text the server never runs: clients must render
it in a sandbox without access to the app, its storage or the server.** The
server stores it and returns it byte for byte without parsing or executing
it.

A page belongs to one bot (`botId`) and optionally to the chat it was written
in (`chatId: string | null`). Deleting a bot removes its pages and all their
revisions. Deleting a chat keeps its pages with `chatId: null`.

`POST /v1/pages` validates all fields first, then checks the bot and chat:
an unknown bot or chat is 404 `not_found`, and a chat of another bot is 400
`invalid_request` with message `The chat belongs to another bot.`. `title`
and `content` are required; `summary` defaults to `""`, `contentType` to
`markdown`, and `chatId` to `null`. Title and summary are stored trimmed;
content is stored untrimmed. A new page starts at version 1 with revision 1
and author `user`. `GET /v1/pages/:id` returns `{page}`, or 404.

`GET /v1/pages` returns `{pages}` newest updated first (ties by insertion
order), with `content` omitted. `botId` and `chatId` filter it, unknown filter
ids give an empty list, `limit` is 1–200 (default 50), and blank `q` counts
as absent. `q` matches titles, summaries and content with `LIKE`,
case-insensitive for ASCII letters only, and `%`, `_` and `\` in `q` match
literally; more than 500 characters is 400.

`PATCH /v1/pages/:id` takes any subset of `title`, `summary`, `contentType`,
`content` and `expectedVersion`; `botId` and `chatId` are unknown fields
(400), and none of the first four present is 400 `Provide at least one field
to update.` (`expectedVersion` alone is still empty). The merged content type
and content are checked before anything is written, so changing only
`contentType` to `json-blocks` over non-JSON content is refused with 400. An
unknown id is 404. Every accepted PATCH bumps `version` by exactly 1 and
appends one full snapshot revision, even when the values are unchanged;
author is `user`. With an `expectedVersion` that does not match the current
version the response is 409 `version_conflict` with message `The page is at
version 3, not 2.` and nothing changes. Restoring an old revision is a PATCH
using that revision's `title`, `summary`, `contentType` and `content`: it
creates a new version rather than rewriting history. History is append-only,
has no pruning, and goes away only with the page or its bot.

`DELETE /v1/pages/:id` removes the page and all its revisions and returns 204
with an empty body; an unknown id is 404. `GET /v1/pages/:id/revisions`
returns `{revisions}` newest version first without content, with `limit`
1–200 (default 50) and an exclusive `before` version; unknown pages are 404.
`GET /v1/pages/:id/revisions/:version` returns `{revision}` with content;
unknown pages and unknown or non-numeric versions are 404. Wrong methods
return 405 with `Allow`, and unknown sub-paths are 404.

## Approvals

The model cannot perform a gated connector action or ask a multiple-choice
question without the owner's answer. Every pending approval lives in
`/v1/approvals`; the app shows its card from that list and the model is told
that nothing has been done yet. A card is generated by the server from the real
tool name and arguments, never from the model's wording:

- `title` is the human tool name (tool title, else the tool name with
  separators and camelCase turned into spaces, dropping a leading connector
  word) followed by `?`, at most 120 characters.
- `actionLabel` is the first word when it is a known verb, else `Do it`; final
  verbs append the count when exactly one argument is an array of 2+ items.
- `facts` has one `{ label, value }` per argument (arrays of scalars become one
  fact per item, nested objects flatten up to depth 3 then use compact JSON,
  `from`/`to` and `old_`/`new_` pairs become `old → new`), capped at 60 facts
  and 2000 characters per value. If anything was cut `factsCut` is `true` and
  `risk` is `permanent`; permanent tools also have `risk: "permanent"` and
  detail `Can't be undone`.
- `detail` is the first two facts joined with ` · ` (newlines collapsed, each
  cut at 60 with `…`, whole max 160), plus `+N more` when there are more facts;
  without facts it is the connector name.
- Choice cards (`kind: "choice"`, from the `ask_choice` tool) have `question`
  as `title`, optional `detail`, 2–6 `options` with ids `1`..`6`, optional
  `recommendedOptionId`, and `execution: "none"`.

`GET /v1/approvals` returns `{approvals}` of `Approval` shapes. `status` is one
of `pending`, `approved`, `denied`, `expired`, `canceled` or `answered`
(everything except `pending`); bad values are 400. `botId`, `chatId` and
`taskId` filter, `limit` is 1–200 (default 50). `pending` is oldest first;
everything else newest first. `GET /v1/approvals/:id` returns `{approval}` and
adds `arguments` (the exact stored argument object) for actions.
`POST /v1/approvals/:id/answer` takes `{decision: "approve" | "deny",
optionId?}` and returns `{approval}`:

- Approving an action sets `status: "approved"`, `execution: "ready"`; it is
  executed once by a background task (for a chat-origin approval, a
  continuation task in the same chat is created and posts the result back) and
  becomes `succeeded` or `failed`. Before running, the server re-checks that
  the connector still exists, is enabled, its connection address is unchanged
  and the tool is still offered; otherwise nothing is run. If the answer is
  more than 24 hours old at that point, execution becomes `skipped` with an
  error for the model. If the call was sent but its answer never arrived
  (timeout, lost connection, abort), execution becomes `unknown`.
- Approving a choice requires a valid `optionId`, stores `selectedOptionId`,
  and leaves `execution: "none"`; the chosen answer is passed back to the
  model. Denying uses no `optionId`; on an action or a deny, giving
  `optionId` is 400. Approve or deny on a chat-origin approval writes one
  visible assistant record line with an `approval` block (title without `?`,
  `answeredAt`, and `choice` for a chosen option) before any continuation
  task; denying never runs anything. Canceled approvals write no line.
- `POST /v1/approvals/:id/cancel` cancels a pending approval. Its task origin
  also cancels the waiting task; a chat origin only cancels the approval.
- Conflicts are 409 `approval_answered` (already answered), `approval_expired`
  (past `expiresAt`, or swept first if due) and `approval_canceled`; a second
  answer racing the first gets one 200 and one 409. Unknown ids are 404 and
  while the server is shutting down answers are 503 `shutting_down`.
- Pending approvals are capped at 50 per bot; above that no approval is
  created and the model gets an error text instead. The same pending chat
  action (same chat, connector, tool and equal arguments) is not created twice.
- Expiry is 24 hours after creation. An expired approval is never executed and
  writes a record line with `state: "denied", outcome: "expired"`; a
  task-origin task fails with `approval_expired`.
- Events `approval.created` and `approval.updated` are emitted after commit on
  the task event streams. Ordering, duplicate-answer and restart safety are
  enforced by conditional database updates and a checkpoint deleted in the same
  transaction in which an approved action claims its execution, so an
  approved action runs at most once even across restarts.
- Wrong methods get 405 with `Allow` (`GET` on collection/item, `POST` on
  answer/cancel); unknown sub-paths are 404.

## Listing messages

`GET /v1/chats/:id/messages` returns **visible** messages only, ascending `seq`.
`limit` is 1–200 (default 50). Without `before` you get the newest page;
`before` is an exclusive `seq`. `nextBefore` is the `seq` to pass for the next
older page, or `null` when the page is the oldest. User messages carry their
`turn`, so a client reading history can see that a turn failed.

## Sending a message (SSE)

`POST /v1/chats/:id/messages` takes `{ "text": "...", "attachmentIds": ["..."] }`.
Without `attachmentIds` (or with `[]`), `text` follows the old rules: a
non-blank string of 1–32000 characters. With attachments, `text` may be absent,
empty or blank, and when present must be a string whose trimmed length is at
most 32000 characters. `attachmentIds` must be 1–10 distinct non-blank strings;
an unknown id is 404 `not_found` (`Unknown attachment "<id>".`), an attachment
uploaded for another chat is 400 `invalid_request` ("An attachment belongs to
another chat."), and one already linked to a message is 400 `invalid_request`
("An attachment is already used in a message."). `chatId` passed at upload time
may be the same chat; attachments uploaded without a chat can be linked to any.
Each attachment can be used once. The stored user message has a text block
first only when `text` is not blank, then one `image` or `file` block per
attachment in the given order; linking sets both `chatId` and `messageId`.
Validation happens before a turn or message is created. The request then
streams the turn as Server-Sent Events:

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

Four task tools sit next to the memory tools: `create_task {title, prompt}`
starts a background task (at most 20 unfinished tasks per bot), `list_tasks
{status?, limit?}` lists the bot's own tasks newest first, `get_task {id}`
returns its prompt, result and newest 10 progress notes, and `cancel_task
{id}` cancels an unfinished task. A bot only sees its own tasks, and another
bot's id answers `No task has this id.`. Task tools never end a turn, their
internal blocks are hidden like memory calls, and bad arguments or a refused
cancel go back to the model as a tool error. Aborting a turn does not cancel
tasks it created. A result does not come back into the chat by itself: the
model reads it with `get_task`.

Four page tools sit beside the memory and task tools: `write_page {title,
content, contentType?, summary?}` saves a page the user can open later (a
report, dashboard or document), `edit_page {id, title?, summary?,
contentType?, content?, expectedVersion?}` changes one of the bot's pages
(new `content` replaces the whole old content, so read the page first),
`read_page {id, offset?}` returns up to 50000 characters of content with
`contentLength`, `offset` and `nextOffset` (pass `nextOffset` to read on until
it is `null`; surrogate pairs are never split), and `list_pages {q?, limit?}`
lists the bot's pages from any chat newest updated first (`limit` 1–20,
default 10) with a `thisChat` flag. Bot, chat and author `assistant` come
from the turn; only the bot's own pages are visible, and another bot's page id
answers `No page has this id.` exactly like an unknown one. Invalid content
for the type or bad arguments go back as tool errors; a version conflict
returns `The page is at version 3, not 2. Read it again before editing.`.
Page calls never end a turn, their internal blocks are hidden like memory
calls, and writing a page does not message the user by itself, so the model
should mention it in `send_message`. Background tasks themselves get no task
tools, but they do get the four page tools, scoped to the task's bot and
current chat id (or no chat once it has been deleted).

MCP connector tools are prepared once at the start of each turn and appended to
the tool list after the built-in tools, so the list is stable for the turn.
Calls are validated as they end; invalid arguments are recorded at once and
fed back to the model, while valid calls run in order just before the reply's
tool results are added to the conversation, after content-filter, truncation
and unfinished-call checks. A connector call never ends the turn, even beside
a valid `send_message` call; a content-filtered reply runs no connector call.
Calls and results are stored in the same hidden internal message as memory and
task calls and are never returned by the message API or the event stream.
`isError` results come back with an `error: ` prefix. If a connector call needs
the owner's approval, the connector is not contacted; the model receives a
waiting message (`Waiting for the user's approval. This has NOT been done
yet...`) as the tool result, the turn continues and can send its message, and
the approval appears in `/v1/approvals`. Approving it later runs the action
from a background task and posts the result in the chat. If a connector is
deleted or disabled mid-turn the model gets a fixed safe error; timeout,
aborted, unreachable and RPC errors are also tool errors and the turn
continues. An expired HTTP session is reconnected once and the call repeated
once; no other failure repeats a call because it may have had side effects.
Aborting during a connector call records the attempt and ends the turn
promptly as aborted.

`ask_choice` is offered in chat turns and background tasks when approvals are
available. Its arguments are `{question (1–200 characters), detail? (≤300),
options: 2–6 of {label (1–80), detail? (≤160)}, recommended? (1-based index),
actionLabel? (1–20, default "Choose")}`; unknown fields and duplicate labels
are rejected. Use it only when the user must decide between concrete
alternatives; use `send_message` for open questions. A choice is a pending
approval with `kind: "choice"`; the model gets a waiting message, the user
picks on a card, and the chosen answer continues the request in a background
task (or resumes the waiting task). If a chat has approvals, each turn's
system prompt adds a short JSON section with the newest 10 (`title`, `status`,
`choice`, `execution`) so the model does not ask again or claim something was
done; without approvals the prompt is unchanged.

Background tasks get connector tools the same way: prepared once when the run
starts and appended after their own tools. A connector result is returned to
the model in the task conversation; tasks do not store tool-call blocks. A
task that needs an answer checkpoints its transcript and waits in
`waiting_approval`; its answer resumes the same reply, continuing with
remaining calls. `finish_task` in a reply that also waited is rejected with
`error: an action was waiting for an answer, so the task is not finished. Look
at the results and call finish_task again.`. When a task created from a chat
approval finishes, one visible assistant message is posted in the chat (the
result, or a fixed note when the action was done but no summary could be
written, failed, was interrupted or was not done). Canceling a task during a
connector call leaves it canceled and stops the run. Command-line providers are
offered connector tools through the same JSON reply protocol as the built-in
tools; their own MCP support stays off.
