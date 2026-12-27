import type { Database } from "bun:sqlite";
import { nowIso } from "../domain/types.ts";
import type { ReasoningEffort } from "../providers/responses.ts";

export type ManagedProviderKind = "chat-completions" | "openai-responses" | "codex-cli" | "claude-cli" | "vibe-cli";

export interface ManagedProvider {
  readonly id: string;
  readonly kind: ManagedProviderKind;
  readonly name: string;
  readonly baseUrl: string | null;
  readonly apiKey: string | null;
  readonly defaultModel: string | null;
  readonly reasoningEffort: ReasoningEffort | null;
  readonly enabled: boolean;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export interface ManagedProviderInput {
  readonly id: string;
  readonly kind: ManagedProviderKind;
  readonly name: string;
  readonly baseUrl?: string | null | undefined;
  readonly apiKey?: string | null | undefined;
  readonly defaultModel?: string | null | undefined;
  readonly reasoningEffort?: ReasoningEffort | null | undefined;
  readonly enabled?: boolean | undefined;
}

export interface ManagedProviderPatch {
  name?: string | undefined;
  baseUrl?: string | null | undefined;
  apiKey?: string | null | undefined;
  defaultModel?: string | null | undefined;
  reasoningEffort?: ReasoningEffort | null | undefined;
  enabled?: boolean | undefined;
}

interface ProviderRow {
  readonly id: string;
  readonly kind: ManagedProviderKind;
  readonly name: string;
  readonly base_url: string | null;
  readonly api_key: string | null;
  readonly default_model: string | null;
  readonly reasoning_effort: ReasoningEffort | null;
  readonly enabled: number;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS =
  "id, kind, name, base_url, api_key, default_model, reasoning_effort, enabled, created_at, updated_at";

function toProvider(row: ProviderRow): ManagedProvider {
  return {
    id: row.id,
    kind: row.kind,
    name: row.name,
    baseUrl: row.base_url,
    apiKey: row.api_key,
    defaultModel: row.default_model,
    reasoningEffort: row.reasoning_effort,
    enabled: row.enabled === 1,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

export function insertProvider(db: Database, input: ManagedProviderInput): ManagedProvider {
  const now = nowIso();
  const provider: ManagedProvider = {
    id: input.id,
    kind: input.kind,
    name: input.name,
    baseUrl: input.baseUrl ?? null,
    apiKey: input.apiKey ?? null,
    defaultModel: input.defaultModel ?? null,
    reasoningEffort: input.reasoningEffort ?? null,
    enabled: input.enabled ?? true,
    createdAt: now,
    updatedAt: now,
  };
  db.run(
    "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, reasoning_effort, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    [
      provider.id,
      provider.kind,
      provider.name,
      provider.baseUrl,
      provider.apiKey,
      provider.defaultModel,
      provider.reasoningEffort,
      provider.enabled ? 1 : 0,
      provider.createdAt,
      provider.updatedAt,
    ],
  );
  return provider;
}

export function getProvider(db: Database, id: string): ManagedProvider | null {
  const row = db.query<ProviderRow, [string]>(`SELECT ${COLUMNS} FROM managed_providers WHERE id = ?`).get(id);
  return row === null ? null : toProvider(row);
}

/** Oldest first. */
export function listProviders(db: Database): ManagedProvider[] {
  return db
    .query<ProviderRow, []>(`SELECT ${COLUMNS} FROM managed_providers ORDER BY created_at ASC, rowid ASC`)
    .all()
    .map((row) => toProvider(row));
}

export function updateProvider(db: Database, id: string, patch: ManagedProviderPatch): ManagedProvider | null {
  const existing = getProvider(db, id);
  if (existing === null) return null;
  const next = {
    name: patch.name === undefined ? existing.name : patch.name,
    baseUrl: patch.baseUrl === undefined ? existing.baseUrl : patch.baseUrl,
    apiKey: patch.apiKey === undefined ? existing.apiKey : patch.apiKey,
    defaultModel: patch.defaultModel === undefined ? existing.defaultModel : patch.defaultModel,
    reasoningEffort: patch.reasoningEffort === undefined ? existing.reasoningEffort : patch.reasoningEffort,
    enabled: patch.enabled === undefined ? existing.enabled : patch.enabled,
  };
  const updatedAt = nowIso();
  db.run(
    "UPDATE managed_providers SET name = ?, base_url = ?, api_key = ?, default_model = ?, reasoning_effort = ?, enabled = ?, updated_at = ? WHERE id = ?",
    [
      next.name,
      next.baseUrl,
      next.apiKey,
      next.defaultModel,
      next.reasoningEffort,
      next.enabled ? 1 : 0,
      updatedAt,
      id,
    ],
  );
  return { ...existing, ...next, updatedAt };
}

export function removeProvider(db: Database, id: string): boolean {
  const result = db.run("DELETE FROM managed_providers WHERE id = ?", [id]);
  return result.changes > 0;
}

export function countProviderUse(db: Database, id: string): { bots: number; runningTurns: number } {
  const bots =
    db.query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM bots WHERE provider = ?").get(id)?.n ?? 0;
  const runningTurns =
    db
      .query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM turns WHERE provider = ? AND status = 'running'")
      .get(id)?.n ?? 0;
  return { bots, runningTurns };
}
