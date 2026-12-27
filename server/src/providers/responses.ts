import { isRecord, type JsonValue } from "../domain/blocks.ts";
import { ERROR_BODY_LIMIT_BYTES, protocolError, readBodyPrefix, statusError } from "./http.ts";
import { fetchModels, type ModelList } from "./models.ts";
import { presetIdFor } from "./presets.ts";
import {
  ProviderError,
  type FinishReason,
  type ProviderDriver,
  type ProviderEvent,
  type ProviderInfo,
  type ProviderMessage,
  type ProviderRequest,
} from "./types.ts";

export const DEFAULT_OPENAI_BASE_URL = "https://api.openai.com/v1";

export type ReasoningEffort = "minimal" | "low" | "medium" | "high";

export interface OpenAIResponsesOptions {
  readonly baseUrl?: string | undefined;
  readonly apiKey?: string | undefined;
  readonly idleTimeoutMs?: number | undefined;
  readonly id?: string | undefined;
  readonly name?: string | undefined;
  readonly preset?: string | null | undefined;
  readonly reasoningEffort?: ReasoningEffort | undefined;
}

const DEFAULT_IDLE_TIMEOUT_MS = 60_000;

interface CallBuild {
  readonly index: number;
  started: boolean;
  ended: boolean;
  bufferedArguments: string;
  sawDelta: boolean;
}

interface CallTracker {
  readonly calls: CallBuild[];
  readonly byItemId: Map<string, CallBuild>;
  readonly byOutputIndex: Map<number, CallBuild>;
  nextIndex: number;
}

function newTracker(): CallTracker {
  return { calls: [], byItemId: new Map(), byOutputIndex: new Map(), nextIndex: 0 };
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === "string" && value !== "" ? value : undefined;
}

function findCall(tracker: CallTracker, itemId: unknown, outputIndex: unknown): CallBuild | undefined {
  const id = nonEmptyString(itemId);
  if (id !== undefined) {
    const byId = tracker.byItemId.get(id);
    if (byId !== undefined) return byId;
  }
  if (typeof outputIndex === "number") {
    const byIndex = tracker.byOutputIndex.get(outputIndex);
    if (byIndex !== undefined) return byIndex;
  }
  return undefined;
}

function registerCall(tracker: CallTracker, call: CallBuild, itemId: unknown, outputIndex: unknown): void {
  const id = nonEmptyString(itemId);
  if (id !== undefined) tracker.byItemId.set(id, call);
  if (typeof outputIndex === "number") tracker.byOutputIndex.set(outputIndex, call);
}

function getOrCreateCall(tracker: CallTracker, itemId: unknown, outputIndex: unknown): CallBuild {
  const existing = findCall(tracker, itemId, outputIndex);
  if (existing !== undefined) {
    registerCall(tracker, existing, itemId, outputIndex);
    return existing;
  }
  const call: CallBuild = {
    index: tracker.nextIndex,
    started: false,
    ended: false,
    bufferedArguments: "",
    sawDelta: false,
  };
  tracker.nextIndex += 1;
  tracker.calls.push(call);
  registerCall(tracker, call, itemId, outputIndex);
  return call;
}

function buildInput(messages: readonly ProviderMessage[]): JsonValue[] {
  const input: JsonValue[] = [];
  for (const message of messages) {
    switch (message.role) {
      case "user": {
        if (message.parts === undefined) {
          input.push({ type: "message", role: "user", content: message.text });
        } else {
          input.push({
            type: "message",
            role: "user",
            content: message.parts.map((part) =>
              part.type === "text"
                ? { type: "input_text", text: part.text }
                : { type: "input_image", image_url: `data:${part.mimeType};base64,${part.data}` },
            ),
          });
        }
        break;
      }
      case "assistant": {
        if (message.text !== "") {
          input.push({ type: "message", role: "assistant", content: message.text });
        }
        for (const call of message.toolCalls) {
          input.push({
            type: "function_call",
            call_id: call.id,
            name: call.name,
            arguments: call.arguments,
          });
        }
        break;
      }
      case "tool": {
        input.push({ type: "function_call_output", call_id: message.callId, output: message.output });
        break;
      }
    }
  }
  return input;
}

function buildRequestBody(request: ProviderRequest, reasoningEffort: ReasoningEffort | undefined): JsonValue {
  const body: Record<string, JsonValue> = {
    model: request.model,
    stream: true,
    input: buildInput(request.messages),
  };
  if (request.system !== "") body["instructions"] = request.system;
  if (reasoningEffort !== undefined) body["reasoning"] = { effort: reasoningEffort };
  if (request.tools.length > 0) {
    body["tools"] = request.tools.map((tool) => ({
      type: "function",
      name: tool.name,
      description: tool.description,
      parameters: tool.parameters,
      strict: false,
    }));
  }
  return body;
}

function endOpenCalls(tracker: CallTracker): { readonly events: ProviderEvent[]; readonly hadStarted: boolean } {
  const events: ProviderEvent[] = [];
  let hadStarted = false;
  for (const call of tracker.calls) {
    if (!call.started) continue;
    hadStarted = true;
    if (!call.ended) {
      call.ended = true;
      events.push({ type: "tool_call_end", index: call.index });
    }
  }
  return { events, hadStarted };
}

function finishOnDone(tracker: CallTracker): ProviderEvent[] {
  const { events, hadStarted } = endOpenCalls(tracker);
  events.push({ type: "finish", reason: hadStarted ? "tool_calls" : "stop" });
  return events;
}

function finishOnCompleted(
  tracker: CallTracker,
  eventType: string,
  parsed: Record<string, unknown>,
): ProviderEvent[] {
  const { events, hadStarted } = endOpenCalls(tracker);
  for (const call of tracker.calls) {
    if (!call.started && call.bufferedArguments !== "") {
      throw new ProviderError("provider_protocol", "The provider sent an incomplete tool call.");
    }
  }
  const response = parsed["response"];
  const incomplete =
    eventType === "response.incomplete" || (isRecord(response) && response["status"] === "incomplete");
  let reason: FinishReason;
  if (incomplete) {
    let detail: unknown;
    if (isRecord(response)) {
      const details = response["incomplete_details"];
      if (isRecord(details)) detail = details["reason"];
    }
    reason = detail === "max_output_tokens" ? "length" : detail === "content_filter" ? "content_filter" : "other";
  } else if (hadStarted) {
    reason = "tool_calls";
  } else {
    reason = "stop";
  }
  events.push({ type: "finish", reason });
  return events;
}

function failureForError(parsed: Record<string, unknown>, eventType: string): ProviderError {
  const codes: string[] = [];
  const collect = (value: unknown): void => {
    if (!isRecord(value)) return;
    for (const field of ["code", "type"]) {
      const raw = value[field];
      if (typeof raw === "string") codes.push(raw);
    }
  };
  const response = parsed["response"];
  if (isRecord(response)) collect(response["error"]);
  collect(parsed["error"]);
  if (typeof parsed["code"] === "string") codes.push(parsed["code"]);
  for (const code of codes) {
    if (code === "rate_limit_exceeded" || code === "rate_limit") {
      return new ProviderError("provider_rate_limited", "The provider rate limit was exceeded.");
    }
    if (code === "invalid_api_key" || code === "authentication_error" || code === "unauthorized") {
      return new ProviderError("provider_auth", "The provider rejected the credentials.");
    }
    if (code === "server_error" || code === "service_unavailable") {
      return new ProviderError("provider_unavailable", "The provider is unavailable.");
    }
  }
  return new ProviderError(
    "provider_protocol",
    eventType === "response.failed"
      ? "The provider failed to complete the response."
      : "The provider returned an error.",
  );
}

function parseEventData(eventName: string, data: string, tracker: CallTracker): ProviderEvent[] {
  if (data === "[DONE]") return finishOnDone(tracker);
  let parsed: unknown;
  try {
    parsed = JSON.parse(data);
  } catch {
    throw protocolError();
  }
  if (!isRecord(parsed)) throw protocolError();
  const eventType = typeof parsed["type"] === "string" ? parsed["type"] : eventName;
  const events: ProviderEvent[] = [];

  switch (eventType) {
    case "response.output_text.delta": {
      const delta = parsed["delta"];
      if (typeof delta !== "string") throw protocolError();
      if (delta !== "") events.push({ type: "text_delta", text: delta });
      break;
    }
    case "response.output_item.added": {
      const item = parsed["item"];
      if (isRecord(item) && item["type"] === "function_call") {
        const name = item["name"];
        if (typeof name !== "string" || name === "") throw protocolError();
        const itemId = nonEmptyString(item["id"]);
        const outputIndex = typeof parsed["output_index"] === "number" ? parsed["output_index"] : undefined;
        const call = getOrCreateCall(tracker, itemId, outputIndex);
        const callId =
          nonEmptyString(item["call_id"]) ?? nonEmptyString(item["id"]) ?? `call_${call.index}`;
        call.started = true;
        events.push({ type: "tool_call_start", index: call.index, id: callId, name });
        if (call.bufferedArguments !== "") {
          events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: call.bufferedArguments });
          call.bufferedArguments = "";
          call.sawDelta = true;
        }
        if (typeof item["arguments"] === "string" && item["arguments"] !== "") {
          events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: item["arguments"] });
          call.sawDelta = true;
        }
      }
      break;
    }
    case "response.function_call_arguments.delta": {
      const delta = parsed["delta"];
      if (typeof delta !== "string") throw protocolError();
      const call = getOrCreateCall(tracker, parsed["item_id"], parsed["output_index"]);
      if (call.started) {
        if (delta !== "") {
          events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: delta });
          call.sawDelta = true;
        }
      } else {
        call.bufferedArguments += delta;
      }
      break;
    }
    case "response.function_call_arguments.done": {
      const rawArguments = parsed["arguments"];
      const call = findCall(tracker, parsed["item_id"], parsed["output_index"]);
      if (
        call !== undefined &&
        !call.sawDelta &&
        typeof rawArguments === "string" &&
        rawArguments !== ""
      ) {
        if (call.started) {
          events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: rawArguments });
          call.sawDelta = true;
        } else {
          call.bufferedArguments += rawArguments;
        }
      }
      break;
    }
    case "response.output_item.done": {
      const item = parsed["item"];
      if (isRecord(item) && item["type"] === "function_call") {
        const itemId = nonEmptyString(item["id"]);
        const outputIndex = typeof parsed["output_index"] === "number" ? parsed["output_index"] : undefined;
        const call = getOrCreateCall(tracker, itemId, outputIndex);
        if (!call.started) {
          const name = item["name"];
          if (typeof name !== "string" || name === "") throw protocolError();
          const callId =
            nonEmptyString(item["call_id"]) ?? nonEmptyString(item["id"]) ?? `call_${call.index}`;
          call.started = true;
          events.push({ type: "tool_call_start", index: call.index, id: callId, name });
        }
        if (!call.sawDelta) {
          if (call.bufferedArguments !== "") {
            events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: call.bufferedArguments });
            call.bufferedArguments = "";
            call.sawDelta = true;
          } else if (typeof item["arguments"] === "string" && item["arguments"] !== "") {
            events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: item["arguments"] });
            call.sawDelta = true;
          }
        }
        if (!call.ended) {
          call.ended = true;
          events.push({ type: "tool_call_end", index: call.index });
        }
      }
      break;
    }
    case "response.completed":
    case "response.incomplete":
      return finishOnCompleted(tracker, eventType, parsed);
    case "response.failed":
    case "error":
      throw failureForError(parsed, eventType);
    default:
      break;
  }
  return events;
}

/**
 * Streams one call against an OpenAI Responses API `/responses` endpoint.
 * The idle timeout covers the wait for the response headers and each wait for
 * bytes; on expiry the request is aborted and `provider_timeout` is thrown.
 */
export class OpenAIResponsesDriver implements ProviderDriver {
  readonly id: string;
  readonly preset: string | null;
  private readonly name: string;
  private readonly baseUrl: string;
  private readonly apiKey: string | undefined;
  private readonly idleTimeoutMs: number;
  private readonly reasoningEffort: ReasoningEffort | undefined;

  constructor(options: OpenAIResponsesOptions) {
    this.id = options.id ?? "openai-responses";
    this.baseUrl = (options.baseUrl ?? DEFAULT_OPENAI_BASE_URL).replace(/\/+$/, "");
    this.preset = options.preset === undefined ? presetIdFor(this.baseUrl) : options.preset;
    this.name = options.name ?? "OpenAI";
    const key = options.apiKey?.trim() ?? "";
    this.apiKey = key === "" ? undefined : key;
    this.idleTimeoutMs = options.idleTimeoutMs ?? DEFAULT_IDLE_TIMEOUT_MS;
    this.reasoningEffort = options.reasoningEffort;
  }

  describe(): ProviderInfo {
    return {
      name: this.name,
      kind: "openai-responses",
      available: true,
      capabilities: { toolCalls: "native", streaming: true },
    };
  }

  fetchModels(signal: AbortSignal): Promise<ModelList> {
    return fetchModels(
      {
        baseUrl: this.baseUrl,
        ...(this.apiKey === undefined ? {} : { apiKey: this.apiKey }),
        preset: this.preset,
      },
      signal,
    );
  }

  async *stream(request: ProviderRequest, signal: AbortSignal): AsyncIterable<ProviderEvent> {
    const controller = new AbortController();
    let timedOut = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const onAbort = (): void => {
      controller.abort();
    };
    if (signal.aborted) controller.abort();
    else signal.addEventListener("abort", onAbort);
    const armTimer = (): void => {
      if (timer !== undefined) clearTimeout(timer);
      timer = setTimeout(() => {
        timedOut = true;
        controller.abort();
      }, this.idleTimeoutMs);
    };
    const disarmTimer = (): void => {
      if (timer !== undefined) {
        clearTimeout(timer);
        timer = undefined;
      }
    };

    const headers: Record<string, string> = {
      "Content-Type": "application/json",
      Accept: "text/event-stream",
    };
    if (this.apiKey !== undefined) {
      headers["Authorization"] = `Bearer ${this.apiKey}`;
    }

    let iterator: AsyncIterator<Uint8Array> | undefined;
    try {
      armTimer();
      let response: Response;
      try {
        response = await fetch(`${this.baseUrl}/responses`, {
          method: "POST",
          headers,
          body: JSON.stringify(buildRequestBody(request, this.reasoningEffort)),
          signal: controller.signal,
          redirect: "error",
        });
      } catch {
        if (signal.aborted) throw signal.reason;
        if (timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
        throw new ProviderError("provider_unreachable", "Could not reach the provider.");
      }
      if (!response.ok) {
        let bodyText: string | undefined;
        if (response.status === 400) {
          try {
            bodyText = await readBodyPrefix(response, ERROR_BODY_LIMIT_BYTES);
          } catch {
            if (signal.aborted) throw signal.reason;
            if (timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
            bodyText = undefined;
          }
        }
        throw statusError(response.status, bodyText);
      }
      if (response.body === null) {
        throw new ProviderError("provider_protocol", "The provider sent an empty response.");
      }

      iterator = response.body[Symbol.asyncIterator]();
      const decoder = new TextDecoder();
      const tracker = newTracker();
      let buffer = "";
      let dataLines: string[] = [];
      let eventName = "";
      let finished = false;

      while (!finished) {
        armTimer();
        let chunk: IteratorResult<Uint8Array>;
        try {
          chunk = await iterator.next();
        } catch {
          if (signal.aborted) throw signal.reason;
          if (timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
          throw new ProviderError("provider_protocol", "The provider stream was interrupted.");
        }
        disarmTimer();
        if (chunk.done) {
          buffer += decoder.decode();
          break;
        }
        buffer += decoder.decode(chunk.value, { stream: true });
        let newline = buffer.indexOf("\n");
        while (newline !== -1 && !finished) {
          let line = buffer.slice(0, newline);
          buffer = buffer.slice(newline + 1);
          if (line.endsWith("\r")) line = line.slice(0, -1);
          if (line === "") {
            const name = eventName;
            eventName = "";
            const pending = dataLines;
            dataLines = [];
            if (pending.length > 0) {
              const data = pending.join("\n");
              if (data !== "") {
                for (const event of parseEventData(name, data, tracker)) {
                  yield event;
                  if (event.type === "finish") {
                    finished = true;
                    break;
                  }
                }
              }
            }
          } else if (line.startsWith(":")) {
            // Comment line, used as a keep-alive: ignore.
          } else if (line.startsWith("event:")) {
            let value = line.slice("event:".length);
            if (value.startsWith(" ")) value = value.slice(1);
            eventName = value;
          } else if (line.startsWith("data:")) {
            let value = line.slice("data:".length);
            if (value.startsWith(" ")) value = value.slice(1);
            dataLines.push(value);
          }
          newline = buffer.indexOf("\n");
        }
      }
      if (!finished) {
        throw new ProviderError("provider_protocol", "The provider stream ended before it finished.");
      }
    } finally {
      disarmTimer();
      signal.removeEventListener("abort", onAbort);
      // Also frees the connection when the body was never read, such as on an error status.
      controller.abort();
      if (iterator !== undefined && iterator.return !== undefined) {
        try {
          void iterator.return().catch(() => {});
        } catch {
          // The iterator was already closed.
        }
      }
    }
  }
}
