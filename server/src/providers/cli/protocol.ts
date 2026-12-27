import { Buffer } from "node:buffer";
import { randomUUID } from "node:crypto";
import { isRecord, type JsonObject, type JsonValue } from "../../domain/blocks.ts";
import type { ProviderEvent, ProviderRequest, ProviderMessage, ToolDefinition } from "../types.ts";

export interface CliImage {
  readonly mimeType: string;
  readonly data: string; // base64
  readonly bytes: Uint8Array;
}

export interface BuiltCliPrompt {
  readonly prompt: string;
  readonly images: readonly CliImage[];
}

type UserMessage = Extract<ProviderMessage, { readonly role: "user" }>;

const PROTOCOL_SECTION = [
  "You are answering inside a chat assistant, not working on code.",
  "You have no tools of your own: do not try to run commands, read or edit files, or browse.",
  "The only functions available to you are the ones listed below.",
  'To call functions, reply with exactly one JSON object of the form {"calls":[{"name":"<function name>","arguments":"<arguments as a JSON object encoded as a string>"}]} and nothing else, with no code fence.',
  "`arguments` is a JSON object encoded as a string.",
  "Several calls run in order.",
  "The results of the functions come back to you in the next conversation.",
].join("\n");

/** The system text sent to a command-line provider. */
export function buildSystem(request: ProviderRequest): string {
  if (request.tools.length === 0) return request.system;
  const toolLines = request.tools.map((tool) =>
    JSON.stringify({ name: tool.name, description: tool.description, parameters: tool.parameters }),
  );
  const section = `${PROTOCOL_SECTION}\n\n${toolLines.join("\n")}`;
  return request.system === "" ? section : `${request.system}\n\n${section}`;
}

function buildConversationPrompt(
  request: ProviderRequest,
  userText: (message: UserMessage, messageIndex: number) => string,
  note?: string,
): string {
  const lines: string[] = ["Conversation so far, oldest first, one JSON object per line:"];
  for (let index = 0; index < request.messages.length; index += 1) {
    const message = request.messages[index];
    if (message === undefined) continue;
    if (message.role === "user") {
      lines.push(JSON.stringify({ role: "user", text: userText(message, index) }));
    } else if (message.role === "assistant") {
      lines.push(
        JSON.stringify({
          role: "assistant",
          text: message.text,
          calls: message.toolCalls.map((call) => ({
            id: call.id,
            name: call.name,
            arguments: call.arguments,
          })),
        }),
      );
    } else {
      lines.push(JSON.stringify({ role: "tool", callId: message.callId, output: message.output }));
    }
  }
  const last =
    request.tools.length === 0
      ? "Continue the conversation."
      : "Continue the conversation. Reply with the JSON object only.";
  if (note === undefined || note === "") return `${lines.join("\n")}\n\n${last}`;
  return `${lines.join("\n")}\n\n${note}\n\n${last}`;
}

/** The prompt sent on stdin: the conversation as JSON lines, then the instruction line. */
export function buildPrompt(request: ProviderRequest): string {
  return buildConversationPrompt(request, (message) => message.text);
}

const IMAGE_UNAVAILABLE_NOTE =
  "Note: Image pixels could not be sent in this mode. You cannot see the attached image(s); do not describe, guess, or invent their contents—tell the user you cannot view the image.";

export function requestHasImageParts(request: ProviderRequest): boolean {
  for (const message of request.messages) {
    if (message.role !== "user" || message.parts === undefined) continue;
    if (message.parts.some((part) => part.type === "image")) return true;
  }
  return false;
}

/**
 * Builds the plain-text prompt for a request whose images cannot be sent,
 * adding an explicit instruction not to guess at image contents.
 */
export function buildImageUnavailablePrompt(request: ProviderRequest): string {
  if (!requestHasImageParts(request)) return buildPrompt(request);
  return buildConversationPrompt(request, (message) => message.text, IMAGE_UNAVAILABLE_NOTE);
}

export interface BuildPromptWithImagesOptions {
  readonly maxImages?: number | undefined;
  readonly maxSingleImageBytes?: number | undefined;
}

/**
 * Builds the prompt and the image list for a driver that can pass images.
 * The image byte budget is spent newest message first, and inside a message
 * in block order. Included images get 1-based indices in chronological order.
 */
export function buildPromptWithImages(
  request: ProviderRequest,
  maxImageBytes: number,
  options?: BuildPromptWithImagesOptions,
): BuiltCliPrompt {
  const maxImages = options?.maxImages ?? Number.POSITIVE_INFINITY;
  const maxSingleImageBytes = options?.maxSingleImageBytes ?? maxImageBytes;
  const included = new Map<string, CliImage>();
  let usedBytes = 0;
  for (let messageIndex = request.messages.length - 1; messageIndex >= 0; messageIndex -= 1) {
    const message = request.messages[messageIndex];
    if (message === undefined || message.role !== "user" || message.parts === undefined) continue;
    for (let partIndex = 0; partIndex < message.parts.length; partIndex += 1) {
      const part = message.parts[partIndex];
      if (part === undefined || part.type !== "image") continue;
      const bytes = Buffer.from(part.data, "base64");
      if (
        bytes.byteLength > 0 &&
        bytes.byteLength <= maxSingleImageBytes &&
        included.size < maxImages &&
        usedBytes + bytes.byteLength <= maxImageBytes
      ) {
        usedBytes += bytes.byteLength;
        included.set(`${messageIndex}:${partIndex}`, {
          mimeType: part.mimeType,
          data: part.data,
          bytes: new Uint8Array(bytes),
        });
      }
    }
  }
  if (included.size === 0) return { prompt: buildPrompt(request), images: [] };

  const indices = new Map<string, number>();
  const images: CliImage[] = [];
  for (let messageIndex = 0; messageIndex < request.messages.length; messageIndex += 1) {
    const message = request.messages[messageIndex];
    if (message === undefined || message.role !== "user" || message.parts === undefined) continue;
    for (let partIndex = 0; partIndex < message.parts.length; partIndex += 1) {
      const key = `${messageIndex}:${partIndex}`;
      const image = included.get(key);
      if (image === undefined) continue;
      images.push(image);
      indices.set(key, images.length);
    }
  }

  const prompt = buildConversationPrompt(request, (message, messageIndex) => {
    if (message.parts === undefined) return message.text;
    const pieces: string[] = [];
    for (let partIndex = 0; partIndex < message.parts.length; partIndex += 1) {
      const part = message.parts[partIndex];
      if (part === undefined) continue;
      let piece: string;
      if (part.type === "text") {
        piece = part.text;
      } else {
        const index = indices.get(`${messageIndex}:${partIndex}`);
        piece =
          index === undefined
            ? `[Image (${part.mimeType}); the picture itself is not included]`
            : `[Attached image ${index} (${part.mimeType})]`;
      }
      if (piece !== "") pieces.push(piece);
    }
    return pieces.join("\n\n");
  });
  return { prompt, images };
}

export function extensionForImageMime(mimeType: string): string {
  switch (mimeType) {
    case "image/jpeg":
      return ".jpg";
    case "image/png":
      return ".png";
    case "image/gif":
      return ".gif";
    case "image/webp":
      return ".webp";
    default:
      return ".bin";
  }
}

/** One NDJSON user message for stream-json input, with text and base64 images. */
export function buildClaudeStreamJsonInput(prompt: string, images: readonly CliImage[]): string {
  const content: Array<Record<string, unknown>> = [{ type: "text", text: prompt }];
  for (const image of images) {
    content.push({
      type: "image",
      source: { type: "base64", media_type: image.mimeType, data: image.data },
    });
  }
  return `${JSON.stringify({ type: "user", message: { role: "user", content } })}\n`;
}

/** Strict JSON schema for the JSON reply object, with `name` limited to the tool names. */
export function replySchema(tools: readonly ToolDefinition[]): JsonObject {
  const names: JsonValue[] = tools.map((tool) => tool.name);
  const callSchema: JsonValue = {
    type: "object",
    properties: {
      name: { type: "string", enum: names },
      arguments: { type: "string" },
    },
    required: ["name", "arguments"],
    additionalProperties: false,
  };
  return {
    type: "object",
    properties: {
      calls: { type: "array", items: callSchema },
    },
    required: ["calls"],
    additionalProperties: false,
  };
}

function stripFence(text: string): string {
  let value = text.trim();
  if (value.startsWith("```") && value.endsWith("```") && value.length >= 6) {
    let inner = value.slice(3, -3);
    if (/^json(?:\s|$)/i.test(inner)) inner = inner.slice(4);
    value = inner.trim();
  }
  return value;
}

/** Turns the finished reply text into provider events. */
export function replyEvents(text: string): ProviderEvent[] {
  if (text.trim() === "") return [{ type: "finish", reason: "stop" }];
  const stripped = stripFence(text);
  let parsed: unknown;
  if (stripped !== "") {
    try {
      parsed = JSON.parse(stripped);
    } catch {
      parsed = null;
    }
  }
  if (isRecord(parsed) && Array.isArray(parsed["calls"])) {
    const rawCalls = parsed["calls"];
    const calls: Array<{ readonly name: string; readonly args: string }> = [];
    let valid = true;
    for (const raw of rawCalls) {
      if (!isRecord(raw)) {
        valid = false;
        break;
      }
      const name = raw["name"];
      const args = raw["arguments"];
      if (typeof name !== "string") {
        valid = false;
        break;
      }
      if (typeof args === "string") {
        calls.push({ name, args });
      } else if (isRecord(args)) {
        calls.push({ name, args: JSON.stringify(args) });
      } else {
        valid = false;
        break;
      }
    }
    if (valid) {
      const events: ProviderEvent[] = [];
      calls.forEach((call, index) => {
        events.push({
          type: "tool_call_start",
          index,
          id: `call_${randomUUID()}`,
          name: call.name,
        });
        if (call.args !== "") {
          events.push({ type: "tool_call_delta", index, argumentsDelta: call.args });
        }
        events.push({ type: "tool_call_end", index });
      });
      events.push({ type: "finish", reason: calls.length > 0 ? "tool_calls" : "stop" });
      return events;
    }
  }
  return [
    { type: "text_delta", text },
    { type: "finish", reason: "stop" },
  ];
}
