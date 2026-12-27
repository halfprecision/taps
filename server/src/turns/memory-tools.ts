import type { Database } from "bun:sqlite";
import { isRecord } from "../domain/blocks.ts";
import {
  parseMemoryBody,
  parseMemoryPath,
  parseMemoryPathFilter,
  parseMemoryQuery,
  parseMemoryTitle,
  type MemoryPathFilter,
} from "../domain/memory.ts";
import { containsSecret } from "../domain/memory-safety.ts";
import { nowIso } from "../domain/types.ts";
import type { ToolDefinition } from "../providers/types.ts";
import {
  clearForgottenFact,
  getMemoryNode,
  insertMemoryNode,
  listMemoryNodes,
  removeMemoryNode,
  searchMemoryNodes,
  updateMemoryNode,
  type MemoryNode,
} from "../store/memory.ts";

export const RECALL_MEMORY_TOOL_NAME = "recall_memory";
export const UPDATE_MEMORY_TOOL_NAME = "update_memory";
export const RECALL_BUDGET = 16000;

export const RECALL_MEMORY_TOOL: ToolDefinition = {
  name: RECALL_MEMORY_TOOL_NAME,
  description:
    "Search long-term memory kept across chats. Use it before writing a new memory or when you need to remember " +
    "the user, a rule, a person, a place, a thing or ongoing work. Returns a JSON object with matching memories, " +
    "newest or best match first, and how many were left out for size.",
  parameters: {
    type: "object",
    properties: {
      query: {
        type: "string",
        description:
          "Words to look for in memory paths, titles and bodies. All words must match; if none do, any word may match.",
      },
      path: {
        type: "string",
        description:
          'Path to limit results to: a path such as "rules" for that path exactly, or "world/" with a trailing slash for everything below it.',
      },
      limit: {
        type: "integer",
        minimum: 1,
        maximum: 20,
        description: "Maximum number of memories to return, 1 to 20. Defaults to 8.",
      },
    },
    additionalProperties: false,
  },
};

export const UPDATE_MEMORY_TOOL: ToolDefinition = {
  name: UPDATE_MEMORY_TOOL_NAME,
  description:
    "Create, change or permanently delete one long-term memory node kept across chats. " +
    'Use these paths: "profile" for facts about the user, "rules" for standing instructions, ' +
    '"world/<entity>" for people, places and things, and "workstreams/<name>" for ongoing work. ' +
    'A finished workstream moves to "archive/<name>" or is forgotten. ' +
    "Recall first and update an existing memory instead of writing a duplicate. " +
    "Forget is permanent. Never store passwords or keys.",
  parameters: {
    type: "object",
    properties: {
      action: {
        type: "string",
        enum: ["write", "update", "forget"],
        description:
          'What to do: "write" creates a node, "update" changes fields of an existing node, "forget" deletes it permanently.',
      },
      id: {
        type: "string",
        description: "Id of the memory to change or forget. Required for update and forget, not allowed for write.",
      },
      path: {
        type: "string",
        description:
          'Memory path of lowercase slash-separated segments, such as "profile", "rules", "world/paris" or "workstreams/launch". Required for write.',
      },
      title: { type: "string", description: "Short title, 1 to 200 characters. Required for write." },
      body: {
        type: "string",
        description: "Memory text, 1 to 4000 characters. A new body replaces the whole old body.",
      },
    },
    required: ["action"],
    additionalProperties: false,
  },
};

export const MEMORY_TOOLS: readonly ToolDefinition[] = [RECALL_MEMORY_TOOL, UPDATE_MEMORY_TOOL];

export function isMemoryTool(name: string): boolean {
  return name === RECALL_MEMORY_TOOL_NAME || name === UPDATE_MEMORY_TOOL_NAME;
}

export interface MemoryToolResult {
  readonly valid: boolean;
  readonly ok: boolean;
  readonly output: string;
}

function invalid(reason: string): MemoryToolResult {
  return { valid: false, ok: false, output: `error: ${reason}` };
}

function failed(reason: string): MemoryToolResult {
  return { valid: true, ok: false, output: `error: ${reason}` };
}

function succeeded(output: string): MemoryToolResult {
  return { valid: true, ok: true, output };
}

function parseArguments(raw: string): { readonly ok: true; readonly value: Record<string, unknown> } | { readonly ok: false; readonly reason: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, reason: "The arguments are not valid JSON." };
  }
  if (!isRecord(parsed)) {
    return { ok: false, reason: "The arguments must be a JSON object." };
  }
  return { ok: true, value: parsed };
}

function parseId(value: unknown): { readonly ok: true; readonly value: string } | { readonly ok: false; readonly reason: string } {
  if (typeof value !== "string") return { ok: false, reason: 'Field "id" must be a string.' };
  const trimmed = value.trim();
  if (trimmed.length === 0) return { ok: false, reason: 'Field "id" must not be empty.' };
  return { ok: true, value: trimmed };
}

function toRecallResult(node: MemoryNode): {
  readonly id: string;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly updatedAt: string;
  readonly shared: boolean;
} {
  return {
    id: node.id,
    path: node.path,
    title: node.title,
    body: node.body,
    updatedAt: node.updatedAt,
    shared: node.botId === null,
  };
}

function recallOutput(found: readonly MemoryNode[]): string {
  if (found.length === 0) return JSON.stringify({ results: [], omitted: 0 });
  const results: ReturnType<typeof toRecallResult>[] = [];
  let output = "";
  for (const node of found) {
    const result = toRecallResult(node);
    const next = [...results, result];
    const candidate = JSON.stringify({ results: next, omitted: found.length - next.length });
    if (results.length === 0 || candidate.length <= RECALL_BUDGET) {
      results.push(result);
      output = candidate;
    } else {
      break;
    }
  }
  return output;
}

function runRecall(db: Database, botId: string, args: Record<string, unknown>): MemoryToolResult {
  for (const key of Object.keys(args)) {
    if (key !== "query" && key !== "path" && key !== "limit") {
      return invalid(`Unknown field "${key}".`);
    }
  }
  const hasQuery = args["query"] !== undefined;
  const hasPath = args["path"] !== undefined;
  if (!hasQuery && !hasPath) {
    return invalid('Provide at least one of "query" or "path".');
  }
  let query: string | undefined;
  if (hasQuery) {
    const parsed = parseMemoryQuery(args["query"]);
    if (!parsed.ok) return invalid(parsed.reason);
    query = parsed.value;
  }
  let path: MemoryPathFilter | undefined;
  if (hasPath) {
    const parsed = parseMemoryPathFilter(args["path"]);
    if (!parsed.ok) return invalid(parsed.reason);
    path = parsed.value;
  }
  let limit = 8;
  if (args["limit"] !== undefined) {
    const raw = args["limit"];
    if (typeof raw !== "number" || !Number.isInteger(raw) || raw < 1 || raw > 20) {
      return invalid('Field "limit" must be an integer from 1 to 20.');
    }
    limit = raw;
  }

  let found: MemoryNode[];
  const now = nowIso();
  if (query !== undefined) {
    found = searchMemoryNodes(db, query, {
      botId,
      path,
      limit,
      match: "all",
      status: "active",
      excludeExpiredAt: now,
    });
    if (found.length === 0) {
      found = searchMemoryNodes(db, query, {
        botId,
        path,
        limit,
        match: "any",
        status: "active",
        excludeExpiredAt: now,
      });
    }
  } else {
    found = listMemoryNodes(db, { botId, path, limit, status: "active", excludeExpiredAt: now });
  }
  return succeeded(recallOutput(found));
}

function canManage(node: MemoryNode | null, botId: string): node is MemoryNode {
  return node !== null && (node.botId === null || node.botId === botId);
}

function runUpdate(db: Database, botId: string, args: Record<string, unknown>): MemoryToolResult {
  const action = args["action"];
  if (action === undefined) return invalid('Field "action" is required and must be "write", "update" or "forget".');
  if (typeof action !== "string") {
    return invalid('Field "action" must be a string: "write", "update" or "forget".');
  }
  if (action !== "write" && action !== "update" && action !== "forget") {
    return invalid('Field "action" must be "write", "update" or "forget".');
  }

  const allowed: readonly string[] =
    action === "write"
      ? ["action", "path", "title", "body"]
      : action === "update"
        ? ["action", "id", "path", "title", "body"]
        : ["action", "id"];
  for (const key of Object.keys(args)) {
    if (!allowed.includes(key)) {
      return invalid(`Field "${key}" is not allowed for "${action}".`);
    }
  }

  if (action === "write") {
    for (const field of ["path", "title", "body"] as const) {
      if (args[field] === undefined) return invalid(`Field "${field}" is required for "write".`);
    }
    const path = parseMemoryPath(args["path"]);
    if (!path.ok) return invalid(path.reason);
    const title = parseMemoryTitle(args["title"]);
    if (!title.ok) return invalid(title.reason);
    const body = parseMemoryBody(args["body"]);
    if (!body.ok) return invalid(body.reason);
    if (containsSecret(title.value, body.value)) {
      return failed("Passwords, keys, tokens, and payment card numbers cannot be stored in memory.");
    }
    clearForgottenFact(db, botId, title.value, body.value);
    const node = insertMemoryNode(db, {
      botId,
      path: path.value,
      title: title.value,
      body: body.value,
      origin: "tool",
      confidence: "confirmed",
    });
    return succeeded(JSON.stringify({ saved: { id: node.id, path: node.path, title: node.title } }));
  }

  if (args["id"] === undefined) return invalid(`Field "id" is required for "${action}".`);
  const id = parseId(args["id"]);
  if (!id.ok) return invalid(id.reason);

  if (action === "forget") {
    const existing = getMemoryNode(db, id.value);
    if (!canManage(existing, botId)) return failed("No memory has this id.");
    if (!removeMemoryNode(db, existing.id)) return failed("No memory has this id.");
    return succeeded(JSON.stringify({ forgotten: existing.id }));
  }

  if (args["path"] === undefined && args["title"] === undefined && args["body"] === undefined) {
    return invalid('Provide at least one of "path", "title" or "body" for "update".');
  }
  let path: string | undefined;
  if (args["path"] !== undefined) {
    const parsed = parseMemoryPath(args["path"]);
    if (!parsed.ok) return invalid(parsed.reason);
    path = parsed.value;
  }
  let title: string | undefined;
  if (args["title"] !== undefined) {
    const parsed = parseMemoryTitle(args["title"]);
    if (!parsed.ok) return invalid(parsed.reason);
    title = parsed.value;
  }
  let body: string | undefined;
  if (args["body"] !== undefined) {
    const parsed = parseMemoryBody(args["body"]);
    if (!parsed.ok) return invalid(parsed.reason);
    body = parsed.value;
  }
  const existing = getMemoryNode(db, id.value);
  if (!canManage(existing, botId) || existing.status !== "active") return failed("No memory has this id.");
  const nextTitle = title ?? existing.title;
  const nextBody = body ?? existing.body;
  if (containsSecret(nextTitle, nextBody)) {
    return failed("Passwords, keys, tokens, and payment card numbers cannot be stored in memory.");
  }
  const updated = updateMemoryNode(db, existing.id, { path, title, body, confidence: "confirmed" });
  if (updated === null) return failed("No memory has this id.");
  clearForgottenFact(db, updated.botId, updated.title, updated.body);
  return succeeded(JSON.stringify({ saved: { id: updated.id, path: updated.path, title: updated.title } }));
}

/**
 * Runs one memory tool call. Bad arguments give valid: false; a semantic
 * failure such as an unknown id gives valid: true, ok: false. Database errors
 * propagate so the caller can report them and roll back only the tool's work.
 */
export function runMemoryTool(db: Database, botId: string, name: string, rawArguments: string): MemoryToolResult {
  if (!isMemoryTool(name)) return invalid(`Unknown memory tool "${name}".`);
  const parsed = parseArguments(rawArguments);
  if (!parsed.ok) return invalid(parsed.reason);
  return name === RECALL_MEMORY_TOOL_NAME
    ? runRecall(db, botId, parsed.value)
    : runUpdate(db, botId, parsed.value);
}
