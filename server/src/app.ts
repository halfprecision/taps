import type { Server, WebSocketHandler } from "bun";
import type { Database } from "bun:sqlite";
import { Router } from "./api/router.ts";
import { MemoryCleanupService } from "./memory/cleanup.ts";
import { MemoryLearningService } from "./memory/learning.ts";
import { ApprovalService } from "./approvals/service.ts";
import type { Connector } from "./domain/connectors.ts";
import { DEFAULT_SANDBOX_CONFIG, type SandboxConfig } from "./config/sandbox.ts";
import type { WebConfig } from "./config/web.ts";
import { ConnectorManager, type ConnectorLimits } from "./mcp/manager.ts";
import { ProviderDetector } from "./providers/detect.ts";
import { ProviderManager } from "./providers/manager.ts";
import type { ProviderRegistry } from "./providers/registry.ts";
import { RoutineScheduler } from "./routines/scheduler.ts";
import { SandboxManager } from "./sandbox/manager.ts";
import type { TakeoverSocketData } from "./sandbox/takeover.ts";
import type { AttachmentFiles } from "./store/attachment-files.ts";
import { handleRequest } from "./server.ts";
import { TaskEvents } from "./tasks/events.ts";
import { TaskRunner } from "./tasks/runner.ts";
import { TurnRunner } from "./turns/runner.ts";
import { WebService } from "./web/service.ts";

export interface ProviderManagementOptions {
  readonly adminToken?: string | undefined;
  readonly readonly?: boolean | undefined;
  readonly allowCli?: boolean | undefined;
  readonly ollamaBaseUrl?: string | undefined;
}

export interface ConnectorManagementOptions {
  readonly config?: readonly Connector[] | undefined;
  readonly allowStdio?: boolean | undefined;
  readonly limits?: Partial<ConnectorLimits> | undefined;
}

export interface AppOptions {
  readonly db: Database;
  readonly providers: ProviderRegistry;
  readonly pingIntervalMs?: number | undefined;
  readonly disconnectGraceMs?: number | undefined;
  readonly maxSteps?: number | undefined;
  readonly attachments?: AttachmentFiles | undefined;
  readonly providerManagement?: ProviderManagementOptions | undefined;
  readonly connectors?: ConnectorManagementOptions | undefined;
  readonly taskConcurrency?: number | undefined;
  readonly maxTaskSteps?: number | undefined;
  readonly web?: WebConfig | WebService | undefined;
  readonly sandbox?: SandboxConfig | SandboxManager | undefined;
  readonly approvals?: {
    readonly now?: (() => string | Date) | undefined;
    readonly ttlMs?: number | undefined;
    readonly sweepMs?: number | undefined;
  } | undefined;
  readonly routines?: {
    readonly now?: (() => string | Date) | undefined;
    readonly tickMs?: number | undefined;
    readonly graceMs?: number | undefined;
  } | undefined;
  readonly memory?: {
    readonly now?: (() => string | Date) | undefined;
    readonly sweepMs?: number | undefined;
    readonly cleanupMs?: number | undefined;
    readonly timeoutMs?: number | undefined;
  } | undefined;
}

export interface App {
  fetch(request: Request, server?: Server<undefined>): Response | Promise<Response>;
  readonly websocket?: WebSocketHandler<TakeoverSocketData>;
  shutdown(): Promise<void>;
  recoverInterruptedTurns(): void;
  recoverTasks(): void;
  startConnectors?(): void;
  startMemory?(): void;
}

export function createApp(options: AppOptions): App & { startConnectors(): void; startMemory(): void } {
  const connectorManager = new ConnectorManager({
    db: options.db,
    config: options.connectors?.config,
    adminToken: options.providerManagement?.adminToken,
    readonly: options.providerManagement?.readonly,
    allowStdio: options.connectors?.allowStdio,
    limits: options.connectors?.limits,
  });
  const webService =
    options.web instanceof WebService
      ? options.web
      : new WebService({
          config: options.web,
          db: options.db,
          readonly: options.providerManagement?.readonly,
          requiresAdminToken:
            Boolean(options.providerManagement?.adminToken) &&
            options.providerManagement?.readonly !== true,
        });
  const sandboxManager =
    options.sandbox instanceof SandboxManager
      ? options.sandbox
      : new SandboxManager({ config: options.sandbox ?? DEFAULT_SANDBOX_CONFIG });
  const taskEvents = new TaskEvents();
  const approvalService = new ApprovalService({
    db: options.db,
    events: taskEvents,
    connectors: connectorManager,
    ...options.approvals,
  });
  const taskRunner = new TaskRunner({
    db: options.db,
    providers: options.providers,
    events: taskEvents,
    concurrency: options.taskConcurrency,
    maxSteps: options.maxTaskSteps,
    connectors: connectorManager,
    approvals: approvalService,
    web: webService,
    sandbox: sandboxManager,
  });
  approvalService.attach(taskRunner);
  const routineScheduler = new RoutineScheduler({
    db: options.db,
    tasks: taskRunner,
    ...options.routines,
  });
  const memoryLearning = new MemoryLearningService({
    db: options.db,
    providers: options.providers,
    now: options.memory?.now,
    sweepMs: options.memory?.sweepMs,
    timeoutMs: options.memory?.timeoutMs,
  });
  const memoryCleanup = new MemoryCleanupService({
    db: options.db,
    now: options.memory?.now,
    intervalMs: options.memory?.cleanupMs,
  });
  const runner = new TurnRunner({
    db: options.db,
    providers: options.providers,
    maxSteps: options.maxSteps,
    attachments: options.attachments,
    tasks: taskRunner,
    connectors: connectorManager,
    approvals: approvalService,
    onTurnCompleted: (info) => memoryLearning.onTurnCompleted(info),
    web: webService,
    sandbox: sandboxManager,
  });
  const providerManager = new ProviderManager({
    db: options.db,
    registry: options.providers,
    adminToken: options.providerManagement?.adminToken,
    readonly: options.providerManagement?.readonly,
    allowCli: options.providerManagement?.allowCli,
  });
  const providerDetector = new ProviderDetector({
    allowCli: options.providerManagement?.allowCli === true,
    readonly: options.providerManagement?.readonly === true,
    ...(options.providerManagement?.ollamaBaseUrl === undefined
      ? {}
      : { ollamaBaseUrl: options.providerManagement.ollamaBaseUrl }),
  });
  const router = new Router({
    db: options.db,
    providers: options.providers,
    providerManager,
    connectorManager,
    runner,
    tasks: taskRunner,
    taskEvents,
    pingIntervalMs: options.pingIntervalMs,
    disconnectGraceMs: options.disconnectGraceMs,
    attachments: options.attachments,
    providerDetector,
    approvals: approvalService,
    routineScheduler,
    adminToken: options.providerManagement?.adminToken,
    readonly: options.providerManagement?.readonly,
    web: webService,
    sandbox: sandboxManager,
  });
  return {
    websocket: sandboxManager.websocketHandler,
    fetch(request, server) {
      const url = new URL(request.url);
      if (url.pathname === "/v1" || url.pathname.startsWith("/v1/")) {
        return router.handle(request, server) as Response | Promise<Response>;
      }
      return handleRequest(request);
    },
    shutdown: async () => {
      try {
        routineScheduler.stop();
        approvalService.stop();
        memoryCleanup.stop();
        await Promise.all([runner.shutdown(), taskRunner.shutdown(), memoryLearning.stop()]);
      } finally {
        try {
          await connectorManager.shutdown();
        } finally {
          await sandboxManager.shutdown();
        }
      }
    },
    recoverInterruptedTurns: () => runner.recoverInterruptedTurns(),
    recoverTasks: () => {
      taskRunner.recover();
      approvalService.start();
      routineScheduler.start();
    },
    startConnectors: () => connectorManager.start(),
    startMemory: () => {
      memoryLearning.start();
      memoryCleanup.start();
    },
  };
}
