import { isRecord, parseJsonObject, type JsonObject, type JsonValue } from "../domain/blocks.ts";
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

export interface ChatCompletionsOptions {
  readonly baseUrl: string;
  readonly apiKey?: string;
  readonly idleTimeoutMs?: number;
  readonly id?: string;
  readonly name?: string;
  readonly preset?: string | null | undefined;
}

const DEFAULT_IDLE_TIMEOUT_MS = 60_000;
const MAX_TOOL_EXTRA_BYTES = 1024 * 1024;

interface CallBuild {
  id: string | undefined;
  name: string | undefined;
  started: boolean;
  bufferedArguments: string;
  extra: JsonObject | undefined;
  extraBytes: number;
}

function mapFinishReason(reason: string): FinishReason {
  switch (reason) {
    case "stop":
      return "stop";
    case "tool_calls":
    case "function_call":
      return "tool_calls";
    case "length":
      return "length";
    case "content_filter":
      return "content_filter";
    default:
      return "other";
  }
}

function buildMessage(message: ProviderMessage): JsonObject {
  switch (message.role) {
    case "user": {
      if (message.parts === undefined) return { role: "user", content: message.text };
      const content: JsonValue[] = message.parts.map((part) =>
        part.type === "text"
          ? { type: "text", text: part.text }
          : {
              type: "image_url",
              image_url: { url: `data:${part.mimeType};base64,${part.data}` },
            },
      );
      return { role: "user", content };
    }
    case "assistant": {
      const out: Record<string, JsonValue> = {
        role: "assistant",
        content: message.text === "" ? null : message.text,
      };
      if (message.toolCalls.length > 0) {
        out["tool_calls"] = message.toolCalls.map((call) => {
          const entry: JsonObject = {
            id: call.id,
            type: "function",
            function: { name: call.name, arguments: call.arguments },
          };
          if (call.extra !== undefined) entry["extra_content"] = call.extra;
          return entry;
        });
      }
      return out;
    }
    case "tool":
      return { role: "tool", tool_call_id: message.callId, content: message.output };
  }
}

function buildRequestBody(request: ProviderRequest, preset: string | null): JsonObject {
  const messages: JsonValue[] = [];
  if (request.system !== "") {
    messages.push({ role: "system", content: request.system });
  }
  for (const message of request.messages) {
    messages.push(buildMessage(message));
  }
  const body: Record<string, JsonValue> = { model: request.model, stream: true, messages };
  if (preset === "deepseek") {
    // With thinking on, DeepSeek rejects requests with tools unless earlier reasoning is sent back.
    body["thinking"] = { type: "disabled" };
  }
  if (request.tools.length > 0) {
    body["tools"] = request.tools.map((tool) => ({
      type: "function",
      function: { name: tool.name, description: tool.description, parameters: tool.parameters },
    }));
  }
  return body;
}

/** Ends every started call and appends the finish event. `reason` null means [DONE]. */
function finishEvents(calls: Map<number, CallBuild>, reason: string | null): ProviderEvent[] {
  const events: ProviderEvent[] = [];
  const indexes = [...calls.keys()].sort((a, b) => a - b);
  let hadStartedCalls = false;
  for (const index of indexes) {
    const call = calls.get(index);
    if (call === undefined) continue;
    if (call.started) {
      hadStartedCalls = true;
      events.push(
        call.extra === undefined
          ? { type: "tool_call_end", index }
          : { type: "tool_call_end", index, extra: call.extra },
      );
    } else if (call.id !== undefined || call.name !== undefined || call.bufferedArguments !== "") {
      throw new ProviderError("provider_protocol", "The provider sent an incomplete tool call.");
    }
  }
  if (reason === null) {
    events.push({ type: "finish", reason: hadStartedCalls ? "tool_calls" : "stop" });
  } else {
    events.push({ type: "finish", reason: mapFinishReason(reason) });
  }
  return events;
}

function mergeExtra(call: CallBuild, rawExtra: unknown): void {
  if (rawExtra === undefined || rawExtra === null) return;
  if (!isRecord(rawExtra)) throw protocolError();
  let extra: JsonObject;
  let chunkJson: string;
  try {
    extra = parseJsonObject(rawExtra);
    chunkJson = JSON.stringify(extra);
  } catch {
    throw protocolError();
  }
  call.extraBytes += Buffer.byteLength(chunkJson, "utf8");
  if (call.extraBytes > MAX_TOOL_EXTRA_BYTES) throw protocolError();
  if (call.extra === undefined) call.extra = {};
  for (const [key, value] of Object.entries(extra)) {
    call.extra[key] = value;
  }
  try {
    if (Buffer.byteLength(JSON.stringify(call.extra), "utf8") > MAX_TOOL_EXTRA_BYTES) throw protocolError();
  } catch (error) {
    if (error instanceof ProviderError) throw error;
    throw protocolError();
  }
}

function parseDelta(delta: Record<string, unknown>, calls: Map<number, CallBuild>): ProviderEvent[] {
  const events: ProviderEvent[] = [];
  const content = delta["content"];
  if (content !== undefined && content !== null) {
    if (typeof content !== "string") throw protocolError();
    if (content !== "") events.push({ type: "text_delta", text: content });
  }
  const toolCalls = delta["tool_calls"];
  if (toolCalls === undefined || toolCalls === null) return events;
  if (!Array.isArray(toolCalls)) throw protocolError();
  for (const raw of toolCalls) {
    if (!isRecord(raw)) throw protocolError();
    const rawIndex = raw["index"];
    const index = rawIndex === undefined || rawIndex === null ? 0 : rawIndex;
    if (typeof index !== "number" || !Number.isInteger(index) || index < 0) throw protocolError();
    const rawId = raw["id"];
    if (rawId !== undefined && rawId !== null && typeof rawId !== "string") throw protocolError();
    const fn = raw["function"];
    if (fn !== undefined && fn !== null && !isRecord(fn)) throw protocolError();
    let name: string | undefined;
    let argsDelta: string | undefined;
    if (isRecord(fn)) {
      const rawName = fn["name"];
      if (rawName !== undefined && rawName !== null) {
        if (typeof rawName !== "string") throw protocolError();
        if (rawName !== "") name = rawName;
      }
      const rawArgs = fn["arguments"];
      if (rawArgs !== undefined && rawArgs !== null) {
        if (typeof rawArgs !== "string") throw protocolError();
        argsDelta = rawArgs;
      }
    }
    let call = calls.get(index);
    if (call === undefined) {
      call = {
        id: undefined,
        name: undefined,
        started: false,
        bufferedArguments: "",
        extra: undefined,
        extraBytes: 0,
      };
      calls.set(index, call);
    }
    if (typeof rawId === "string") call.id = rawId;
    if (name !== undefined) call.name = name;
    mergeExtra(call, raw["extra_content"]);
    if (argsDelta !== undefined) {
      if (call.started) {
        events.push({ type: "tool_call_delta", index, argumentsDelta: argsDelta });
      } else {
        call.bufferedArguments += argsDelta;
      }
    }
    if (!call.started && call.name !== undefined) {
      call.started = true;
      events.push({ type: "tool_call_start", index, id: call.id ?? `call_${index}`, name: call.name });
      if (call.bufferedArguments !== "") {
        events.push({ type: "tool_call_delta", index, argumentsDelta: call.bufferedArguments });
        call.bufferedArguments = "";
      }
    }
  }
  return events;
}

/** Parses one SSE `data` payload into provider events. Throws ProviderError on malformed data. */
function parseChunk(data: string, calls: Map<number, CallBuild>): ProviderEvent[] {
  if (data === "[DONE]") {
    return finishEvents(calls, null);
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(data);
  } catch {
    throw protocolError();
  }
  if (!isRecord(parsed)) throw protocolError();
  const error = parsed["error"];
  if (error !== undefined && error !== null) {
    throw new ProviderError("provider_protocol", "The provider returned an error.");
  }
  const choices = parsed["choices"];
  if (choices === undefined || choices === null) return [];
  if (!Array.isArray(choices)) throw protocolError();
  if (choices.length === 0) return [];
  const choice: unknown = choices[0];
  if (!isRecord(choice)) throw protocolError();
  const events: ProviderEvent[] = [];
  const delta = choice["delta"];
  if (delta !== undefined && delta !== null) {
    if (!isRecord(delta)) throw protocolError();
    events.push(...parseDelta(delta, calls));
  }
  const finishReason = choice["finish_reason"];
  if (finishReason !== undefined && finishReason !== null) {
    if (typeof finishReason !== "string") throw protocolError();
    events.push(...finishEvents(calls, finishReason));
  }
  return events;
}

/**
 * Streams one call against a chat-completions style `/chat/completions` endpoint.
 * The idle timeout covers the wait for the response headers and each wait for
 * bytes; on expiry the request is aborted and `provider_timeout` is thrown.
 */
export class ChatCompletionsDriver implements ProviderDriver {
  readonly id: string;
  readonly preset: string | null;
  private readonly name: string;
  private readonly baseUrl: string;
  private readonly apiKey: string | undefined;
  private readonly idleTimeoutMs: number;

  constructor(options: ChatCompletionsOptions) {
    this.id = options.id ?? "chat-completions";
    this.preset = options.preset === undefined ? presetIdFor(options.baseUrl) : options.preset;
    this.name = options.name ?? "Chat completions";
    this.baseUrl = options.baseUrl.replace(/\/+$/, "");
    const key = options.apiKey?.trim() ?? "";
    this.apiKey = key === "" ? undefined : key;
    this.idleTimeoutMs = options.idleTimeoutMs ?? DEFAULT_IDLE_TIMEOUT_MS;
  }

  describe(): ProviderInfo {
    return {
      name: this.name,
      kind: "chat-completions",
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

    const headers: Record<string, string> = { "Content-Type": "application/json" };
    if (this.apiKey !== undefined) {
      headers["Authorization"] = `Bearer ${this.apiKey}`;
    }

    let iterator: AsyncIterator<Uint8Array> | undefined;
    try {
      armTimer();
      let response: Response;
      try {
        response = await fetch(`${this.baseUrl}/chat/completions`, {
          method: "POST",
          headers,
          body: JSON.stringify(buildRequestBody(request, this.preset)),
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
      const calls = new Map<number, CallBuild>();
      let buffer = "";
      let dataLines: string[] = [];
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
            if (dataLines.length > 0) {
              const data = dataLines.join("\n");
              dataLines = [];
              for (const event of parseChunk(data, calls)) {
                yield event;
                if (event.type === "finish") {
                  finished = true;
                  break;
                }
              }
            }
          } else if (line.startsWith(":")) {
            // Comment line, used as a keep-alive: ignore.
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
