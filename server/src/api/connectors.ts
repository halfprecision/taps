import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { isRecord } from "../domain/blocks.ts";
import { isApprovalMode, type ApprovalMode } from "../domain/approvals.ts";
import {
  checkArgs,
  checkCommand,
  checkConnectorId,
  checkConnectorUrl,
  checkEnv,
  checkEnvName,
  checkEnvValue,
  checkHeaderName,
  checkHeaderValue,
  checkHeaders,
  MAX_CONNECTORS,
  MAX_NAME_LENGTH,
  type ConnectorTransport,
} from "../domain/connectors.ts";
import type { ConnectorManager } from "../mcp/manager.ts";
import * as store from "../store/connectors.ts";
import { ApiError, notFound } from "./errors.ts";
import {
  expectObject,
  invalidRequest,
  readJsonBody,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

export interface ConnectorRouteDeps {
  readonly db: Database;
  readonly manager: ConnectorManager;
}

const HTTP_CREATE_FIELDS = ["id", "name", "transport", "enabled", "url", "headers", "approval"] as const;
const STDIO_CREATE_FIELDS = ["id", "name", "transport", "enabled", "command", "args", "env", "approval"] as const;
const HTTP_PATCH_FIELDS = ["name", "enabled", "url", "headers", "approval"] as const;
const STDIO_PATCH_FIELDS = ["name", "enabled", "command", "args", "env", "approval"] as const;

function readTransport(body: Record<string, unknown>): ConnectorTransport {
  const raw = body["transport"];
  if (raw === undefined) throw invalidRequest('Field "transport" is required.');
  if (raw !== "streamable-http" && raw !== "stdio") {
    throw invalidRequest('Field "transport" must be streamable-http or stdio.');
  }
  return raw;
}

function readOptionalBoolean(body: Record<string, unknown>, field: string): boolean | undefined {
  const raw = body[field];
  if (raw === undefined) return undefined;
  if (typeof raw !== "boolean") throw invalidRequest(`Field "${field}" must be a boolean.`);
  return raw;
}

function readApproval(body: Record<string, unknown>): ApprovalMode | undefined {
  const raw = body["approval"];
  if (raw === undefined) return undefined;
  if (!isApprovalMode(raw)) {
    throw invalidRequest('Field "approval" must be changes, always or never.');
  }
  return raw;
}

function readUrl(body: Record<string, unknown>): string {
  const url = readRequiredString(body, "url", 1, 2000);
  const problem = checkConnectorUrl(url);
  if (problem !== null) throw invalidRequest(`Field "url" ${problem}`);
  return url;
}

function readCommand(body: Record<string, unknown>): string {
  const command = readRequiredString(body, "command", 1, 500);
  const problem = checkCommand(command);
  if (problem !== null) throw invalidRequest(`Field "command" ${problem}`);
  return command;
}

function readHeadersInput(raw: unknown): Record<string, string> {
  if (!isRecord(raw)) throw invalidRequest('Field "headers" must be an object of strings.');
  const entries: Array<readonly [string, string]> = [];
  for (const [name, value] of Object.entries(raw)) {
    if (typeof value !== "string") throw invalidRequest('Field "headers" must be an object of strings.');
    entries.push([name, value.trim()]);
  }
  const headers = Object.fromEntries(entries);
  const problem = checkHeaders(headers);
  if (problem !== null) throw invalidRequest(`Field "headers" ${problem}`);
  return headers;
}

function readEnvInput(raw: unknown): Record<string, string> {
  if (!isRecord(raw)) throw invalidRequest('Field "env" must be an object of strings.');
  const entries: Array<readonly [string, string]> = [];
  for (const [name, value] of Object.entries(raw)) {
    if (typeof value !== "string") throw invalidRequest('Field "env" must be an object of strings.');
    entries.push([name, value]);
  }
  const env = Object.fromEntries(entries);
  const problem = checkEnv(env);
  if (problem !== null) throw invalidRequest(`Field "env" ${problem}`);
  return env;
}

function readArgsInput(raw: unknown): readonly string[] {
  const problem = checkArgs(raw);
  if (problem !== null) throw invalidRequest(`Field "args" ${problem}`);
  return [...(raw as string[])];
}

function stdioDisabled(): ApiError {
  return new ApiError(
    403,
    "stdio_connectors_disabled",
    "Local command connectors are not allowed on this server.",
  );
}

function connectorReadOnly(): ApiError {
  return new ApiError(
    403,
    "connector_read_only",
    "This connector is set in the server's configuration and can only be changed there.",
  );
}

function differentOrigin(oldUrl: string, newUrl: string): boolean {
  try {
    return new URL(oldUrl).origin !== new URL(newUrl).origin;
  } catch {
    return true;
  }
}

function connectionChanged(oldRow: store.ManagedConnector, nextRow: store.ManagedConnector): boolean {
  if (oldRow.enabled !== nextRow.enabled) return true;
  if (oldRow.transport !== nextRow.transport) return true;
  if (oldRow.transport === "streamable-http" && nextRow.transport === "streamable-http") {
    if (oldRow.url !== nextRow.url) return true;
    return JSON.stringify(oldRow.headers) !== JSON.stringify(nextRow.headers);
  }
  if (oldRow.transport === "stdio" && nextRow.transport === "stdio") {
    return (
      oldRow.command !== nextRow.command ||
      JSON.stringify(oldRow.args) !== JSON.stringify(nextRow.args) ||
      JSON.stringify(oldRow.env) !== JSON.stringify(nextRow.env)
    );
  }
  return true;
}

export function listConnectorsResponse(deps: ConnectorRouteDeps): Response {
  return Response.json({
    connectors: deps.manager.list(),
    canManageConnectors: deps.manager.canManage,
    requiresAdminToken: deps.manager.requiresAdminToken,
    stdioConnectorsAllowed: deps.manager.stdioAllowed,
  });
}

export async function createConnector(
  request: Request,
  deps: ConnectorRouteDeps,
  server?: Server<undefined>,
): Promise<Response> {
  deps.manager.authorize(request);
  server?.timeout(request, 60);
  const body = expectObject(await readJsonBody(request));
  const rawTransport = body["transport"];
  if (rawTransport === "stdio" && !deps.manager.stdioAllowed) throw stdioDisabled();
  const transport = readTransport(body);
  rejectUnknownFields(body, transport === "streamable-http" ? HTTP_CREATE_FIELDS : STDIO_CREATE_FIELDS);
  const name = readRequiredString(body, "name", 1, MAX_NAME_LENGTH);
  const enabled = readOptionalBoolean(body, "enabled") ?? true;
  const approval = readApproval(body) ?? "changes";

  let explicitId: string | undefined;
  if (body["id"] !== undefined) {
    const rawId = body["id"];
    if (typeof rawId !== "string") throw invalidRequest('Field "id" must be a string.');
    const problem = checkConnectorId(rawId);
    if (problem !== null) throw invalidRequest(`Field "id" ${problem}`);
    explicitId = rawId;
  }

  const base = { id: "", name, enabled, approval };
  let input: store.ManagedConnectorInput;
  if (transport === "streamable-http") {
    const url = readUrl(body);
    const headers = body["headers"] === undefined ? {} : readHeadersInput(body["headers"]);
    input = { ...base, transport: "streamable-http", url, headers };
  } else {
    const command = readCommand(body);
    const args = body["args"] === undefined ? [] : readArgsInput(body["args"]);
    const env = body["env"] === undefined ? {} : readEnvInput(body["env"]);
    input = { ...base, transport: "stdio", command, args, env };
  }

  if (explicitId !== undefined) {
    if (deps.manager.isConfig(explicitId) || store.getConnector(deps.db, explicitId) !== null) {
      throw new ApiError(409, "connector_exists", "A connector with this id already exists.");
    }
  }
  if (store.listConnectors(deps.db).length >= MAX_CONNECTORS) {
    throw new ApiError(409, "too_many_connectors", "This server already has the maximum number of connectors.");
  }
  const id = explicitId ?? deps.manager.idFor(name);
  input = { ...input, id };
  const row = store.insertConnector(deps.db, input);
  deps.manager.apply(row);
  if (row.enabled) await deps.manager.refresh(id);
  return Response.json({ connector: deps.manager.describe(id) }, { status: 201 });
}

export async function updateConnector(
  request: Request,
  id: string,
  deps: ConnectorRouteDeps,
  server?: Server<undefined>,
): Promise<Response> {
  deps.manager.authorize(request);
  if (deps.manager.isConfig(id)) {
    const configBody = expectObject(await readJsonBody(request));
    const keys = Object.keys(configBody);
    if (keys.length === 0) throw invalidRequest("Provide at least one field to update.");
    if (keys.some((key) => key !== "approval")) throw connectorReadOnly();
    const approval = readApproval(configBody);
    if (approval === undefined) throw invalidRequest('Field "approval" must be changes, always or never.');
    store.setConfigConnectorApproval(deps.db, id, approval);
    return Response.json({ connector: deps.manager.describe(id) });
  }
  if (store.getConnector(deps.db, id) === null) throw notFound();
  server?.timeout(request, 60);
  const body = expectObject(await readJsonBody(request));
  // Read after the body has arrived: the row may have changed while waiting for it.
  const existing = store.getConnector(deps.db, id);
  if (existing === null) throw notFound();
  if (existing.transport === "stdio" && !deps.manager.stdioAllowed) throw stdioDisabled();
  const http = existing.transport === "streamable-http";
  const fields = http ? HTTP_PATCH_FIELDS : STDIO_PATCH_FIELDS;
  rejectUnknownFields(body, fields);
  if (fields.every((field) => body[field] === undefined)) {
    throw invalidRequest("Provide at least one field to update.");
  }

  const patch: store.ManagedConnectorPatch = {};
  if (body["name"] !== undefined) patch.name = readRequiredString(body, "name", 1, MAX_NAME_LENGTH);
  const enabled = readOptionalBoolean(body, "enabled");
  if (enabled !== undefined) patch.enabled = enabled;
  const approval = readApproval(body);
  if (approval !== undefined) patch.approval = approval;

  if (http) {
    let newUrl: string | undefined;
    if (body["url"] !== undefined) {
      newUrl = readUrl(body);
      patch.url = newUrl;
    }
    let headersProvided = false;
    let patchLowerNames: ReadonlySet<string> = new Set();
    if (body["headers"] !== undefined) {
      headersProvided = true;
      const rawHeaders = body["headers"];
      const merged = new Map<string, { name: string; value: string }>();
      for (const [name, value] of Object.entries(existing.headers)) {
        merged.set(name.toLowerCase(), { name, value });
      }
      if (rawHeaders === null) {
        merged.clear();
      } else if (isRecord(rawHeaders)) {
        const seenPatch = new Set<string>();
        for (const [patchName, rawValue] of Object.entries(rawHeaders)) {
          const nameProblem = checkHeaderName(patchName);
          if (nameProblem !== null) throw invalidRequest(`Field "headers" ${nameProblem}`);
          const lower = patchName.toLowerCase();
          if (seenPatch.has(lower)) {
            throw invalidRequest('Field "headers" must not contain duplicate header names.');
          }
          seenPatch.add(lower);
          if (rawValue === null) {
            merged.delete(lower);
          } else if (typeof rawValue === "string") {
            const trimmed = rawValue.trim();
            const valueProblem = checkHeaderValue(trimmed);
            if (valueProblem !== null) throw invalidRequest(`Field "headers" ${valueProblem}`);
            merged.set(lower, { name: patchName, value: trimmed });
          } else {
            throw invalidRequest('Field "headers" values must be strings or null.');
          }
        }
        patchLowerNames = seenPatch;
      } else {
        throw invalidRequest('Field "headers" must be an object or null.');
      }
      const headers = Object.fromEntries(
        [...merged.values()].map((entry): readonly [string, string] => [entry.name, entry.value]),
      );
      const problem = checkHeaders(headers);
      if (problem !== null) throw invalidRequest(`Field "headers" ${problem}`);
      patch.headers = headers;
    }
    if (
      newUrl !== undefined &&
      differentOrigin(existing.url, newUrl) &&
      Object.keys(existing.headers).length > 0 &&
      !(headersProvided && (body["headers"] === null || Object.keys(existing.headers).every((name) => patchLowerNames.has(name.toLowerCase()))))
    ) {
      throw new ApiError(
        400,
        "headers_required",
        "Enter the headers again when you change the server of a connector.",
      );
    }
  } else {
    if (body["command"] !== undefined) patch.command = readCommand(body);
    if (body["args"] !== undefined) patch.args = readArgsInput(body["args"]);
    if (body["env"] !== undefined) {
      const rawEnv = body["env"];
      const entries: Array<readonly [string, string]> = [];
      if (rawEnv === null) {
        patch.env = {};
      } else if (isRecord(rawEnv)) {
        const merged = new Map<string, string>();
        for (const [name, value] of Object.entries(existing.env)) merged.set(name, value);
        for (const [name, rawValue] of Object.entries(rawEnv)) {
          const nameProblem = checkEnvName(name);
          if (nameProblem !== null) throw invalidRequest(`Field "env" ${nameProblem}`);
          if (rawValue === null) {
            merged.delete(name);
          } else if (typeof rawValue === "string") {
            const valueProblem = checkEnvValue(rawValue);
            if (valueProblem !== null) throw invalidRequest(`Field "env" ${valueProblem}`);
            merged.set(name, rawValue);
          } else {
            throw invalidRequest('Field "env" values must be strings or null.');
          }
        }
        for (const [name, value] of merged) entries.push([name, value]);
        const env = Object.fromEntries(entries);
        const problem = checkEnv(env);
        if (problem !== null) throw invalidRequest(`Field "env" ${problem}`);
        patch.env = env;
      } else {
        throw invalidRequest('Field "env" must be an object or null.');
      }
    }
  }

  const updated = store.updateConnector(deps.db, id, patch);
  if (updated === null) throw notFound();
  deps.manager.apply(updated);
  if (updated.enabled && connectionChanged(existing, updated)) await deps.manager.refresh(id);
  return Response.json({ connector: deps.manager.describe(id) });
}

export async function deleteConnector(
  request: Request,
  id: string,
  deps: ConnectorRouteDeps,
): Promise<Response> {
  deps.manager.authorize(request);
  if (deps.manager.isConfig(id)) throw connectorReadOnly();
  if (store.getConnector(deps.db, id) === null) throw notFound();
  store.removeConnector(deps.db, id);
  await deps.manager.drop(id);
  return new Response(null, { status: 204 });
}

export async function refreshConnector(
  request: Request,
  id: string,
  deps: ConnectorRouteDeps,
  server?: Server<undefined>,
): Promise<Response> {
  deps.manager.authorize(request);
  server?.timeout(request, 60);
  const described = deps.manager.describe(id);
  if (described === null) throw notFound();
  if (described.transport === "stdio" && !deps.manager.stdioAllowed) throw stdioDisabled();
  if (!described.enabled) {
    throw new ApiError(409, "connector_disabled", "This connector is turned off.");
  }
  await deps.manager.refresh(id);
  return Response.json({ connector: deps.manager.describe(id) });
}
