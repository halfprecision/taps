import { isImageMimeType } from "./attachments.ts";

export type JsonValue = string | number | boolean | null | JsonValue[] | { [key: string]: JsonValue };
export type JsonObject = { [key: string]: JsonValue };

export class BlockError extends Error {
  override readonly name = "BlockError";
}

export type MessageBlock =
  | { readonly type: "text"; readonly text: string }
  | { readonly type: "tool_call"; readonly callId: string; readonly name: string; readonly arguments: JsonObject }
  | { readonly type: "tool_result"; readonly callId: string; readonly name: string; readonly ok: boolean; readonly output: string }
  | { readonly type: "status"; readonly state: "info" | "working" | "done" | "error"; readonly text: string }
  | {
      readonly type: "approval";
      readonly approvalId: string;
      readonly title: string;
      readonly state: "pending" | "approved" | "denied";
      readonly answeredAt?: string;
      readonly outcome?: "expired";
      readonly choice?: string;
    }
  | {
      readonly type: "image";
      readonly attachmentId: string;
      readonly mimeType: string;
      readonly filename: string;
      readonly sizeBytes: number;
    }
  | {
      readonly type: "file";
      readonly attachmentId: string;
      readonly mimeType: string;
      readonly filename: string;
      readonly sizeBytes: number;
    };

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Validates an unknown value as a JSON object, recursively. Throws BlockError on anything that is not plain JSON. */
export function parseJsonObject(value: unknown): JsonObject {
  if (!isRecord(value)) throw new BlockError("Expected a JSON object.");
  const out: Record<string, JsonValue> = {};
  for (const [key, item] of Object.entries(value)) {
    out[key] = parseJsonValue(item);
  }
  return out;
}

function parseJsonValue(value: unknown): JsonValue {
  if (value === null || typeof value === "string" || typeof value === "boolean") return value;
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw new BlockError("JSON numbers must be finite.");
    return value;
  }
  if (Array.isArray(value)) return value.map((item) => parseJsonValue(item));
  if (isRecord(value)) return parseJsonObject(value);
  throw new BlockError("Value is not valid JSON.");
}

/** Validates an unknown value as a message block. Used on every write and every read of block data. */
export function parseBlock(value: unknown): MessageBlock {
  if (!isRecord(value)) throw new BlockError("Block must be an object.");
  const type = value["type"];
  if (typeof type !== "string") throw new BlockError("Block is missing a type.");
  switch (type) {
    case "text": {
      const text = value["text"];
      if (typeof text !== "string") throw new BlockError("Text block is missing a text string.");
      return { type: "text", text };
    }
    case "tool_call": {
      const callId = value["callId"];
      const name = value["name"];
      if (typeof callId !== "string") throw new BlockError("Tool call block is missing a callId string.");
      if (typeof name !== "string") throw new BlockError("Tool call block is missing a name string.");
      return { type: "tool_call", callId, name, arguments: parseJsonObject(value["arguments"]) };
    }
    case "tool_result": {
      const callId = value["callId"];
      const name = value["name"];
      const ok = value["ok"];
      const output = value["output"];
      if (typeof callId !== "string") throw new BlockError("Tool result block is missing a callId string.");
      if (typeof name !== "string") throw new BlockError("Tool result block is missing a name string.");
      if (typeof ok !== "boolean") throw new BlockError("Tool result block is missing an ok boolean.");
      if (typeof output !== "string") throw new BlockError("Tool result block is missing an output string.");
      return { type: "tool_result", callId, name, ok, output };
    }
    case "status": {
      const state = value["state"];
      const text = value["text"];
      if (state !== "info" && state !== "working" && state !== "done" && state !== "error") {
        throw new BlockError("Status block has an unknown state.");
      }
      if (typeof text !== "string") throw new BlockError("Status block is missing a text string.");
      return { type: "status", state, text };
    }
    case "approval": {
      const approvalId = value["approvalId"];
      const title = value["title"];
      const state = value["state"];
      if (typeof approvalId !== "string") throw new BlockError("Approval block is missing an approvalId string.");
      if (typeof title !== "string") throw new BlockError("Approval block is missing a title string.");
      if (state !== "pending" && state !== "approved" && state !== "denied") {
        throw new BlockError("Approval block has an unknown state.");
      }
      const answeredAt = value["answeredAt"];
      if (answeredAt !== undefined && typeof answeredAt !== "string") {
        throw new BlockError("Approval block answeredAt must be a string.");
      }
      const outcome = value["outcome"];
      if (outcome !== undefined && outcome !== "expired") {
        throw new BlockError("Approval block has an unknown outcome.");
      }
      const choice = value["choice"];
      if (choice !== undefined && typeof choice !== "string") {
        throw new BlockError("Approval block choice must be a string.");
      }
      return {
        type: "approval",
        approvalId,
        title,
        state,
        ...(answeredAt === undefined ? {} : { answeredAt }),
        ...(outcome === undefined ? {} : { outcome }),
        ...(choice === undefined ? {} : { choice }),
      };
    }
    case "image":
    case "file": {
      const attachmentId = value["attachmentId"];
      const mimeType = value["mimeType"];
      const filename = value["filename"];
      const sizeBytes = value["sizeBytes"];
      if (typeof attachmentId !== "string") {
        throw new BlockError("Attachment block is missing an attachmentId string.");
      }
      if (typeof mimeType !== "string") throw new BlockError("Attachment block is missing a mimeType string.");
      if (typeof filename !== "string") throw new BlockError("Attachment block is missing a filename string.");
      if (typeof sizeBytes !== "number" || !Number.isSafeInteger(sizeBytes) || sizeBytes < 0) {
        throw new BlockError("Attachment block sizeBytes must be a non-negative safe integer.");
      }
      if (type === "image" && !isImageMimeType(mimeType)) {
        throw new BlockError("Image block has a mime type that is not an image.");
      }
      if (type === "file" && isImageMimeType(mimeType)) {
        throw new BlockError("File block has an image mime type.");
      }
      return { type, attachmentId, mimeType, filename, sizeBytes };
    }
    default:
      throw new BlockError(`Unknown block type "${type}".`);
  }
}

function blockData(block: MessageBlock): Record<string, JsonValue> {
  switch (block.type) {
    case "text":
      return { text: block.text };
    case "tool_call":
      return { callId: block.callId, name: block.name, arguments: block.arguments };
    case "tool_result":
      return { callId: block.callId, name: block.name, ok: block.ok, output: block.output };
    case "status":
      return { state: block.state, text: block.text };
    case "approval":
      return {
        approvalId: block.approvalId,
        title: block.title,
        state: block.state,
        ...(block.answeredAt === undefined ? {} : { answeredAt: block.answeredAt }),
        ...(block.outcome === undefined ? {} : { outcome: block.outcome }),
        ...(block.choice === undefined ? {} : { choice: block.choice }),
      };
    case "image":
    case "file":
      return {
        attachmentId: block.attachmentId,
        mimeType: block.mimeType,
        filename: block.filename,
        sizeBytes: block.sizeBytes,
      };
  }
}

/** Serializes a block for storage: the data column holds the block without its type. Validates first. */
export function encodeBlock(block: MessageBlock): string {
  return JSON.stringify(blockData(parseBlock(block)));
}

/** Reads a stored block row back. The type column is authoritative; the data is validated. */
export function decodeBlock(type: string, data: string): MessageBlock {
  let parsed: unknown;
  try {
    parsed = JSON.parse(data);
  } catch {
    throw new BlockError("Block data is not valid JSON.");
  }
  if (!isRecord(parsed)) throw new BlockError("Block data must be a JSON object.");
  return parseBlock({ ...parsed, type });
}
