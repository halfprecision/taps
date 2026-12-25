import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import type { ApiMessage, MessageTurnInfo } from "../domain/types.ts";
import { toApiMessage } from "../domain/types.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import * as bots from "../store/bots.ts";
import * as chats from "../store/chats.ts";
import * as messages from "../store/messages.ts";
import * as turns from "../store/turns.ts";
import type { TurnRunner } from "../turns/runner.ts";
import { ApiError, errorResponse, methodNotAllowed, notFound } from "./errors.ts";
import { createTurnStream } from "./sse.ts";
import {
  expectObject,
  readBefore,
  readJsonBody,
  readLimit,
  readMessageText,
  readOptionalString,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

export interface RouterDeps {
  readonly db: Database;
  readonly providers: ProviderRegistry;
  readonly runner: TurnRunner;
  readonly pingIntervalMs?: number | undefined;
}

const BOT_FIELDS = ["name", "instructions", "provider", "model"] as const;

export class Router {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly runner: TurnRunner;
  private readonly pingIntervalMs: number | undefined;

  constructor(deps: RouterDeps) {
    this.db = deps.db;
    this.providers = deps.providers;
    this.runner = deps.runner;
    this.pingIntervalMs = deps.pingIntervalMs;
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
        return Response.json({ providers: this.providers.ids().map((providerId) => ({ id: providerId })) });
      }
      if (resource === "bots") {
        if (method === "GET") return Response.json({ bots: bots.listBots(this.db) });
        if (method === "POST") return this.createBot(request);
        throw methodNotAllowed(["GET", "POST"]);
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
    rejectUnknownFields(body, ["text"]);
    const text = readMessageText(body);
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
