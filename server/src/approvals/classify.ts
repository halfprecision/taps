import type { ApprovalMode, ApprovalRisk } from "../domain/approvals.ts";
import type { McpTool } from "../mcp/session.ts";

export type ToolClass = "read" | "change" | "permanent";

export const FINAL_VERBS: ReadonlySet<string> = new Set([
  "delete",
  "remove",
  "destroy",
  "drop",
  "purge",
  "erase",
  "wipe",
  "send",
  "pay",
  "purchase",
  "buy",
  "transfer",
  "cancel",
  "revoke",
]);

export const PUBLISH_WORDS: ReadonlySet<string> = new Set([
  "post",
  "publish",
  "reply",
  "forward",
  "share",
  "submit",
  "merge",
  "deploy",
  "invite",
  "email",
  "unsubscribe",
  "archive",
]);

/** Splits identifiers into lowercase words at separators and camelCase borders. */
export function splitWords(text: string): string[] {
  const spaced = text
    .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
    .replace(/([A-Z]+)([A-Z][a-z])/g, "$1 $2")
    .replace(/[^A-Za-z0-9]+/g, " ");
  return spaced
    .split(/\s+/)
    .filter((word) => word.length > 0)
    .map((word) => word.toLowerCase());
}

/**
 * Classifies an MCP tool from its name and annotation hints. Hints are only
 * hints: missing, unknown or contradictory hints fall back to `permanent`.
 */
export function classifyTool(
  tool: Pick<McpTool, "name" | "annotations">,
): ToolClass {
  const words = splitWords(tool.name);
  const hasFinal = words.some((word) => FINAL_VERBS.has(word));
  const hasPublish = words.some((word) => PUBLISH_WORDS.has(word));
  const { readOnly, destructive } = tool.annotations;
  if (readOnly === true && destructive !== true && !hasFinal) return "read";
  if (destructive === false && !hasFinal && !hasPublish) return "change";
  return "permanent";
}

export function needsApproval(mode: ApprovalMode, toolClass: ToolClass): boolean {
  if (mode === "never") return false;
  if (mode === "always") return true;
  return toolClass !== "read";
}

export function approvalRisk(toolClass: ToolClass, factsCut: boolean): ApprovalRisk {
  if (toolClass === "permanent" || factsCut) return "permanent";
  return "normal";
}
