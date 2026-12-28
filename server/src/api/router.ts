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
import {
  isTaskStatus,
  parseTaskPrompt,
  parseTaskTitle,
  TASK_STATUSES,
  toTaskListItem,
  type Task,
  type TaskStatus,
} from "../domain/tasks.ts";
import type { ApiMessage, MessageTurnInfo } from "../domain/types.ts";
import { toApiMessage } from "../domain/types.ts";
import { ConnectorManager } from "../mcp/manager.ts";
import type { ApprovalService } from "../approvals/service.ts";
import { ProviderDetector } from "../providers/detect.ts";
import type { ProviderManager } from "../providers/manager.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import * as bots from "../store/bots.ts";
import * as chats from "../store/chats.ts";
import * as memory from "../store/memory.ts";
import { clearForgottenFact } from "../store/memory.ts";
import { MemoryRoutes, toV1Memory } from "./memory.ts";
import * as messages from "../store/messages.ts";
import type { AttachmentFiles } from "../store/attachment-files.ts";
import * as providersStore from "../store/providers.ts";
import * as taskStore from "../store/tasks.ts";
import * as turns from "../store/turns.ts";
import type { TaskEventFilter, TaskEvents, TaskStreamEvent } from "../tasks/events.ts";
import type { TaskRunner } from "../tasks/runner.ts";
import { RoutineScheduler } from "../routines/scheduler.ts";
import type { TurnRunner } from "../turns/runner.ts";
import type { SandboxManager } from "../sandbox/manager.ts";
import { WebService } from "../web/service.ts";
import { handleAttachmentCollection, handleAttachmentItem } from "./attachments.ts";
import {
  createBackupResponse,
  getBackupStatusResponse,
  type BackupRouteDeps,
} from "./backup.ts";
import {
  answerApproval,
  cancelApproval,
  getApprovalResponse,
  listApprovalsResponse,
} from "./approvals.ts";
import {
  createConnector,
  deleteConnector,
  listConnectorsResponse,
  refreshConnector,
  updateConnector,
  type ConnectorRouteDeps,
} from "./connectors.ts";
import { ApiError, errorResponse, methodNotAllowed, notFound } from "./errors.ts";
import { PageRoutes } from "./pages.ts";
import { RoutineRoutes } from "./routines.ts";
import { SearchRoutes } from "./search.ts";
import {
  detectedProvidersResponse,
  ProviderCheckLimiter,
  testProvider,
  type ProviderSetupDeps,
} from "./provider-setup.ts";
import {
  createProvider,
  deleteProvider,
  listProvidersResponse,
  updateProvider,
  type ProviderRouteDeps,
} from "./providers.ts";
import { createEventStream, createTurnStream, type EventStream } from "./sse.ts";
import {
  createSandboxTakeover,
  deleteSandboxTakeover,
  getSandboxStatus,
  proxySandboxTakeover,
  type SandboxRouteDeps,
} from "./sandbox.ts";
import { getWebSettings, updateWebSettings, type WebRouteDeps } from "./web.ts";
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
  readonly providerManager: ProviderManager;
  readonly connectorManager?: ConnectorManager | undefined;
  readonly runner: TurnRunner;
  readonly tasks: TaskRunner;
  readonly taskEvents: TaskEvents;
  readonly pingIntervalMs?: number | undefined;
  readonly disconnectGraceMs?: number | undefined;
  readonly attachments?: AttachmentFiles | undefined;
  readonly providerDetector?: ProviderDetector | undefined;
  readonly approvals?: ApprovalService | undefined;
  readonly routineScheduler?: RoutineScheduler | undefined;
  readonly adminToken?: string | undefined;
  readonly readonly?: boolean | undefined;
  readonly web?: WebService | undefined;
  readonly sandbox?: SandboxManager | undefined;
}

const BOT_FIELDS = ["name", "instructions", "provider", "model"] as const;
const MEMORY_FIELDS = ["botId", "path", "title", "body"] as const;
const TASK_FIELDS = ["botId", "title", "prompt", "chatId"] as const;
const DISCONNECT_GRACE_HEADER = "x-taps-disconnect-grace";

function taskStreamEvent(task: Task): TaskStreamEvent {
  const item = toTaskListItem(task);
  if (task.status === "completed") return { type: "task.completed", task: item };
  if (task.status === "failed") return { type: "task.failed", task: item };
  if (task.status === "canceled") return { type: "task.canceled", task: item };
  return { type: "task.updated", task: item };
}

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

function isBackupRouteUrl(rawUrl: string): boolean {
  const segments = new URL(rawUrl).pathname.split("/").filter((segment) => segment.length > 0);
  if (segments[1] !== "admin" || segments[2] !== "backup") return false;
  return segments.length === 3 || (segments.length === 4 && segments[3] === "status");
}

export class Router {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly providerManager: ProviderManager;
  private readonly connectorManager: ConnectorManager;
  private readonly runner: TurnRunner;
  private readonly tasks: TaskRunner;
  private readonly taskEvents: TaskEvents;
  private readonly pingIntervalMs: number | undefined;
  private readonly disconnectGraceMs: number;
  private readonly attachments: AttachmentFiles | undefined;
  private readonly pages: PageRoutes;
  private readonly routines: RoutineRoutes;
  private readonly providerDetector: ProviderDetector;
  private readonly approvals: ApprovalService | undefined;
  private readonly memoryRoutes: MemoryRoutes;
  private readonly searchRoutes: SearchRoutes;
  private readonly web: WebService;
  private readonly sandbox: SandboxManager | undefined;
  private readonly adminToken: string | undefined;
  private readonly readonlyMode: boolean;
  private readonly providerCheckLimiter = new ProviderCheckLimiter();

  constructor(deps: RouterDeps) {
    this.db = deps.db;
    this.providers = deps.providers;
    this.providerManager = deps.providerManager;
    this.connectorManager = deps.connectorManager ?? new ConnectorManager({ db: deps.db });
    this.runner = deps.runner;
    this.tasks = deps.tasks;
    this.taskEvents = deps.taskEvents;
    this.pingIntervalMs = deps.pingIntervalMs;
    this.disconnectGraceMs = deps.disconnectGraceMs ?? 30_000;
    this.attachments = deps.attachments;
    this.approvals = deps.approvals;
    this.web = deps.web ?? new WebService();
    this.sandbox = deps.sandbox;
    this.adminToken = deps.adminToken;
    this.readonlyMode = deps.readonly === true;
    this.pages = new PageRoutes(deps.db);
    const routineScheduler =
      deps.routineScheduler ?? new RoutineScheduler({ db: deps.db, tasks: deps.tasks });
    this.routines = new RoutineRoutes(deps.db, routineScheduler, () => routineScheduler.nowIso());
    this.providerDetector =
      deps.providerDetector ??
      new ProviderDetector({
        allowCli: deps.providerManager.cliAllowed,
        readonly: !deps.providerManager.canManageProviders,
      });
    this.memoryRoutes = new MemoryRoutes({
      db: deps.db,
      providers: deps.providers,
      adminToken: deps.adminToken,
    });
    this.searchRoutes = new SearchRoutes({
      db: deps.db,
      adminToken: deps.adminToken,
    });
  }

  async handle(request: Request, server?: Server<undefined>): Promise<Response | undefined> {
    let response: Response | undefined;
    try {
      response = await this.route(request, server);
    } catch (error) {
      if (error instanceof ApiError) {
        response = errorResponse(error);
      } else {
        console.error("request failed", error);
        response = errorResponse(new ApiError(500, "internal_error", "Internal server error."));
      }
    }
    if (response === undefined) return undefined;
    if (isBackupRouteUrl(request.url)) response.headers.set("Cache-Control", "no-store");
    return response;
  }

  private async route(
    request: Request,
    server?: Server<undefined>,
  ): Promise<Response | undefined> {
    const url = new URL(request.url);
    const segments = url.pathname.split("/").filter((segment) => segment.length > 0);
    const [, resource, id, sub] = segments;
    const method = request.method;

    if (resource === "memory") {
      return this.memoryRoutes.handle(request, url, segments, method);
    }

    if (resource === "sandbox") {
      return this.sandboxRoute(request, url, segments, method, server);
    }

    if (segments.length === 2) {
      if (resource === "search") {
        return this.searchRoutes.handle(request, url, method);
      }
      if (resource === "web") {
        if (method === "GET") return getWebSettings(request, this.webRouteDeps());
        if (method === "PATCH") return updateWebSettings(request, this.webRouteDeps());
        throw methodNotAllowed(["GET", "PATCH"]);
      }
      if (resource === "providers") {
        if (method === "GET") return listProvidersResponse(this.providerRouteDeps());
        if (method === "POST") return createProvider(request, this.providerRouteDeps());
        throw methodNotAllowed(["GET", "POST"]);
      }
      if (resource === "connectors") {
        if (method === "GET") return listConnectorsResponse(this.connectorRouteDeps());
        if (method === "POST") return createConnector(request, this.connectorRouteDeps(), server);
        throw methodNotAllowed(["GET", "POST"]);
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
      if (resource === "tasks") {
        if (method === "GET") return this.listTasks(url);
        if (method === "POST") return this.createTask(request);
        throw methodNotAllowed(["GET", "POST"]);
      }
      if (resource === "pages") {
        if (method === "GET") return this.pages.list(url);
        if (method === "POST") return this.pages.create(request);
        throw methodNotAllowed(["GET", "POST"]);
      }
      if (resource === "routines") {
        if (method === "GET") return this.routines.list(url);
        if (method === "POST") return this.routines.create(request);
        throw methodNotAllowed(["GET", "POST"]);
      }
      if (resource === "approvals") {
        if (method !== "GET") throw methodNotAllowed(["GET"]);
        return listApprovalsResponse(url, { approvals: this.requireApprovals() });
      }
      throw notFound();
    }

    if (segments.length === 3 && id !== undefined) {
      if (resource === "admin" && id === "backup") {
        if (method === "POST") return createBackupResponse(request, this.backupRouteDeps());
        throw methodNotAllowed(["POST"]);
      }
      if (resource === "providers") {
        if (id === "detected" || id === "test") {
          if (id === "detected" && method === "GET") {
            return detectedProvidersResponse(this.providerSetupDeps(), server, request);
          }
          if (id === "test" && method === "POST") {
            return testProvider(request, this.providerSetupDeps(), server);
          }
          const allowed = id === "detected" ? ["GET"] : ["POST"];
          if (method === "PATCH" || method === "DELETE") {
            const exists =
              this.providers.isConfig(id) || providersStore.getProvider(this.db, id) !== null;
            if (!exists) throw methodNotAllowed(allowed);
            if (method === "PATCH") return updateProvider(request, id, this.providerRouteDeps());
            return deleteProvider(request, id, this.providerRouteDeps());
          }
          throw methodNotAllowed(allowed);
        }
        if (method === "PATCH") return updateProvider(request, id, this.providerRouteDeps());
        if (method === "DELETE") return deleteProvider(request, id, this.providerRouteDeps());
        throw methodNotAllowed(["PATCH", "DELETE"]);
      }
      if (resource === "connectors") {
        if (method === "PATCH") return updateConnector(request, id, this.connectorRouteDeps(), server);
        if (method === "DELETE") return deleteConnector(request, id, this.connectorRouteDeps());
        throw methodNotAllowed(["PATCH", "DELETE"]);
      }
      if (resource === "tasks") {
        if (id === "events") {
          if (method !== "GET") throw methodNotAllowed(["GET"]);
          return this.allTaskStream(url, request, server);
        }
        if (method === "GET") return this.getTask(id);
        if (method === "DELETE") return this.deleteTask(id);
        throw methodNotAllowed(["GET", "DELETE"]);
      }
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
      if (resource === "pages") {
        if (method === "GET") return this.pages.get(id);
        if (method === "PATCH") return this.pages.update(request, id);
        if (method === "DELETE") return this.pages.remove(id);
        throw methodNotAllowed(["GET", "PATCH", "DELETE"]);
      }
      if (resource === "routines") {
        if (method === "GET") return this.routines.get(id);
        if (method === "PATCH") return this.routines.update(request, id);
        if (method === "DELETE") return this.routines.remove(id);
        throw methodNotAllowed(["GET", "PATCH", "DELETE"]);
      }
      if (resource === "approvals") {
        if (method !== "GET") throw methodNotAllowed(["GET"]);
        return getApprovalResponse(id, { approvals: this.requireApprovals() });
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "admin" && id === "backup" && sub === "status") {
      if (method === "GET") return getBackupStatusResponse(request, this.backupRouteDeps());
      throw methodNotAllowed(["GET"]);
    }

    if (segments.length === 4 && resource === "chats" && id !== undefined && sub === "messages") {
      if (method === "GET") return this.listMessages(url, id);
      if (method === "POST") return this.sendMessage(request, id, server);
      throw methodNotAllowed(["GET", "POST"]);
    }

    if (segments.length === 4 && resource === "connectors" && id !== undefined && sub !== undefined) {
      if (sub === "refresh") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        return refreshConnector(request, id, this.connectorRouteDeps(), server);
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "tasks" && id !== undefined && sub !== undefined) {
      if (sub === "cancel") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        return this.cancelTask(id);
      }
      if (sub === "events") {
        if (method !== "GET") throw methodNotAllowed(["GET"]);
        return this.taskStream(id, request, server);
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "approvals" && id !== undefined && sub !== undefined) {
      if (sub === "answer") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        return answerApproval(request, id, { approvals: this.requireApprovals() });
      }
      if (sub === "cancel") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        return cancelApproval(id, { approvals: this.requireApprovals() });
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "turns" && id !== undefined && sub !== undefined) {
      if (sub === "cancel") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        return this.cancelTurn(id);
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "routines" && id !== undefined && sub !== undefined) {
      if (sub === "run") {
        if (method !== "POST") throw methodNotAllowed(["POST"]);
        return this.routines.runNow(id);
      }
      if (sub === "runs") {
        if (method !== "GET") throw methodNotAllowed(["GET"]);
        return this.routines.listRuns(url, id);
      }
      throw notFound();
    }

    if (segments.length === 4 && resource === "pages" && id !== undefined && sub === "revisions") {
      if (method !== "GET") throw methodNotAllowed(["GET"]);
      return this.pages.listRevisions(url, id);
    }

    if (
      segments.length === 5 &&
      resource === "pages" &&
      id !== undefined &&
      sub === "revisions" &&
      segments[4] !== undefined
    ) {
      if (method !== "GET") throw methodNotAllowed(["GET"]);
      return this.pages.getRevision(id, segments[4]);
    }

    throw notFound();
  }

  private sandboxRouteDeps(): SandboxRouteDeps {
    if (this.sandbox === undefined) throw notFound();
    return { sandbox: this.sandbox, adminToken: this.adminToken };
  }

  private sandboxRoute(
    request: Request,
    _url: URL,
    segments: readonly string[],
    method: string,
    server?: Server<undefined>,
  ): Response | undefined | Promise<Response | undefined> {
    const deps = this.sandboxRouteDeps();
    const action = segments[2];
    if (action === "status" && segments.length === 3) {
      if (method !== "GET") throw methodNotAllowed(["GET"]);
      return getSandboxStatus(request, deps);
    }
    if (action === "takeover" && segments.length === 3) {
      if (method !== "POST") throw methodNotAllowed(["POST"]);
      return createSandboxTakeover(request, deps);
    }
    if (action === "takeover" && segments.length === 4 && segments[3] !== undefined) {
      if (method !== "DELETE") throw methodNotAllowed(["DELETE"]);
      return deleteSandboxTakeover(request, segments[3], deps);
    }
    if (
      action === "takeover" &&
      segments.length >= 5 &&
      segments[3] !== undefined &&
      segments[4] === "novnc"
    ) {
      if (method !== "GET" && method !== "HEAD") throw methodNotAllowed(["GET", "HEAD"]);
      const subpath = segments.slice(5).join("/");
      return proxySandboxTakeover(request, segments[3], subpath, deps, server);
    }
    throw notFound();
  }

  private backupRouteDeps(): BackupRouteDeps {
    return { db: this.db, adminToken: this.adminToken };
  }

  private providerRouteDeps(): ProviderRouteDeps {
    return { db: this.db, registry: this.providers, manager: this.providerManager, tasks: this.tasks };
  }

  private providerSetupDeps(): ProviderSetupDeps {
    return {
      db: this.db,
      registry: this.providers,
      manager: this.providerManager,
      detector: this.providerDetector,
      limiter: this.providerCheckLimiter,
    };
  }

  private connectorRouteDeps(): ConnectorRouteDeps {
    return { db: this.db, manager: this.connectorManager };
  }

  private webRouteDeps(): WebRouteDeps {
    return {
      db: this.db,
      web: this.web,
      adminToken: this.adminToken,
      readonly: this.readonlyMode,
    };
  }

  private requireApprovals(): ApprovalService {
    if (this.approvals === undefined) throw notFound();
    return this.approvals;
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
    return Response.json({ memories: memories.map(toV1Memory) });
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
    clearForgottenFact(this.db, botId, title, text);
    const node = memory.insertMemoryNode(this.db, { botId, path, title, body: text });
    return Response.json({ memory: toV1Memory(node) }, { status: 201 });
  }

  private getMemory(id: string): Response {
    const node = memory.getMemoryNode(this.db, id);
    if (node === null) throw notFound();
    return Response.json({ memory: toV1Memory(node) });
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
    clearForgottenFact(this.db, node.botId, node.title, node.body);
    return Response.json({ memory: toV1Memory(node) });
  }

  private deleteMemory(id: string): Response {
    if (!memory.removeMemoryNode(this.db, id)) throw notFound();
    return new Response(null, { status: 204 });
  }

  private listTasks(url: URL): Response {
    const statusRaw = readQueryParam(url.searchParams, "status");
    let status: TaskStatus | undefined;
    if (statusRaw !== undefined) {
      if (!isTaskStatus(statusRaw)) {
        throw invalidRequest(`Query parameter "status" must be one of ${TASK_STATUSES.join(", ")}.`);
      }
      status = statusRaw;
    }
    const botId = readQueryParam(url.searchParams, "botId");
    const chatId = readQueryParam(url.searchParams, "chatId");
    const routineId = readQueryParam(url.searchParams, "routineId");
    const limit = readLimit(url.searchParams);
    return Response.json({ tasks: taskStore.listTasks(this.db, { status, botId, chatId, routineId, limit }) });
  }

  private async createTask(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, TASK_FIELDS);
    const botId = readRequiredString(body, "botId", 1, 200);
    const title = parseOrInvalid(parseTaskTitle(body["title"]));
    const prompt = parseOrInvalid(parseTaskPrompt(body["prompt"]));
    const rawChatId = body["chatId"];
    let chatId: string | null = null;
    if (rawChatId !== undefined && rawChatId !== null) {
      if (typeof rawChatId !== "string") {
        throw invalidRequest('Field "chatId" must be a string or null.');
      }
      const trimmed = rawChatId.trim();
      if (trimmed.length < 1 || trimmed.length > 200) {
        throw invalidRequest('Field "chatId" must be 1 to 200 characters or null.');
      }
      chatId = trimmed;
    }
    if (bots.getBot(this.db, botId) === null) throw notFound();
    if (chatId !== null) {
      const chat = chats.getChat(this.db, chatId);
      if (chat === null) throw notFound();
      if (chat.botId !== botId) throw invalidRequest("The chat belongs to another bot.");
    }
    const task = this.tasks.create({ botId, chatId, title, prompt });
    return Response.json({ task }, { status: 201 });
  }

  private getTask(id: string): Response {
    const task = taskStore.getTask(this.db, id);
    if (task === null) throw notFound();
    const events = taskStore.listTaskEvents(this.db, id, 200);
    return Response.json({ task, events });
  }

  private cancelTurn(id: string): Response {
    const turn = turns.getTurns(this.db, [id]).get(id);
    if (turn === undefined) throw notFound();
    this.runner.cancel(id);
    return Response.json({ turn: { id: turn.id, status: turn.status } });
  }

  private deleteTask(id: string): Response {
    if (!this.tasks.remove(id)) throw notFound();
    return new Response(null, { status: 204 });
  }

  private cancelTask(id: string): Response {
    const task = this.tasks.cancel(id);
    if (task === null) throw notFound();
    return Response.json({ task });
  }

  private allTaskStream(url: URL, request: Request, server?: Server<undefined>): Response {
    const botId = readQueryParam(url.searchParams, "botId");
    const chatId = readQueryParam(url.searchParams, "chatId");
    const filter: TaskEventFilter = {
      ...(botId === undefined ? {} : { botId }),
      ...(chatId === undefined ? {} : { chatId }),
    };
    return this.openTaskEventStream(request, server, filter, false);
  }

  private taskStream(id: string, request: Request, server?: Server<undefined>): Response {
    if (taskStore.getTask(this.db, id) === null) throw notFound();
    return this.openTaskEventStream(request, server, { taskId: id }, true, () => {
      const task = taskStore.getTask(this.db, id);
      return task === null ? undefined : taskStreamEvent(task);
    });
  }

  private openTaskEventStream(
    request: Request,
    server: Server<undefined> | undefined,
    filter: TaskEventFilter,
    closeOnFinal: boolean,
    initial?: () => TaskStreamEvent | undefined,
  ): Response {
    let unsubscribe: (() => void) | null = null;
    let cleaned = false;
    let stream: EventStream<TaskStreamEvent> | null = null;

    function cleanup(): void {
      if (cleaned) return;
      cleaned = true;
      request.signal.removeEventListener("abort", onRequestAbort);
      unsubscribe?.();
      unsubscribe = null;
    }

    function onRequestAbort(): void {
      stream?.dispose();
      cleanup();
    }

    const created = createEventStream<TaskStreamEvent>({
      pingIntervalMs: this.pingIntervalMs,
      openComment: "connected",
      isLast: (event) =>
        closeOnFinal &&
        (event.type === "task.completed" ||
          event.type === "task.failed" ||
          event.type === "task.canceled" ||
          event.type === "task.deleted"),
      onCancel: cleanup,
      onClose: cleanup,
    });
    stream = created;
    if (!cleaned) {
      unsubscribe = this.taskEvents.subscribe(filter, {
        onEvent: (event) => {
          created.emit(event);
        },
        onClose: () => {
          created.dispose();
          cleanup();
        },
      });
    }
    if (!cleaned) {
      if (request.signal.aborted) onRequestAbort();
      else request.signal.addEventListener("abort", onRequestAbort);
      if (initial !== undefined) {
        const event = initial();
        if (event !== undefined) created.emit(event);
      }
    }
    server?.timeout(request, 0);
    return created.response;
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
    // Bun's default idle timeout is too short while a client sends the body.
    server?.timeout(request, 0);
    const chat = chats.getChat(this.db, chatId);
    if (chat === null) throw notFound();
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ["text", "attachmentIds"]);
    const attachmentIds = readAttachmentIds(body);
    const text = attachmentIds === undefined ? readMessageText(body) : readAttachmentText(body);
    const bot = bots.getBot(this.db, chat.botId);
    if (bot === null) throw notFound();

    // A client opts into a disconnect grace period with the header; older clients abort at once.
    const graceEnabled = request.headers.get(DISCONNECT_GRACE_HEADER)?.trim() === "1";
    const graceMs = graceEnabled ? this.disconnectGraceMs : 0;

    const abortController = new AbortController();
    let turnFinished = false;
    let graceTimer: ReturnType<typeof setTimeout> | undefined;

    const clearGrace = (): void => {
      if (graceTimer !== undefined) {
        clearTimeout(graceTimer);
        graceTimer = undefined;
      }
    };

    const scheduleDisconnectAbort = (): void => {
      if (turnFinished || abortController.signal.aborted) return;
      if (graceMs <= 0) {
        abortController.abort();
        return;
      }
      if (graceTimer === undefined) {
        graceTimer = setTimeout(() => {
          graceTimer = undefined;
          if (!turnFinished) abortController.abort();
        }, graceMs);
      }
    };

    const onRequestAbort = (): void => {
      scheduleDisconnectAbort();
    };

    const cleanup = (): void => {
      turnFinished = true;
      clearGrace();
      request.signal.removeEventListener("abort", onRequestAbort);
    };

    if (request.signal.aborted) scheduleDisconnectAbort();
    else request.signal.addEventListener("abort", onRequestAbort);

    const stream = createTurnStream({
      pingIntervalMs: this.pingIntervalMs,
      onCancel: () => scheduleDisconnectAbort(),
      onClose: () => request.signal.removeEventListener("abort", onRequestAbort),
    });

    try {
      this.runner.start({
        chat,
        bot,
        text,
        ...(attachmentIds === undefined ? {} : { attachmentIds }),
        signal: abortController.signal,
        emit: (event) => {
          if (event.type === "turn.completed" || event.type === "turn.failed") cleanup();
          stream.emit(event);
        },
      });
    } catch (error) {
      cleanup();
      stream.dispose();
      throw error;
    }
    return stream.response;
  }
}
