import { cutTaskText } from "../domain/tasks.ts";
import { isRecord } from "../domain/blocks.ts";
import { McpError, wellFormedSlice } from "./errors.ts";

export const MAX_TOOL_OUTPUT_LENGTH = 50_000;
const MAX_FIELD_LENGTH = 200;

export interface McpToolResult {
  readonly ok: boolean;
  readonly output: string;
}

function cut(value: unknown): string {
  return typeof value === "string" ? wellFormedSlice(value, MAX_FIELD_LENGTH) : "";
}

function base64Bytes(data: unknown): number {
  if (typeof data !== "string") return 0;
  try {
    return Buffer.from(data, "base64").byteLength;
  } catch {
    return 0;
  }
}

function mediaEntry(block: Record<string, unknown>, kind: "image" | "audio"): string {
  const mimeType = cut(block["mimeType"]);
  return `[${kind}, ${mimeType}, ${base64Bytes(block["data"])} bytes: not shown]`;
}

function blockOutput(block: unknown): { readonly text: string; readonly isText: boolean } {
  if (!isRecord(block)) {
    return { text: "[unknown: not shown]", isText: false };
  }
  const type = block["type"];
  if (type === "text") {
    const text = block["text"];
    return { text: typeof text === "string" ? text.toWellFormed() : "", isText: true };
  }
  if (type === "image") return { text: mediaEntry(block, "image"), isText: false };
  if (type === "audio") return { text: mediaEntry(block, "audio"), isText: false };
  if (type === "resource") {
    const resource = block["resource"];
    if (isRecord(resource)) {
      const text = resource["text"];
      if (typeof text === "string") return { text: text.toWellFormed(), isText: false };
      const uri = cut(resource["uri"]);
      return { text: `[resource ${uri}: not shown]`, isText: false };
    }
    return { text: "[resource: not shown]", isText: false };
  }
  if (type === "resource_link") {
    const name = cut(block["name"]);
    const uri = cut(block["uri"]);
    return { text: `[link ${name}: ${uri}]`, isText: false };
  }
  const label = typeof type === "string" ? wellFormedSlice(type, MAX_FIELD_LENGTH) : "unknown";
  return { text: `[${label}: not shown]`, isText: false };
}

/** Turns a tools/call result into the ok flag and text shown to the model. */
export function formatToolResult(result: unknown): McpToolResult {
  if (!isRecord(result)) throw new McpError("protocol");
  const rawContent = result["content"];
  if (rawContent !== undefined && !Array.isArray(rawContent)) throw new McpError("protocol");
  const blocks = Array.isArray(rawContent) ? rawContent : [];
  const parts: string[] = [];
  let hasTextBlock = false;
  for (const block of blocks) {
    const formatted = blockOutput(block);
    if (formatted.isText) hasTextBlock = true;
    if (formatted.text !== "") parts.push(formatted.text);
  }
  if (!hasTextBlock && isRecord(result["structuredContent"])) {
    try {
      parts.push(JSON.stringify(result["structuredContent"]).toWellFormed());
    } catch {
      // Ignore values that cannot be serialized.
    }
  }
  let output = parts.length === 0 ? "(no output)" : parts.join("\n");
  const isError = result["isError"] === true;
  if (isError) output = `error: ${output}`;
  return { ok: !isError, output: cutTaskText(output, MAX_TOOL_OUTPUT_LENGTH) };
}
