import type { Database } from "bun:sqlite";
import { isRecord } from "../domain/blocks.ts";
import { isApprovalMode, type ApprovalMode } from "../domain/approvals.ts";
import type { Connector, ConnectorTransport, HttpConnector, StdioConnector } from "../domain/connectors.ts";
import { nowIso } from "../domain/types.ts";

export type ManagedHttpConnector = HttpConnector & {
  readonly approval: ApprovalMode;
  readonly createdAt: string;
  readonly updatedAt: string;
};
export type ManagedStdioConnector = StdioConnector & {
  readonly approval: ApprovalMode;
  readonly createdAt: string;
  readonly updatedAt: string;
};
export type ManagedConnector = ManagedHttpConnector | ManagedStdioConnector;

export type ManagedConnectorInput =
  | {
      readonly id: string;
      readonly name: string;
      readonly transport: "streamable-http";
      readonly url: string;
      readonly headers: Readonly<Record<string, string>>;
      readonly enabled?: boolean | undefined;
      readonly approval?: ApprovalMode | undefined;
    }
  | {
      readonly id: string;
      readonly name: string;
      readonly transport: "stdio";
      readonly command: string;
      readonly args: readonly string[];
      readonly env: Readonly<Record<string, string>>;
      readonly enabled?: boolean | undefined;
      readonly approval?: ApprovalMode | undefined;
    };

export interface ManagedConnectorPatch {
  name?: string | undefined;
  enabled?: boolean | undefined;
  url?: string | undefined;
  headers?: Readonly<Record<string, string>> | undefined;
  command?: string | undefined;
  args?: readonly string[] | undefined;
  env?: Readonly<Record<string, string>> | undefined;
  approval?: ApprovalMode | undefined;
}

interface ConnectorRow {
  readonly id: string;
  readonly name: string;
  readonly transport: ConnectorTransport;
  readonly url: string | null;
  readonly headers_json: string | null;
  readonly command: string | null;
  readonly args_json: string | null;
  readonly env_json: string | null;
  readonly enabled: number;
  readonly approval: string;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS =
  "id, name, transport, url, headers_json, command, args_json, env_json, enabled, approval, created_at, updated_at";

function parseStringMap(text: string | null): Readonly<Record<string, string>> {
  if (text === null) return {};
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return {};
  }
  if (!isRecord(parsed)) return {};
  const entries: Array<readonly [string, string]> = [];
  for (const [key, value] of Object.entries(parsed)) {
    if (typeof value === "string") entries.push([key, value]);
  }
  return Object.fromEntries(entries);
}

function parseStringArray(text: string | null): readonly string[] {
  if (text === null) return [];
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  return parsed.filter((item): item is string => typeof item === "string");
}

function toConnector(row: ConnectorRow): ManagedConnector | null {
  const base = {
    id: row.id,
    name: row.name,
    enabled: row.enabled === 1,
    approval: isApprovalMode(row.approval) ? row.approval : ("changes" as const),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
  if (row.transport === "streamable-http") {
    if (row.url === null || row.headers_json === null) return null;
    return { ...base, transport: "streamable-http", url: row.url, headers: parseStringMap(row.headers_json) };
  }
  if (row.transport === "stdio") {
    if (row.command === null || row.args_json === null || row.env_json === null) return null;
    return {
      ...base,
      transport: "stdio",
      command: row.command,
      args: parseStringArray(row.args_json),
      env: parseStringMap(row.env_json),
    };
  }
  return null;
}

/**
 * Drops the in-memory config-only fields (passEnv) and keeps the persisted
 * connector shape used by the manager and the API.
 */
export function storedConnector(row: ManagedConnector): Connector {
  if (row.transport === "streamable-http") {
    return {
      id: row.id,
      name: row.name,
      enabled: row.enabled,
      transport: "streamable-http",
      url: row.url,
      headers: row.headers,
    };
  }
  return {
    id: row.id,
    name: row.name,
    enabled: row.enabled,
    transport: "stdio",
    command: row.command,
    args: row.args,
    env: row.env,
  };
}

export function insertConnector(db: Database, input: ManagedConnectorInput): ManagedConnector {
  const now = nowIso();
  const enabled = input.enabled ?? true;
  if (input.transport === "streamable-http") {
    const connector: ManagedHttpConnector = {
      id: input.id,
      name: input.name,
      transport: "streamable-http",
      url: input.url,
      headers: input.headers,
      enabled,
      approval: input.approval ?? "changes",
      createdAt: now,
      updatedAt: now,
    };
    db.run(
      "INSERT INTO mcp_connectors (id, name, transport, url, headers_json, command, args_json, env_json, enabled, approval, created_at, updated_at) VALUES (?, ?, ?, ?, ?, NULL, NULL, NULL, ?, ?, ?, ?)",
      [
        connector.id,
        connector.name,
        connector.transport,
        connector.url,
        JSON.stringify(connector.headers),
        connector.enabled ? 1 : 0,
        connector.approval,
        connector.createdAt,
        connector.updatedAt,
      ],
    );
    return connector;
  }
  const connector: ManagedStdioConnector = {
    id: input.id,
    name: input.name,
    transport: "stdio",
    command: input.command,
    args: input.args,
    env: input.env,
    enabled,
    approval: input.approval ?? "changes",
    createdAt: now,
    updatedAt: now,
  };
  db.run(
    "INSERT INTO mcp_connectors (id, name, transport, url, headers_json, command, args_json, env_json, enabled, approval, created_at, updated_at) VALUES (?, ?, ?, NULL, NULL, ?, ?, ?, ?, ?, ?, ?)",
    [
      connector.id,
      connector.name,
      connector.transport,
      connector.command,
      JSON.stringify(connector.args),
      JSON.stringify(connector.env),
      connector.enabled ? 1 : 0,
      connector.approval,
      connector.createdAt,
      connector.updatedAt,
    ],
  );
  return connector;
}

export function getConnector(db: Database, id: string): ManagedConnector | null {
  const row = db.query<ConnectorRow, [string]>(`SELECT ${COLUMNS} FROM mcp_connectors WHERE id = ?`).get(id);
  return row === null ? null : toConnector(row);
}

/** Oldest first. */
export function listConnectors(db: Database): ManagedConnector[] {
  const out: ManagedConnector[] = [];
  for (const row of db
    .query<ConnectorRow, []>(`SELECT ${COLUMNS} FROM mcp_connectors ORDER BY created_at ASC, rowid ASC`)
    .all()) {
    const connector = toConnector(row);
    if (connector !== null) out.push(connector);
  }
  return out;
}

export function updateConnector(db: Database, id: string, patch: ManagedConnectorPatch): ManagedConnector | null {
  const existing = getConnector(db, id);
  if (existing === null) return null;
  const updatedAt = nowIso();
  if (existing.transport === "streamable-http") {
    const next: ManagedHttpConnector = {
      ...existing,
      name: patch.name === undefined ? existing.name : patch.name,
      enabled: patch.enabled === undefined ? existing.enabled : patch.enabled,
      approval: patch.approval === undefined ? existing.approval : patch.approval,
      url: patch.url === undefined ? existing.url : patch.url,
      headers: patch.headers === undefined ? existing.headers : patch.headers,
      updatedAt,
    };
    db.run(
      "UPDATE mcp_connectors SET name = ?, url = ?, headers_json = ?, enabled = ?, approval = ?, updated_at = ? WHERE id = ?",
      [next.name, next.url, JSON.stringify(next.headers), next.enabled ? 1 : 0, next.approval, updatedAt, id],
    );
    return next;
  }
  const next: ManagedStdioConnector = {
    ...existing,
    name: patch.name === undefined ? existing.name : patch.name,
    enabled: patch.enabled === undefined ? existing.enabled : patch.enabled,
    approval: patch.approval === undefined ? existing.approval : patch.approval,
    command: patch.command === undefined ? existing.command : patch.command,
    args: patch.args === undefined ? existing.args : patch.args,
    env: patch.env === undefined ? existing.env : patch.env,
    updatedAt,
  };
  db.run(
    "UPDATE mcp_connectors SET name = ?, command = ?, args_json = ?, env_json = ?, enabled = ?, approval = ?, updated_at = ? WHERE id = ?",
    [
      next.name,
      next.command,
      JSON.stringify(next.args),
      JSON.stringify(next.env),
      next.enabled ? 1 : 0,
      next.approval,
      updatedAt,
      id,
    ],
  );
  return next;
}

export function removeConnector(db: Database, id: string): boolean {
  const result = db.run("DELETE FROM mcp_connectors WHERE id = ?", [id]);
  return result.changes > 0;
}

export function getConfigConnectorApproval(db: Database, connectorId: string): ApprovalMode {
  const row = db
    .query<{ approval: string }, [string]>("SELECT approval FROM config_connector_settings WHERE connector_id = ?")
    .get(connectorId);
  return row !== null && isApprovalMode(row.approval) ? row.approval : "changes";
}

export function setConfigConnectorApproval(db: Database, connectorId: string, approval: ApprovalMode): void {
  db.run(
    `INSERT INTO config_connector_settings (connector_id, approval, updated_at)
     VALUES (?, ?, ?)
     ON CONFLICT(connector_id) DO UPDATE SET approval = excluded.approval, updated_at = excluded.updated_at`,
    [connectorId, approval, nowIso()],
  );
}
