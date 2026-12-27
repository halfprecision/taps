import { isRecord } from "../../domain/blocks.ts";
import type { ProviderErrorCode } from "../types.ts";
import type { CliAdapter, CliOutputParser, ParserUpdate } from "./driver.ts";
import { classifyFailure, commandError, errorForStatus, failureOf } from "./driver.ts";

const CATEGORY_CODES: Readonly<Record<string, ProviderErrorCode>> = {
  authentication_failed: "provider_auth",
  oauth_org_not_allowed: "provider_auth",
  account_on_hold: "provider_auth",
  cloud_credential_error: "provider_auth",
  rate_limit: "provider_rate_limited",
  billing_error: "provider_rate_limited",
  overloaded: "provider_unavailable",
  server_error: "provider_unavailable",
  invalid_request: "provider_rejected",
  model_not_found: "provider_rejected",
  max_output_tokens: "provider_rejected",
};

const CATEGORY_HINTS: Readonly<Record<ProviderErrorCode, string>> = {
  provider_auth: "authentication",
  provider_rate_limited: "rate limit",
  provider_unavailable: "overloaded",
  provider_rejected: "invalid request",
  provider_unreachable: "invalid request",
  provider_timeout: "timed out",
  provider_protocol: "malformed data",
};

function createClaudeParser(): CliOutputParser {
  let category: string | null = null;
  let blockIndex: number | null = null;
  let blockKind: "tool" | "text" | null = null;
  return {
    parse(value: Record<string, unknown>): ParserUpdate {
      const type = value["type"];
      if (type === "stream_event") {
        const partial: ParserUpdate = { partial: true };
        if (typeof value["parent_tool_use_id"] === "string") return partial;
        const event = value["event"];
        if (!isRecord(event)) return partial;
        const eventType = event["type"];
        if (eventType === "content_block_start") {
          const block = event["content_block"];
          const index = event["index"];
          if (typeof index === "number" && isRecord(block)) {
            if (block["type"] === "tool_use" && block["name"] === "StructuredOutput") {
              blockIndex = index;
              blockKind = "tool";
              return { partial: true, draftStart: true };
            }
            if (block["type"] === "text") {
              blockIndex = index;
              blockKind = "text";
              return { partial: true, draftStart: true };
            }
          }
          blockIndex = null;
          blockKind = null;
          return partial;
        }
        if (eventType === "content_block_delta") {
          if (blockIndex === null || blockKind === null || event["index"] !== blockIndex) return partial;
          const delta = event["delta"];
          if (!isRecord(delta)) return partial;
          if (blockKind === "tool" && delta["type"] === "input_json_delta") {
            const partialJson = delta["partial_json"];
            if (typeof partialJson === "string" && partialJson !== "") {
              return { partial: true, draft: partialJson };
            }
          } else if (blockKind === "text" && delta["type"] === "text_delta") {
            const text = delta["text"];
            if (typeof text === "string" && text !== "") return { partial: true, draft: text };
          }
          return partial;
        }
        if (eventType === "content_block_stop" || eventType === "message_start") {
          blockIndex = null;
          blockKind = null;
        }
        return partial;
      }
      if (type === "assistant") {
        let update: ParserUpdate = {};
        const error = value["error"];
        if (typeof error === "string") {
          category = error;
          const code = CATEGORY_CODES[error];
          update = { errorText: code === undefined ? error : CATEGORY_HINTS[code] };
        }
        const message = value["message"];
        if (isRecord(message)) {
          const content = message["content"];
          if (Array.isArray(content)) {
            for (const block of content) {
              if (!isRecord(block) || block["type"] !== "tool_use") continue;
              if (block["name"] !== "StructuredOutput") {
                return { ...update, forbidden: true };
              }
            }
          }
        }
        return update;
      }
      if (type === "result") {
        const subtype = value["subtype"];
        if (subtype === "success" && value["is_error"] !== true) {
          const structured = value["structured_output"];
          const reply = isRecord(structured)
            ? JSON.stringify(structured)
            : typeof value["result"] === "string"
              ? value["result"]
              : "";
          return { reply, success: true };
        }
        if (subtype === "error_max_structured_output_retries") {
          return { failure: failureOf(commandError("provider_protocol")) };
        }
        const rawError = value["error"];
        const activeCategory = typeof rawError === "string" ? rawError : category;
        if (activeCategory !== null) {
          const code = CATEGORY_CODES[activeCategory];
          if (code !== undefined) return { failure: failureOf(commandError(code)) };
        }
        const rawStatus = value["api_error_status"];
        const status =
          typeof rawStatus === "number"
            ? rawStatus
            : typeof rawStatus === "string" && /^\d+$/.test(rawStatus)
              ? Number(rawStatus)
              : null;
        if (status !== null && Number.isInteger(status)) {
          return { failure: failureOf(errorForStatus(status)) };
        }
        const resultText = typeof value["result"] === "string" ? value["result"] : "";
        return { failure: failureOf(classifyFailure(resultText)) };
      }
      return {};
    },
  };
}

export const claudeAdapter: CliAdapter = {
  kind: "claude-cli",
  defaultName: "Claude",
  defaultCommand: "claude",
  configHomeEnv: "CLAUDE_CONFIG_DIR",
  fixedEnv: {},
  imageInput: "stream-json",
  capabilities: { toolCalls: "structured", streaming: true },
  requiresSuccessEvent: true,
  schemaFile: false,
  buildArgs(context): string[] {
    const args = [
      ...context.extraArgs,
      // Not --bare: it ignores an existing subscription sign-in.
      "-p",
      "--output-format",
      "stream-json",
      "--verbose",
      "--no-session-persistence",
      "--safe-mode",
      "--disable-slash-commands",
      "--strict-mcp-config",
      "--tools",
      "",
      "--disallowedTools",
      "mcp__*",
      "--permission-mode",
      "dontAsk",
    ];
    if (context.hasSystem) args.push("--system-prompt-file", context.systemPath);
    if (context.hasTools && context.schema !== null) {
      args.push("--include-partial-messages", "--json-schema", JSON.stringify(context.schema));
    }
    if (context.hasImages) {
      args.push("--input-format", "stream-json");
    }
    // One argument, so a model value cannot be read as a separate flag.
    args.push(`--model=${context.model}`);
    return args;
  },
  createParser: createClaudeParser,
};
