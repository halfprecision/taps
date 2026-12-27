import type { JsonObject, JsonValue } from "../domain/blocks.ts";
import { isRecord, parseJsonObject } from "../domain/blocks.ts";
import type { ProviderMessage } from "../providers/types.ts";

export interface CheckpointCall {
  readonly id: string;
  readonly name: string;
  readonly arguments: string;
  readonly extra?: JsonObject;
}

export interface CheckpointReply {
  readonly text: string;
  readonly calls: readonly CheckpointCall[];
  /** Tool outputs for the calls before `index`, in call order. */
  readonly outputs: readonly string[];
  /** Zero-based index of the call that is waiting for the answer. */
  readonly index: number;
}

export interface CheckpointState {
  readonly version: 1;
  readonly transcript: readonly ProviderMessage[];
  readonly steps: number;
  readonly nudged: boolean;
  readonly reply: CheckpointReply;
}

export function checkpointToJson(state: CheckpointState): JsonObject {
  return parseJsonObject(JSON.parse(JSON.stringify(state)) as unknown);
}

function parseCall(value: unknown): CheckpointCall | null {
  if (!isRecord(value)) return null;
  const id = value["id"];
  const name = value["name"];
  const args = value["arguments"];
  if (typeof id !== "string" || typeof name !== "string" || typeof args !== "string") return null;
  if (value["extra"] === undefined) return { id, name, arguments: args };
  let extra: JsonObject;
  try {
    extra = parseJsonObject(value["extra"]);
  } catch {
    return null;
  }
  return { id, name, arguments: args, extra };
}

function parseMessage(value: unknown): ProviderMessage | null {
  if (!isRecord(value)) return null;
  const role = value["role"];
  if (role === "user") {
    const text = value["text"];
    if (typeof text !== "string") return null;
    if (value["parts"] === undefined) return { role: "user", text };
    const rawParts = value["parts"];
    if (!Array.isArray(rawParts)) return null;
    const parts: Array<{ readonly type: "text"; readonly text: string } | { readonly type: "image"; readonly mimeType: string; readonly data: string }> = [];
    for (const part of rawParts) {
      if (!isRecord(part)) return null;
      if (part["type"] === "text" && typeof part["text"] === "string") {
        parts.push({ type: "text", text: part["text"] });
      } else if (
        part["type"] === "image" &&
        typeof part["mimeType"] === "string" &&
        typeof part["data"] === "string"
      ) {
        parts.push({ type: "image", mimeType: part["mimeType"], data: part["data"] });
      } else {
        return null;
      }
    }
    return { role: "user", text, parts };
  }
  if (role === "assistant") {
    const text = value["text"];
    const rawCalls = value["toolCalls"];
    if (typeof text !== "string" || !Array.isArray(rawCalls)) return null;
    const toolCalls = [];
    for (const rawCall of rawCalls) {
      const call = parseCall(rawCall);
      if (call === null) return null;
      toolCalls.push(call);
    }
    return { role: "assistant", text, toolCalls };
  }
  if (role === "tool") {
    const callId = value["callId"];
    const output = value["output"];
    if (typeof callId !== "string" || typeof output !== "string") return null;
    return { role: "tool", callId, output };
  }
  return null;
}

export function parseCheckpointState(json: string): CheckpointState | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(json);
  } catch {
    return null;
  }
  if (!isRecord(parsed)) return null;
  if (parsed["version"] !== 1) return null;
  const steps = parsed["steps"];
  const nudged = parsed["nudged"];
  if (typeof steps !== "number" || !Number.isSafeInteger(steps) || steps < 0) return null;
  if (typeof nudged !== "boolean") return null;
  const rawTranscript = parsed["transcript"];
  if (!Array.isArray(rawTranscript)) return null;
  const transcript: ProviderMessage[] = [];
  for (const item of rawTranscript) {
    const message = parseMessage(item);
    if (message === null) return null;
    transcript.push(message);
  }
  const rawReply = parsed["reply"];
  if (!isRecord(rawReply)) return null;
  const text = rawReply["text"];
  const rawCalls = rawReply["calls"];
  const rawOutputs = rawReply["outputs"];
  const index = rawReply["index"];
  if (typeof text !== "string" || !Array.isArray(rawCalls) || !Array.isArray(rawOutputs)) return null;
  if (typeof index !== "number" || !Number.isSafeInteger(index) || index < 0) return null;
  const calls: CheckpointCall[] = [];
  for (const item of rawCalls) {
    const call = parseCall(item);
    if (call === null) return null;
    calls.push(call);
  }
  if (index >= calls.length) return null;
  const outputs: string[] = [];
  for (const item of rawOutputs) {
    if (typeof item !== "string") return null;
    outputs.push(item);
  }
  if (outputs.length !== index) return null;
  return {
    version: 1,
    transcript,
    steps,
    nudged,
    reply: { text, calls, outputs, index },
  };
}

/** Converts a JSON value to the stored checkpoint shape without dropping fields. */
export function checkpointStateFromJson(value: JsonObject): CheckpointState | null {
  return parseCheckpointState(JSON.stringify(value as JsonValue));
}
