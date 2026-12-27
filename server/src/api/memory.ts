import type { Database } from "bun:sqlite";
import {
  parseMemoryBody,
  parseMemoryConfidence,
  parseMemoryExpiresAt,
  parseMemoryPath,
  parseMemoryPathFilter,
  parseMemoryQuery,
  parseMemoryTitle,
  type MemoryArchiveReason,
  type MemoryConfidence,
  type MemoryOrigin,
  type MemoryStatus,
} from "../domain/memory.ts";
import { isRecord } from "../domain/blocks.ts";
import { containsSecret } from "../domain/memory-safety.ts";
import { nowIso } from "../domain/types.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import * as bots from "../store/bots.ts";
import {
  archiveMemoryNode,
  clearForgottenFact,
  confirmMemoryNode,
  editMemoryNodeWithHistory,
  findActiveDuplicates,
  getMemoryNode,
  insertMemoryNode,
  listMemoryNodes,
  permanentlyForgetMemoryNode,
  restoreMemoryNode,
  searchMemoryNodes,
  type MemoryBotScope,
  type MemoryNode,
} from "../store/memory.ts";
import {
  getMemorySettingsView,
  updateMemorySettings,
  type MemorySettingsPatch,
} from "../store/memory-settings.ts";
import { authorizeToken } from "./admin-auth.ts";
import { ApiError, methodNotAllowed, notFound } from "./errors.ts";
import {
  expectObject,
  invalidRequest,
  readJsonBody,
  readLimit,
  readQueryParam,
  rejectUnknownFields,
} from "./validate.ts";

export interface ApiMemoryV2 {
  readonly id: string;
  readonly botId: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly status: MemoryStatus;
  readonly confidence: MemoryConfidence;
  readonly provenance: {
    readonly origin: MemoryOrigin;
    readonly sourceChatId: string | null;
    readonly sourceMessageId: string | null;
    readonly sourceQuote: string | null;
  };
  readonly expiresAt: string | null;
  readonly archivedAt: string | null;
  readonly archiveReason: MemoryArchiveReason | null;
  readonly supersededBy: string | null;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export function toApiMemoryV2(node: MemoryNode): ApiMemoryV2 {
  return {
    id: node.id,
    botId: node.botId,
    path: node.path,
    title: node.title,
    body: node.body,
    status: node.status,
    confidence: node.confidence,
    provenance: {
      origin: node.origin,
      sourceChatId: node.sourceChatId,
      sourceMessageId: node.sourceMessageId,
      sourceQuote: node.sourceQuote,
    },
    expiresAt: node.expiresAt,
    archivedAt: node.archivedAt,
    archiveReason: node.archiveReason,
    supersededBy: node.supersededBy,
    createdAt: node.createdAt,
    updatedAt: node.updatedAt,
  };
}

export interface ApiMemoryV1 {
  readonly id: string;
  readonly botId: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export function toV1Memory(node: MemoryNode): ApiMemoryV1 {
  return {
    id: node.id,
    botId: node.botId,
    path: node.path,
    title: node.title,
    body: node.body,
    createdAt: node.createdAt,
    updatedAt: node.updatedAt,
  };
}

function parseOrInvalid<T>(result: { readonly ok: true; readonly value: T } | { readonly ok: false; readonly reason: string }): T {
  if (!result.ok) throw invalidRequest(result.reason);
  return result.value;
}

function parseMemoryBotId(value: unknown, field = "botId"): string | null {
  if (value === null) return null;
  if (typeof value !== "string") {
    throw invalidRequest(`Field "${field}" must be a string or null.`);
  }
  const trimmed = value.trim();
  if (trimmed.length < 1 || trimmed.length > 200) {
    throw invalidRequest(`Field "${field}" must be 1 to 200 characters or null.`);
  }
  return trimmed;
}

function requireBotExists(db: Database, botId: string | null): void {
  if (botId !== null && bots.getBot(db, botId) === null) throw notFound();
}

function readOptionalQueryBotId(url: URL): string | undefined {
  const raw = readQueryParam(url.searchParams, "botId");
  if (raw === undefined) return undefined;
  const trimmed = raw.trim();
  if (trimmed.length < 1 || trimmed.length > 200) {
    throw invalidRequest('Query parameter "botId" must be 1 to 200 characters.');
  }
  return trimmed;
}

function readBoolQuery(url: URL, name: string): boolean | undefined {
  const raw = readQueryParam(url.searchParams, name);
  if (raw === undefined) return undefined;
  if (raw === "true") return true;
  if (raw === "false") return false;
  throw invalidRequest(`Query parameter "${name}" must be "true" or "false".`);
}

function assertBotIsolation(url: URL, node: MemoryNode): void {
  const botId = readQueryParam(url.searchParams, "botId");
  if (botId === undefined) return;
  const trimmed = botId.trim();
  if (trimmed.length < 1 || trimmed.length > 200) {
    throw invalidRequest('Query parameter "botId" must be 1 to 200 characters.');
  }
  if (node.botId !== null && node.botId !== trimmed) throw notFound();
}

export interface MemoryRouteDeps {
  readonly db: Database;
  readonly providers: ProviderRegistry;
  readonly adminToken?: string | undefined;
}

export class MemoryRoutes {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly adminToken: string | undefined;

  constructor(deps: MemoryRouteDeps) {
    this.db = deps.db;
    this.providers = deps.providers;
    this.adminToken = deps.adminToken;
  }

  async handle(
    request: Request,
    url: URL,
    segments: readonly string[],
    method: string,
  ): Promise<Response> {
    authorizeToken(request, this.adminToken, "This server needs an admin token to use memory.");
    const length = segments.length;
    if (length === 2) {
      if (method === "GET") return this.list(url);
      if (method === "POST") return this.create(request);
      throw methodNotAllowed(["GET", "POST"]);
    }
    const id = segments[2];
    if (length === 3 && id !== undefined) {
      if (id === "settings") {
        if (method === "GET") return this.getSettings(url);
        if (method === "PATCH") return this.patchSettings(request, url);
        throw methodNotAllowed(["GET", "PATCH"]);
      }
      if (id === "export") {
        if (method === "GET") return this.exportMemories(url);
        throw methodNotAllowed(["GET"]);
      }
      if (id === "import") {
        if (method === "POST") return this.importMemories(request);
        throw methodNotAllowed(["POST"]);
      }
      if (method === "GET") return this.getOne(url, id);
      if (method === "PATCH") return this.patchOne(request, url, id);
      if (method === "DELETE") return this.deleteOne(url, id);
      throw methodNotAllowed(["GET", "PATCH", "DELETE"]);
    }
    if (length === 4 && id !== undefined) {
      const sub = segments[3];
      if (sub === "confirm" || sub === "archive" || sub === "restore") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        if (sub === "confirm") return this.confirmOne(url, id);
        if (sub === "archive") return this.archiveOne(url, id);
        return this.restoreOne(url, id);
      }
    }
    throw notFound();
  }

  private list(url: URL): Response {
    const queryBotId = readOptionalQueryBotId(url);
    const scopeRaw = readQueryParam(url.searchParams, "scope");
    let scope: "bot" | "shared" | "all" | undefined;
    if (scopeRaw !== undefined) {
      if (scopeRaw !== "bot" && scopeRaw !== "shared" && scopeRaw !== "all") {
        throw invalidRequest('Query parameter "scope" must be "bot", "shared" or "all".');
      }
      scope = scopeRaw;
    }
    if (scope === "bot" && queryBotId === undefined) {
      throw invalidRequest('Query parameter "scope=bot" requires "botId".');
    }
    const statusRaw = readQueryParam(url.searchParams, "status");
    let status: MemoryStatus | "all" = "active";
    if (statusRaw !== undefined) {
      if (statusRaw !== "active" && statusRaw !== "archived" && statusRaw !== "all") {
        throw invalidRequest('Query parameter "status" must be "active", "archived" or "all".');
      }
      status = statusRaw;
    }
    const confidenceRaw = readQueryParam(url.searchParams, "confidence");
    const confidence =
      confidenceRaw === undefined ? undefined : parseOrInvalid(parseMemoryConfidence(confidenceRaw, "confidence"));
    const pathRaw = readQueryParam(url.searchParams, "path");
    const path = pathRaw === undefined ? undefined : parseOrInvalid(parseMemoryPathFilter(pathRaw));
    const queryRaw = readQueryParam(url.searchParams, "q");
    const query = queryRaw === undefined ? undefined : parseOrInvalid(parseMemoryQuery(queryRaw, "q"));
    const includeExpiredRaw = readBoolQuery(url, "includeExpired");
    const includeExpired = includeExpiredRaw ?? status !== "active";
    const limit = readLimit(url.searchParams);

    let botIdFilter: string | undefined;
    let botScope: MemoryBotScope | undefined;
    if (scope === "shared") {
      botScope = "shared_only";
    } else if (scope === "bot") {
      botIdFilter = queryBotId;
      botScope = "bot_only";
    } else if (scope === "all") {
      // no bot filtering
    } else if (queryBotId !== undefined) {
      botIdFilter = queryBotId;
      botScope = "bot_and_shared";
    }
    const filter = {
      ...(botIdFilter === undefined ? {} : { botId: botIdFilter }),
      ...(botScope === undefined ? {} : { botScope }),
      status,
      ...(confidence === undefined ? {} : { confidence }),
      ...(path === undefined ? {} : { path }),
      ...(includeExpired ? {} : { excludeExpiredAt: nowIso() }),
    };
    const nodes =
      query === undefined
        ? listMemoryNodes(this.db, { ...filter, limit })
        : searchMemoryNodes(this.db, query, { ...filter, limit });
    return Response.json({ memories: nodes.map(toApiMemoryV2) });
  }

  private async create(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["botId", "path", "title", "body", "expiresAt"]);
    if (body["botId"] === undefined) throw invalidRequest('Field "botId" is required.');
    const botId = parseMemoryBotId(body["botId"]);
    for (const field of ["path", "title", "body"] as const) {
      if (body[field] === undefined) throw invalidRequest(`Field "${field}" is required.`);
    }
    const path = parseOrInvalid(parseMemoryPath(body["path"]));
    const title = parseOrInvalid(parseMemoryTitle(body["title"]));
    const text = parseOrInvalid(parseMemoryBody(body["body"]));
    const expiresAt = parseOrInvalid(
      parseMemoryExpiresAt(body["expiresAt"] === undefined ? null : body["expiresAt"]),
    );
    if (containsSecret(title, text)) {
      throw invalidRequest("Passwords, keys, tokens, and payment card numbers cannot be stored in memory.");
    }
    requireBotExists(this.db, botId);
    if (findActiveDuplicates(this.db, botId, text).length > 0) {
      throw new ApiError(409, "duplicate_memory", "A memory with this body already exists.");
    }
    clearForgottenFact(this.db, botId, title, text);
    const node = insertMemoryNode(this.db, {
      botId,
      path,
      title,
      body: text,
      status: "active",
      confidence: "confirmed",
      origin: "user",
      expiresAt,
    });
    return Response.json({ memory: toApiMemoryV2(node) }, { status: 201 });
  }

  private getSettings(url: URL): Response {
    const botId = readOptionalQueryBotId(url) ?? null;
    requireBotExists(this.db, botId);
    return Response.json({ settings: getMemorySettingsView(this.db, botId) });
  }

  private async patchSettings(request: Request, url: URL): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["botId", "learningPaused", "allowSensitive", "memoryProvider", "memoryModel"]);
    const queryBotId = readOptionalQueryBotId(url);
    let bodyBotId: string | null | undefined;
    if (body["botId"] !== undefined) bodyBotId = parseMemoryBotId(body["botId"]);
    if (queryBotId !== undefined && bodyBotId !== undefined && queryBotId !== bodyBotId) {
      throw invalidRequest('Query parameter "botId" and field "botId" must match.');
    }
    const targetBotId: string | null =
      queryBotId !== undefined ? queryBotId : bodyBotId !== undefined ? bodyBotId : null;
    const hasSetting = ["learningPaused", "allowSensitive", "memoryProvider", "memoryModel"].some(
      (field) => body[field] !== undefined,
    );
    if (!hasSetting) throw invalidRequest("Provide at least one setting field to update.");
    requireBotExists(this.db, targetBotId);
    const patch: {
      learningPaused?: boolean | null;
      allowSensitive?: boolean | null;
      memoryProvider?: string | null;
      memoryModel?: string | null;
    } = {};
    for (const field of ["learningPaused", "allowSensitive"] as const) {
      const raw = body[field];
      if (raw === undefined) continue;
      if (raw === null) patch[field] = null;
      else if (typeof raw === "boolean") patch[field] = raw;
      else throw invalidRequest(`Field "${field}" must be a boolean or null.`);
    }
    const hasProvider = body["memoryProvider"] !== undefined;
    const hasModel = body["memoryModel"] !== undefined;
    if (hasProvider || hasModel) {
      if (!(hasProvider && hasModel)) {
        throw invalidRequest('"memoryProvider" and "memoryModel" must be set together.');
      }
      const rawProvider = body["memoryProvider"];
      const rawModel = body["memoryModel"];
      if (rawProvider === null && rawModel === null) {
        patch.memoryProvider = null;
        patch.memoryModel = null;
      } else {
        if (typeof rawProvider !== "string" || typeof rawModel !== "string") {
          throw invalidRequest('"memoryProvider" and "memoryModel" must both be strings or both null.');
        }
        const provider = rawProvider.trim();
        const model = rawModel.trim();
        if (provider.length < 1 || provider.length > 200) {
          throw invalidRequest('Field "memoryProvider" must be 1 to 200 characters.');
        }
        if (model.length < 1 || model.length > 200) {
          throw invalidRequest('Field "memoryModel" must be 1 to 200 characters.');
        }
        if (this.providers.get(provider) === undefined) {
          throw invalidRequest(`Unknown provider "${provider}".`);
        }
        if (!this.providers.isAvailable(provider)) {
          throw invalidRequest(`Provider "${provider}" is not available.`);
        }
        patch.memoryProvider = provider;
        patch.memoryModel = model;
      }
    }
    const settings = updateMemorySettings(
      this.db,
      targetBotId,
      patch as MemorySettingsPatch,
      nowIso(),
    );
    return Response.json({ settings });
  }

  private exportMemories(url: URL): Response {
    const botId = readOptionalQueryBotId(url) ?? null;
    requireBotExists(this.db, botId);
    const includeArchived = readBoolQuery(url, "includeArchived") ?? true;
    const includeShared = readBoolQuery(url, "includeShared") ?? false;
    const nodes = listMemoryNodes(this.db, {
      ...(botId === null ? {} : { botId, botScope: (includeShared ? "bot_and_shared" : "bot_only") as MemoryBotScope }),
      status: includeArchived ? "all" : "active",
      limit: 1_000_000,
    });
    return Response.json({
      version: 2,
      exportedAt: nowIso(),
      botId,
      settings: getMemorySettingsView(this.db, botId),
      memories: nodes.map(toApiMemoryV2),
    });
  }

  private async importMemories(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["botId", "memories"]);
    const hasTopBot = body["botId"] !== undefined;
    let topBot: string | null | undefined;
    if (hasTopBot) {
      topBot = parseMemoryBotId(body["botId"]);
      requireBotExists(this.db, topBot);
    }
    const rawMemories = body["memories"];
    if (!Array.isArray(rawMemories)) throw invalidRequest('Field "memories" must be an array.');
    if (rawMemories.length > 500) throw invalidRequest('Field "memories" must have at most 500 items.');
    interface ImportItem {
      readonly botId: string | null;
      readonly path: string;
      readonly title: string;
      readonly body: string;
      readonly expiresAt: string | null;
    }
    const items: ImportItem[] = [];
    for (let index = 0; index < rawMemories.length; index += 1) {
      const raw = rawMemories[index];
      if (!isRecord(raw)) throw invalidRequest(`Memory item ${index} must be an object.`);
      for (const key of Object.keys(raw)) {
        if (!["botId", "path", "title", "body", "expiresAt"].includes(key)) {
          throw invalidRequest(`Memory item ${index} has unknown field "${key}".`);
        }
      }
      let itemBotId: string | null;
      if (hasTopBot) {
        if (raw["botId"] !== undefined) {
          const itemBot = parseMemoryBotId(raw["botId"], `memories[${index}].botId`);
          if (itemBot !== topBot) {
            throw invalidRequest("An imported memory belongs to another bot.");
          }
        }
        itemBotId = topBot ?? null;
      } else {
        if (raw["botId"] === undefined) {
          throw invalidRequest(`Memory item ${index} must provide "botId".`);
        }
        itemBotId = parseMemoryBotId(raw["botId"], `memories[${index}].botId`);
        requireBotExists(this.db, itemBotId);
      }
      if (raw["path"] === undefined) throw invalidRequest(`Memory item ${index} must provide "path".`);
      if (raw["title"] === undefined) throw invalidRequest(`Memory item ${index} must provide "title".`);
      if (raw["body"] === undefined) throw invalidRequest(`Memory item ${index} must provide "body".`);
      const path = parseOrInvalid(parseMemoryPath(raw["path"]));
      const title = parseOrInvalid(parseMemoryTitle(raw["title"]));
      const text = parseOrInvalid(parseMemoryBody(raw["body"]));
      const expiresAt = parseOrInvalid(
        parseMemoryExpiresAt(raw["expiresAt"] === undefined ? null : raw["expiresAt"]),
      );
      if (containsSecret(title, text)) {
        throw invalidRequest("Passwords, keys, tokens, and payment card numbers cannot be stored in memory.");
      }
      items.push({ botId: itemBotId, path, title, body: text, expiresAt });
    }
    const apply = this.db.transaction(() => {
      let added = 0;
      let confirmed = 0;
      let existing = 0;
      const memories: MemoryNode[] = [];
      const seenMemoryIds = new Set<string>();
      const remember = (node: MemoryNode): void => {
        if (seenMemoryIds.has(node.id)) return;
        seenMemoryIds.add(node.id);
        memories.push(node);
      };
      const at = nowIso();
      for (const item of items) {
        clearForgottenFact(this.db, item.botId, item.title, item.body);
        const duplicates = findActiveDuplicates(this.db, item.botId, item.body);
        const confirmedNode = duplicates.find((node) => node.confidence === "confirmed");
        if (confirmedNode !== undefined) {
          existing += 1;
          remember(confirmedNode);
          continue;
        }
        const inferredNode = duplicates.find((node) => node.confidence === "inferred");
        if (inferredNode !== undefined) {
          const updated = confirmMemoryNode(this.db, inferredNode.id, at) ?? inferredNode;
          confirmed += 1;
          remember(updated);
          continue;
        }
        const created = insertMemoryNode(this.db, {
          botId: item.botId,
          path: item.path,
          title: item.title,
          body: item.body,
          status: "active",
          confidence: "confirmed",
          origin: "import",
          expiresAt: item.expiresAt,
          now: at,
        });
        added += 1;
        remember(created);
      }
      return { added, confirmed, existing, memories };
    });
    const outcome = apply.immediate();
    return Response.json({
      imported: { added: outcome.added, confirmed: outcome.confirmed, existing: outcome.existing },
      memories: outcome.memories.map(toApiMemoryV2),
    });
  }

  private getOne(url: URL, id: string): Response {
    const node = getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    assertBotIsolation(url, node);
    return Response.json({ memory: toApiMemoryV2(node) });
  }

  private async patchOne(request: Request, url: URL, id: string): Promise<Response> {
    const node = getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    assertBotIsolation(url, node);
    if (node.status === "archived") {
      throw new ApiError(409, "invalid_state", "An archived memory cannot be edited.");
    }
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["path", "title", "body", "expiresAt"]);
    if (
      body["path"] === undefined &&
      body["title"] === undefined &&
      body["body"] === undefined &&
      body["expiresAt"] === undefined
    ) {
      throw invalidRequest("Provide at least one field to update.");
    }
    const patch: {
      path?: string;
      title?: string;
      body?: string;
      expiresAt?: string | null;
    } = {};
    if (body["path"] !== undefined) patch.path = parseOrInvalid(parseMemoryPath(body["path"]));
    if (body["title"] !== undefined) patch.title = parseOrInvalid(parseMemoryTitle(body["title"]));
    if (body["body"] !== undefined) patch.body = parseOrInvalid(parseMemoryBody(body["body"]));
    if (body["expiresAt"] !== undefined) {
      patch.expiresAt = parseOrInvalid(parseMemoryExpiresAt(body["expiresAt"]));
    }
    const nextTitle = patch.title ?? node.title;
    const nextBody = patch.body ?? node.body;
    if (containsSecret(nextTitle, nextBody)) {
      throw invalidRequest("Passwords, keys, tokens, and payment card numbers cannot be stored in memory.");
    }
    if (
      patch.body !== undefined &&
      findActiveDuplicates(this.db, node.botId, nextBody).some((other) => other.id !== node.id)
    ) {
      throw new ApiError(409, "duplicate_memory", "A memory with this body already exists.");
    }
    const updated = editMemoryNodeWithHistory(this.db, id, patch);
    if (updated === null) throw notFound();
    return Response.json({ memory: toApiMemoryV2(updated) });
  }

  private confirmOne(url: URL, id: string): Response {
    const node = getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    assertBotIsolation(url, node);
    if (node.status === "archived") {
      throw new ApiError(409, "invalid_state", "An archived memory cannot be confirmed.");
    }
    const updated = confirmMemoryNode(this.db, id);
    if (updated === null) throw notFound();
    return Response.json({ memory: toApiMemoryV2(updated) });
  }

  private archiveOne(url: URL, id: string): Response {
    const node = getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    assertBotIsolation(url, node);
    if (node.status === "archived") {
      throw new ApiError(409, "invalid_state", "This memory is already archived.");
    }
    const updated = archiveMemoryNode(this.db, id, "manual");
    if (updated === null) throw notFound();
    return Response.json({ memory: toApiMemoryV2(updated) });
  }

  private restoreOne(url: URL, id: string): Response {
    const node = getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    assertBotIsolation(url, node);
    if (node.status !== "archived") {
      throw new ApiError(409, "invalid_state", "Only an archived memory can be restored.");
    }
    const result = restoreMemoryNode(this.db, id);
    if (result.kind === "duplicate") {
      throw new ApiError(409, "duplicate_memory", "A memory with this body already exists.");
    }
    if (result.kind === "not_found") throw notFound();
    if (result.kind === "invalid_state") {
      throw new ApiError(409, "invalid_state", "Only an archived memory can be restored.");
    }
    return Response.json({ memory: toApiMemoryV2(result.node) });
  }

  private deleteOne(url: URL, id: string): Response {
    const node = getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    assertBotIsolation(url, node);
    if (!permanentlyForgetMemoryNode(this.db, id)) throw notFound();
    return new Response(null, { status: 204 });
  }
}

