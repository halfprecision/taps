import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { Router } from "./api/router.ts";
import type { ProviderRegistry } from "./providers/registry.ts";
import type { AttachmentFiles } from "./store/attachment-files.ts";
import { handleRequest } from "./server.ts";
import { TurnRunner } from "./turns/runner.ts";

export interface AppOptions {
  readonly db: Database;
  readonly providers: ProviderRegistry;
  readonly pingIntervalMs?: number | undefined;
  readonly maxSteps?: number | undefined;
  readonly attachments?: AttachmentFiles | undefined;
}

export interface App {
  fetch(request: Request, server?: Server<undefined>): Response | Promise<Response>;
  shutdown(): Promise<void>;
  recoverInterruptedTurns(): void;
}

export function createApp(options: AppOptions): App {
  const runner = new TurnRunner({
    db: options.db,
    providers: options.providers,
    maxSteps: options.maxSteps,
    attachments: options.attachments,
  });
  const router = new Router({
    db: options.db,
    providers: options.providers,
    runner,
    pingIntervalMs: options.pingIntervalMs,
    attachments: options.attachments,
  });
  return {
    fetch(request, server) {
      const url = new URL(request.url);
      if (url.pathname === "/v1" || url.pathname.startsWith("/v1/")) {
        return router.handle(request, server);
      }
      return handleRequest(request);
    },
    shutdown: () => runner.shutdown(),
    recoverInterruptedTurns: () => runner.recoverInterruptedTurns(),
  };
}
