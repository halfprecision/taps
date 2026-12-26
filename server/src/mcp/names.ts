import { createHash } from "node:crypto";

const MAX_NAME_LENGTH = 64;
const HASH_LENGTH = 8;

function sanitizeToolName(toolName: string): string {
  let out = "";
  for (const char of toolName) {
    out += /^[A-Za-z0-9_-]$/.test(char) ? char : "_";
  }
  return out;
}

/**
 * The tool name offered to a model: `mcp__<id>__<tool>`. Characters outside
 * the safe set become `_`; when that changes anything or the name is too long,
 * the tool part is cut and suffixed with a hash of the original tool name.
 */
export function offeredToolName(connectorId: string, toolName: string): string {
  const prefix = `mcp__${connectorId}__`;
  const sanitized = sanitizeToolName(toolName);
  const full = `${prefix}${sanitized}`;
  if (sanitized === toolName && full.length <= MAX_NAME_LENGTH) return full;
  const hash = createHash("sha256").update(toolName).digest("hex").slice(0, HASH_LENGTH);
  const available = Math.max(0, MAX_NAME_LENGTH - prefix.length - 1 - HASH_LENGTH);
  return `${prefix}${sanitized.slice(0, available)}_${hash}`;
}
