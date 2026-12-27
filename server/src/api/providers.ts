import type { Database } from "bun:sqlite";
import { checkBaseUrl, DEFAULT_COMMANDS, DEFAULT_NAMES } from "../config/providers.ts";
import { findCommand } from "../providers/cli/process.ts";
import { isCliKind, type ProviderManager } from "../providers/manager.ts";
import { listPresets } from "../providers/presets.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import { DEFAULT_OPENAI_BASE_URL, type ReasoningEffort } from "../providers/responses.ts";
import type { ProviderInfo } from "../providers/types.ts";
import * as store from "../store/providers.ts";
import type { TaskRunner } from "../tasks/runner.ts";
import type { ManagedProvider, ManagedProviderKind } from "../store/providers.ts";
import { ApiError, notFound } from "./errors.ts";
import {
  expectObject,
  invalidRequest,
  readJsonBody,
  readOptionalString,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

export interface ProviderRouteDeps {
  readonly db: Database;
  readonly registry: ProviderRegistry;
  readonly manager: ProviderManager;
  readonly tasks: Pick<TaskRunner, "usesProvider">;
}

const KINDS: readonly ManagedProviderKind[] = [
  "chat-completions",
  "openai-responses",
  "codex-cli",
  "claude-cli",
  "vibe-cli",
];
const CLI_KINDS = ["codex-cli", "claude-cli", "vibe-cli"] as const;
const CHAT_CREATE_FIELDS = ["kind", "name", "baseUrl", "apiKey", "defaultModel", "enabled"] as const;
const RESPONSES_CREATE_FIELDS = [
  "kind",
  "name",
  "baseUrl",
  "apiKey",
  "defaultModel",
  "enabled",
  "reasoningEffort",
] as const;
const CLI_CREATE_FIELDS = ["kind", "name", "defaultModel", "enabled"] as const;
const CHAT_PATCH_FIELDS = ["name", "baseUrl", "apiKey", "defaultModel", "enabled"] as const;
const RESPONSES_PATCH_FIELDS = [
  "name",
  "baseUrl",
  "apiKey",
  "defaultModel",
  "enabled",
  "reasoningEffort",
] as const;
const CLI_PATCH_FIELDS = ["name", "defaultModel", "enabled"] as const;
const KIND_ERROR_MESSAGE =
  "Field \"kind\" must be chat-completions, openai-responses, codex-cli, claude-cli or vibe-cli.";
const MAX_STORED_PROVIDERS = 32;

interface DescribedProvider {
  readonly id: string;
  readonly name?: string;
  readonly kind?: ProviderInfo["kind"];
  readonly available?: boolean;
  readonly capabilities?: ProviderInfo["capabilities"];
}

export function previewKey(key: string | null): string | null {
  if (key === null) return null;
  if (key.length >= 16) return `${key.slice(0, 3)}...${key.slice(-4)}`;
  return "...";
}

function managedEntry(row: ManagedProvider, info: DescribedProvider, preset: string | null): Record<string, unknown> {
  const entry: Record<string, unknown> = {
    id: row.id,
    name: info.name ?? row.name,
    kind: info.kind ?? row.kind,
    available: info.available ?? false,
    capabilities: info.capabilities,
    preset,
    source: "managed",
    enabled: row.enabled,
    defaultModel: row.defaultModel,
  };
  if (row.kind === "chat-completions" || row.kind === "openai-responses") {
    entry["baseUrl"] = row.baseUrl ?? "";
    entry["hasApiKey"] = row.apiKey !== null;
    entry["apiKeyPreview"] = previewKey(row.apiKey);
  }
  if (row.kind === "openai-responses") {
    entry["reasoningEffort"] = row.reasoningEffort;
  }
  return entry;
}

function responseFor(registry: ProviderRegistry, row: ManagedProvider): Record<string, unknown> {
  const driver = registry.get(row.id);
  const info = driver?.describe?.();
  const preset = driver?.preset ?? null;
  return managedEntry(row, info === undefined ? { id: row.id } : { id: row.id, ...info }, preset);
}

export function listProvidersResponse(deps: ProviderRouteDeps): Response {
  const providers = deps.registry.describe().map((entry) => {
    const preset = deps.registry.get(entry.id)?.preset ?? null;
    if (deps.registry.isConfig(entry.id)) return { ...entry, preset, source: "config" };
    const row = store.getProvider(deps.db, entry.id);
    return row === null ? { ...entry, preset, source: "config" } : managedEntry(row, entry, preset);
  });
  const cliProviders =
    deps.manager.cliAllowed && deps.manager.canManageProviders
      ? CLI_KINDS.map((kind) => ({
          kind,
          name: DEFAULT_NAMES[kind],
          available: findCommand(DEFAULT_COMMANDS[kind], process.env["PATH"] ?? "") !== null,
        }))
      : [];
  return Response.json({
    providers,
    presets: deps.manager.canManageProviders ? listPresets() : [],
    canManageProviders: deps.manager.canManageProviders,
    requiresAdminToken: deps.manager.requiresAdminToken,
    cliProviders,
  });
}

export function readKind(body: Record<string, unknown>): ManagedProviderKind {
  const raw = body["kind"];
  if (raw === undefined) throw invalidRequest('Field "kind" is required.');
  if (typeof raw !== "string") throw invalidRequest(KIND_ERROR_MESSAGE);
  const kind = KINDS.find((candidate) => candidate === raw);
  if (kind === undefined) throw invalidRequest(KIND_ERROR_MESSAGE);
  return kind;
}

export function readReasoningEffort(raw: unknown): ReasoningEffort | null {
  if (raw === null) return null;
  if (raw === "minimal" || raw === "low" || raw === "medium" || raw === "high") return raw;
  throw invalidRequest('Field "reasoningEffort" must be minimal, low, medium, high or null.');
}

export function readBaseUrl(body: Record<string, unknown>): string {
  const baseUrl = readRequiredString(body, "baseUrl", 1, 2000);
  const problem = checkBaseUrl(baseUrl);
  if (problem !== null) throw invalidRequest(`Field "baseUrl" ${problem}`);
  return baseUrl;
}

export function readApiKey(raw: unknown): string {
  if (typeof raw !== "string") throw invalidRequest('Field "apiKey" must be a string or null.');
  const key = raw.trim();
  if (key.length < 1 || key.length > 2000) {
    throw invalidRequest('Field "apiKey" must be 1 to 2000 characters.');
  }
  if (!/^[\x21-\x7e]+$/.test(key)) {
    throw invalidRequest('Field "apiKey" must contain only visible ASCII characters.');
  }
  return key;
}

function readOptionalBoolean(body: Record<string, unknown>, field: string): boolean | undefined {
  const raw = body[field];
  if (raw === undefined) return undefined;
  if (typeof raw !== "boolean") throw invalidRequest(`Field "${field}" must be a boolean.`);
  return raw;
}

function readOptionalModelForCreate(body: Record<string, unknown>): string | null {
  const raw = body["defaultModel"];
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== "string") throw invalidRequest('Field "defaultModel" must be a string or null.');
  const value = raw.trim();
  if (value.length < 1 || value.length > 200) {
    throw invalidRequest('Field "defaultModel" must be 1 to 200 characters.');
  }
  return value;
}

export function providerReadOnly(): ApiError {
  return new ApiError(
    409,
    "provider_read_only",
    "This provider is set in the server's configuration and can only be changed there.",
  );
}

export async function createProvider(request: Request, deps: ProviderRouteDeps): Promise<Response> {
  deps.manager.authorize(request);
  const body = expectObject(await readJsonBody(request));
  const kind = readKind(body);
  const cli = isCliKind(kind);
  const responses = kind === "openai-responses";
  rejectUnknownFields(
    body,
    cli ? CLI_CREATE_FIELDS : responses ? RESPONSES_CREATE_FIELDS : CHAT_CREATE_FIELDS,
  );

  let name: string;
  let baseUrl: string | null = null;
  let apiKey: string | null = null;
  let defaultModel: string | null;
  let reasoningEffort: ReasoningEffort | null = null;
  if (cli) {
    name = readOptionalString(body, "name", 1, 100) ?? DEFAULT_NAMES[kind];
    defaultModel = readOptionalModelForCreate(body);
  } else {
    name = readRequiredString(body, "name", 1, 100);
    baseUrl = responses && body["baseUrl"] === undefined ? DEFAULT_OPENAI_BASE_URL : readBaseUrl(body);
    const rawKey = body["apiKey"];
    apiKey = rawKey === undefined || rawKey === null ? null : readApiKey(rawKey);
    defaultModel = readOptionalModelForCreate(body);
    if (responses && body["reasoningEffort"] !== undefined) {
      reasoningEffort = readReasoningEffort(body["reasoningEffort"]);
    }
  }
  const enabled = readOptionalBoolean(body, "enabled") ?? true;

  if (cli) {
    if (!deps.manager.cliAllowed) {
      throw new ApiError(403, "cli_providers_disabled", "Command-line providers are not allowed on this server.");
    }
    if (findCommand(DEFAULT_COMMANDS[kind], process.env["PATH"] ?? "") === null) {
      throw invalidRequest("That command-line tool is not installed on the server.");
    }
    if (store.listProviders(deps.db).some((row) => row.kind === kind)) {
      throw new ApiError(409, "provider_exists", "This command-line provider is already added.");
    }
  }
  if (store.listProviders(deps.db).length >= MAX_STORED_PROVIDERS) {
    throw new ApiError(409, "too_many_providers", "This server already has the maximum number of providers.");
  }

  const id = deps.manager.idFor(kind, name);
  const row = store.insertProvider(deps.db, {
    id,
    kind,
    name,
    baseUrl,
    apiKey,
    defaultModel,
    reasoningEffort,
    enabled,
  });
  deps.manager.apply(row);
  return Response.json({ provider: responseFor(deps.registry, row) }, { status: 201 });
}

export async function updateProvider(request: Request, id: string, deps: ProviderRouteDeps): Promise<Response> {
  deps.manager.authorize(request);
  if (deps.registry.isConfig(id)) throw providerReadOnly();
  if (store.getProvider(deps.db, id) === null) throw notFound();

  const body = expectObject(await readJsonBody(request));
  // Read after the body has arrived: the stored key may have changed while waiting for it.
  const existing = store.getProvider(deps.db, id);
  if (existing === null) throw notFound();
  const cli = isCliKind(existing.kind);
  const responses = existing.kind === "openai-responses";
  const fields = cli ? CLI_PATCH_FIELDS : responses ? RESPONSES_PATCH_FIELDS : CHAT_PATCH_FIELDS;
  rejectUnknownFields(body, fields);
  if (fields.every((field) => body[field] === undefined)) {
    throw invalidRequest("Provide at least one field to update.");
  }

  const patch: store.ManagedProviderPatch = {};
  if (body["name"] !== undefined) patch.name = readRequiredString(body, "name", 1, 100);
  if (body["defaultModel"] !== undefined) {
    const rawModel = body["defaultModel"];
    patch.defaultModel = rawModel === null ? null : readRequiredString(body, "defaultModel", 1, 200);
  }
  const enabled = readOptionalBoolean(body, "enabled");
  if (enabled !== undefined) patch.enabled = enabled;

  if (!cli) {
    let newBaseUrl: string | undefined;
    if (body["baseUrl"] !== undefined) {
      newBaseUrl = readBaseUrl(body);
      patch.baseUrl = newBaseUrl;
    }
    if (body["apiKey"] !== undefined) {
      const rawKey = body["apiKey"];
      patch.apiKey = rawKey === null ? null : readApiKey(rawKey);
    }
    if (
      existing.apiKey !== null &&
      newBaseUrl !== undefined &&
      differentOrigin(existing.baseUrl, newBaseUrl) &&
      body["apiKey"] === undefined
    ) {
      throw new ApiError(
        400,
        "api_key_required",
        "Enter the API key again when you change the server of a provider.",
      );
    }
    if (responses && body["reasoningEffort"] !== undefined) {
      patch.reasoningEffort = readReasoningEffort(body["reasoningEffort"]);
    }
  }
  if (cli && patch.enabled === true && !deps.manager.cliAllowed) {
    throw new ApiError(403, "cli_providers_disabled", "Command-line providers are not allowed on this server.");
  }

  const updated = store.updateProvider(deps.db, id, patch);
  if (updated === null) throw notFound();
  deps.manager.apply(updated);
  return Response.json({ provider: responseFor(deps.registry, updated) });
}

export function differentOrigin(oldUrl: string | null, newUrl: string): boolean {
  if (oldUrl === null) return true;
  try {
    return new URL(oldUrl).origin !== new URL(newUrl).origin;
  } catch {
    return true;
  }
}

export function deleteProvider(request: Request, id: string, deps: ProviderRouteDeps): Response {
  deps.manager.authorize(request);
  if (deps.registry.isConfig(id)) throw providerReadOnly();
  const existing = store.getProvider(deps.db, id);
  if (existing === null) throw notFound();
  const use = store.countProviderUse(deps.db, id);
  if (use.bots > 0) {
    const message =
      use.bots === 1
        ? "This provider is used by 1 bot. Choose another provider for it first."
        : `This provider is used by ${use.bots} bots. Choose another provider for them first.`;
    throw new ApiError(409, "provider_in_use", message);
  }
  if (use.runningTurns > 0) {
    throw new ApiError(409, "provider_in_use", "This provider is answering right now. Try again in a moment.");
  }
  if (deps.tasks.usesProvider(id)) {
    throw new ApiError(
      409,
      "provider_in_use",
      "A background task is using this provider. Try again when it has finished.",
    );
  }
  store.removeProvider(deps.db, id);
  deps.manager.drop(id);
  return new Response(null, { status: 204 });
}
