import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import {
  parseMemoryBody,
  parseMemoryPath,
  parseMemoryPathFilter,
  parseMemoryQuery,
  parseMemoryTitle,
  type MemoryPathFilter,
  type ParseResult,
} from "../domain/memory.ts";
import type { ApiMessage, MessageTurnInfo } from "../domain/types.ts";
import { toApiMessage } from "../domain/types.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import * as bots from "../store/bots.ts";
import * as chats from "../store/chats.ts";
import * as memory from "../store/memory.ts";
import * as messages from "../store/messages.ts";
import type { AttachmentFiles } from "../store/attachment-files.ts";
import * as turns from "../store/turns.ts";
import type { TurnRunner } from "../turns/runner.ts";
import { handleAttachmentCollection, handleAttachmentItem } from "./attachments.ts";
import { ApiError, errorResponse, methodNotAllowed, notFound } from "./errors.ts";
import { createTurnStream } from "./sse.ts";
import {
  expectObject,
  invalidRequest,
  readBefore,
  readJsonBody,
  readLimit,
  readMessageText,
  readOptionalString,
  readQueryParam,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

export interface RouterDeps {
  readonly db: Database;
  readonly providers: ProviderRegistry;
  readonly runner: TurnRunner;
  readonly pingIntervalMs?: number | undefined;
  readonly attachments?: AttachmentFiles | undefined;
}

const BOT_FIELDS = ["name", "instructions", "provider", "model"] as const;
const MEMORY_FIELDS = ["botId", "path", "title", "body"] as const;

function readAttachmentIds(body: Record<string, unknown>): string[] | undefined {
  const raw = body["attachmentIds"];
  if (raw === undefined) return undefined;
  if (!Array.isArray(raw)) throw invalidRequest('Field "attachmentIds" must be an array of ids.');
  if (raw.length === 0) return undefined;
  if (raw.length > 10) throw invalidRequest('Field "attachmentIds" must have at most 10 ids.');
  const ids: string[] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    if (typeof item !== "string") throw invalidRequest('Field "attachmentIds" must contain strings.');
    const id = item.trim();
    if (id === "") throw invalidRequest('Field "attachmentIds" must not contain blank ids.');
    if (seen.has(id)) throw invalidRequest('Field "attachmentIds" must not contain duplicates.');
    seen.add(id);
    ids.push(id);
  }
  return ids;
}

function readAttachmentText(body: Record<string, unknown>): string {
  const raw = body["text"];
  if (raw === undefined) return "";
  if (typeof raw !== "string") throw invalidRequest('Field "text" must be a string.');
  if (raw.trim().length > 32_000) throw invalidRequest('Field "text" must be at most 32000 characters.');
  return raw;
}

function parseOrInvalid<T>(result: ParseResult<T>): T {
  if (!result.ok) throw invalidRequest(result.reason);
  return result.value;
}

export class Router {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly runner: TurnRunner;
  private readonly pingIntervalMs: number | undefined;
  private readonly attachments: AttachmentFiles | undefined;

  constructor(deps: RouterDeps) {
    this.db = deps.db;
    this.providers = deps.providers;
    this.runner = deps.runner;
    this.pingIntervalMs = deps.pingIntervalMs;
    this.attachments = deps.attachments;
  }

  async handle(request: Request, server?: Server<undefined>): Promise<Response> {
    try {
      return await this.route(request, server);
    } catch (error) {
      if (error instanceof ApiError) return errorResponse(error);
      console.error("request failed", error);
      return errorResponse(new ApiError(500, "internal_error", "Internal server error."));
    }
  }

  private async route(request: Request, server?: Server<undefined>): Promise<Response> {
    const url = new URL(request.url);
    const segments = url.pathname.split("/").filter((segment) => segment.length > 0);
    const [, resource, id, sub] = segments;
    const method = request.method;

    if (segments.length === 2) {
      if (resource === "providers") {
        if (method !== "GET") throw methodNotAllowed(["GET"]);
        return Response.json({ providers: this.providers.describe() });
      }
      if (resource === "bots") {
        if (method === "GET") return Response.json({ bots: bots.listBots(this.db) });
        if (method === "POST") return this.createBot(request);
        throw methodNotAllowed(["GET", "POST"]);
      }
      if (resource === "memories") {
        if (method === "GET") return this.listMemories(url);
        if (method === "POST") return this.createMemory(request);
        throw methodNotAllowed(["GET", "POST"]);
      }
      if (resource === "attachments") {
        return handleAttachmentCollection(request, url, { db: this.db, attachments: this.attachments }, server);
      }
      if (resource === "chats") {
        if (method === "GET") {
          const botId = url.searchParams.get("botId");
          return Response.json({ chats: chats.listChats(this.db, botId === null || botId === "" ? undefined : botId) });
        }
        if (method === "POST") return this.createChat(request);
        throw methodNotAllowed(["GET", "POST"]);
      }
      throw notFound();
    }

    if (segments.length === 3 && id !== undefined) {
      if (resource === "bots") {
        if (method === "GET") return this.getBot(id);
        if (method === "PATCH") return this.updateBot(request, id);
        throw methodNotAllowed(["GET", "PATCH"]);
      }
      if (resource === "memories") {
        if (method === "GET") return this.getMemory(id);
        if (method === "PATCH") return this.updateMemory(request, id);
        if (method === "DELETE") return this.deleteMemory(id);
        throw methodNotAllowed(["GET", "PATCH", "DELETE"]);
      }
      if (resource === "attachments") {
        return handleAttachmentItem(request, id, { db: this.db, attachments: this.attachments });
      }
      if (resource === "chats") {
        if (method === "GET") return this.getChat(id);
        if (method === "PATCH") return this.updateChat(request, id);
        throw methodNotAllowed(["GET", "PATCH"]);
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "chats" && id !== undefined && sub === "messages") {
      if (method === "GET") return this.listMessages(url, id);
      if (method === "POST") return this.sendMessage(request, id, server);
      throw methodNotAllowed(["GET", "POST"]);
    }

    throw notFound();
  }

  private getBot(id: string): Response {
    const bot = bots.getBot(this.db, id);
    if (bot === null) throw notFound();
    return Response.json({ bot });
  }

  private async createBot(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, BOT_FIELDS);
    const name = readRequiredString(body, "name", 1, 100);
    const instructions = readOptionalString(body, "instructions", 0, 50_000) ?? "";
    const provider = readRequiredString(body, "provider", 1, 200);
    const model = readRequiredString(body, "model", 1, 200);
    this.requireProvider(provider);
    const bot = bots.insertBot(this.db, { name, instructions, provider, model });
    return Response.json({ bot }, { status: 201 });
  }

  private async updateBot(request: Request, id: string): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, BOT_FIELDS);
    if (BOT_FIELDS.every((field) => body[field] === undefined)) {
      throw new ApiError(400, "invalid_request", "Provide at least one field to update.");
    }
    const patch: { name?: string; instructions?: string; provider?: string; model?: string } = {};
    if (body["name"] !== undefined) patch.name = readRequiredString(body, "name", 1, 100);
    if (body["instructions"] !== undefined) patch.instructions = readRequiredString(body, "instructions", 0, 50_000);
    if (body["provider"] !== undefined) patch.provider = readRequiredString(body, "provider", 1, 200);
    if (body["model"] !== undefined) patch.model = readRequiredString(body, "model", 1, 200);
    if (patch.provider !== undefined) this.requireProvider(patch.provider);
    const bot = bots.updateBot(this.db, id, patch);
    if (bot === null) throw notFound();
    return Response.json({ bot });
  }

  private requireProvider(provider: string): void {
    if (this.providers.get(provider) === undefined) {
      throw new ApiError(400, "invalid_request", `Unknown provider "${provider}".`);
    }
    if (!this.providers.isAvailable(provider)) {
      throw new ApiError(400, "invalid_request", `Provider "${provider}" is not available.`);
    }
  }

  private getChat(id: string): Response {
    const chat = chats.getChat(this.db, id);
    if (chat === null) throw notFound();
    return Response.json({ chat });
  }

  private async createChat(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["botId", "title"]);
    const botId = readRequiredString(body, "botId", 1, 200);
    const title = readOptionalString(body, "title", 0, 200) ?? "";
    if (bots.getBot(this.db, botId) === null) throw notFound();
    const chat = chats.insertChat(this.db, { botId, title });
    return Response.json({ chat }, { status: 201 });
  }

  private async updateChat(request: Request, id: string): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["title"]);
    if (body["title"] === undefined) {
      throw new ApiError(400, "invalid_request", "Provide at least one field to update.");
    }
    const title = readRequiredString(body, "title", 0, 200);
    const chat = chats.updateChatTitle(this.db, id, title);
    if (chat === null) throw notFound();
    return Response.json({ chat });
  }

  private listMemories(url: URL): Response {
    const botId = readQueryParam(url.searchParams, "botId");
    const pathRaw = readQueryParam(url.searchParams, "path");
    const queryRaw = readQueryParam(url.searchParams, "q");
    const limit = readLimit(url.searchParams);
    let path: MemoryPathFilter | undefined;
    if (pathRaw !== undefined) path = parseOrInvalid(parseMemoryPathFilter(pathRaw));
    const query = queryRaw === undefined ? undefined : parseOrInvalid(parseMemoryQuery(queryRaw, "q"));
    const memories =
      query !== undefined
        ? memory.searchMemoryNodes(this.db, query, { botId, path, limit })
        : memory.listMemoryNodes(this.db, { botId, path, limit });
    return Response.json({ memories });
  }

  private async createMemory(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, MEMORY_FIELDS);
    if (body["botId"] === undefined) throw invalidRequest('Field "botId" is required.');
    const rawBotId = body["botId"];
    let botId: string | null;
    if (rawBotId === null) {
      botId = null;
    } else if (typeof rawBotId === "string") {
      const trimmed = rawBotId.trim();
      if (trimmed.length < 1 || trimmed.length > 200) {
        throw invalidRequest('Field "botId" must be 1 to 200 characters or null.');
      }
      botId = trimmed;
    } else {
      throw invalidRequest('Field "botId" must be a string or null.');
    }
    for (const field of ["path", "title", "body"] as const) {
      if (body[field] === undefined) throw invalidRequest(`Field "${field}" is required.`);
    }
    const path = parseOrInvalid(parseMemoryPath(body["path"]));
    const title = parseOrInvalid(parseMemoryTitle(body["title"]));
    const text = parseOrInvalid(parseMemoryBody(body["body"]));
    if (botId !== null && bots.getBot(this.db, botId) === null) throw notFound();
    const node = memory.insertMemoryNode(this.db, { botId, path, title, body: text });
    return Response.json({ memory: node }, { status: 201 });
  }

  private getMemory(id: string): Response {
    const node = memory.getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    return Response.json({ memory: node });
  }

  private async updateMemory(request: Request, id: string): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["path", "title", "body"]);
    if (body["path"] === undefined && body["title"] === undefined && body["body"] === undefined) {
      throw invalidRequest("Provide at least one field to update.");
    }
    const patch: { path?: string; title?: string; body?: string } = {};
    if (body["path"] !== undefined) patch.path = parseOrInvalid(parseMemoryPath(body["path"]));
    if (body["title"] !== undefined) patch.title = parseOrInvalid(parseMemoryTitle(body["title"]));
    if (body["body"] !== undefined) patch.body = parseOrInvalid(parseMemoryBody(body["body"]));
    const node = memory.updateMemoryNode(this.db, id, patch);
    if (node === null) throw notFound();
    return Response.json({ memory: node });
  }

  private deleteMemory(id: string): Response {
    if (!memory.removeMemoryNode(this.db, id)) throw notFound();
    return new Response(null, { status: 204 });
  }

  private listMessages(url: URL, chatId: string): Response {
    const chat = chats.getChat(this.db, chatId);
    if (chat === null) throw notFound();
    const limit = readLimit(url.searchParams);
    const before = readBefore(url.searchParams);
    const page = messages.listMessagePage(this.db, chat.id, { limit, before });
    const turnIds = [...new Set(page.messages.filter((message) => message.role === "user").map((message) => message.turnId))];
    const turnMap = turns.getTurns(this.db, turnIds);
    const apiMessages: ApiMessage[] = page.messages.map((message) => {
      if (message.role !== "user") return toApiMessage(message);
      const turn = turnMap.get(message.turnId);
      const info: MessageTurnInfo | undefined =
        turn === undefined
          ? undefined
          : {
              id: turn.id,
              status: turn.status,
              error: turn.errorCode === null ? null : { code: turn.errorCode, message: turn.errorMessage ?? "" },
            };
      return toApiMessage(message, info);
    });
    return Response.json({ messages: apiMessages, nextBefore: page.nextBefore });
  }

  private async sendMessage(request: Request, chatId: string, server?: Server<undefined>): Promise<Response> {
    const chat = chats.getChat(this.db, chatId);
    if (chat === null) throw notFound();
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["text", "attachmentIds"]);
    const attachmentIds = readAttachmentIds(body);
    const text = attachmentIds === undefined ? readMessageText(body) : readAttachmentText(body);
    const bot = bots.getBot(this.db, chat.botId);
    if (bot === null) throw notFound();

    // The client disconnecting (request signal or stream cancel) aborts the turn.
    const abortController = new AbortController();
    const onRequestAbort = (): void => abortController.abort();
    if (request.signal.aborted) abortController.abort();
    else request.signal.addEventListener("abort", onRequestAbort);

    const stream = createTurnStream({
      pingIntervalMs: this.pingIntervalMs,
      onCancel: () => abortController.abort(),
    });

    try {
      this.runner.start({
        chat,
        bot,
        text,
        ...(attachmentIds === undefined ? {} : { attachmentIds }),
        signal: abortController.signal,
        emit: (event) => stream.emit(event),
      });
    } catch (error) {
      stream.dispose();
      request.signal.removeEventListener("abort", onRequestAbort);
      throw error;
    }
    // Bun's default idle timeout would cut the stream; disable it for SSE requests.
    server?.timeout(request, 0);
    return stream.response;
  }
}
