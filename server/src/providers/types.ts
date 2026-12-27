import type { JsonObject } from "../domain/blocks.ts";

export interface ToolDefinition {
  readonly name: string;
  readonly description: string;
  readonly parameters: JsonObject;
}

export interface ProviderToolCall {
  readonly id: string;
  readonly name: string;
  /** Raw JSON text of the arguments, exactly as the provider sent it. */
  readonly arguments: string;
  /** Provider-specific extra data for this call, kept only for the running turn or task. */
  readonly extra?: JsonObject;
}

export type UserContentPart =
  | { readonly type: "text"; readonly text: string }
  | { readonly type: "image"; readonly mimeType: string; readonly data: string /* base64 */ };

export type ProviderMessage =
  | {
      readonly role: "user";
      // Always a complete plain-text form, including file previews and a note per image,
      // so a driver whose multimodal transport is unavailable still works. Drivers read
      // `parts` for the image pixels when their transport supports images.
      readonly text: string;
      // Present only for messages with attachments; holds image data as base64.
      readonly parts?: readonly UserContentPart[];
    }
  | { readonly role: "assistant"; readonly text: string; readonly toolCalls: readonly ProviderToolCall[] }
  | { readonly role: "tool"; readonly callId: string; readonly output: string };

export interface ProviderRequest {
  readonly model: string;
  readonly system: string;
  readonly messages: readonly ProviderMessage[];
  readonly tools: readonly ToolDefinition[];
}

export type FinishReason = "stop" | "tool_calls" | "length" | "content_filter" | "other";

export type ProviderEvent =
  | { readonly type: "text_delta"; readonly text: string }
  | { readonly type: "tool_call_start"; readonly index: number; readonly id: string; readonly name: string }
  | { readonly type: "tool_call_delta"; readonly index: number; readonly argumentsDelta: string }
  | { readonly type: "tool_call_end"; readonly index: number; readonly extra?: JsonObject }
  | { readonly type: "finish"; readonly reason: FinishReason };

export type ProviderKind = "chat-completions" | "openai-responses" | "codex-cli" | "claude-cli" | "vibe-cli";

export interface ProviderCapabilities {
  /** native: function calling; structured: a JSON reply enforced by a schema; prompt: a JSON reply asked for in the prompt. */
  readonly toolCalls: "native" | "structured" | "prompt";
  /** Whether a reply arrives in pieces while it is written. */
  readonly streaming: boolean;
}

export interface ProviderInfo {
  readonly name: string;
  readonly kind: ProviderKind;
  readonly available: boolean;
  readonly capabilities: ProviderCapabilities;
}

export type ProviderErrorCode =
  | "provider_unreachable"
  | "provider_auth"
  | "provider_rate_limited"
  | "provider_rejected"
  | "provider_unavailable"
  | "provider_timeout"
  | "provider_protocol";

const RETRYABLE_CODES: ReadonlySet<ProviderErrorCode> = new Set([
  "provider_rate_limited",
  "provider_unavailable",
  "provider_timeout",
]);

/**
 * A failure while talking to a provider. Messages are fixed plain sentences and
 * never contain the upstream body, URL or API key.
 */
export class ProviderError extends Error {
  override readonly name = "ProviderError";
  readonly code: ProviderErrorCode;
  readonly retryable: boolean;
  readonly status: number | undefined;

  constructor(code: ProviderErrorCode, message: string, status?: number) {
    super(message);
    this.code = code;
    this.retryable = RETRYABLE_CODES.has(code);
    this.status = status;
  }
}

/**
 * A provider driver streams one model call.
 *
 * Contract:
 * - Exactly one `finish` event is emitted, and it is the last event.
 * - Every tool call started with `tool_call_start` is ended with `tool_call_end`
 *   before `finish`.
 * - Failures are thrown as `ProviderError`. Aborting `signal` stops the work and
 *   throws the abort reason instead of a ProviderError.
 */
export interface ProviderDriver {
  readonly id: string;
  readonly preset?: string | null;
  describe?(): ProviderInfo;
  stream(request: ProviderRequest, signal: AbortSignal): AsyncIterable<ProviderEvent>;
}
