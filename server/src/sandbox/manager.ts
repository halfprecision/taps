import type { Server, WebSocketHandler } from "bun";
import type { SandboxConfig } from "../config/sandbox.ts";
import type { DetectedSandboxRuntime } from "../config/sandbox.ts";
import { SsrfError, resolveAndValidateHost, validatePublicUrl, type DnsLookupFn } from "../web/ssrf.ts";
import { SandboxLoopbackBridge } from "./bridge.ts";
import { SandboxClient } from "./client.ts";
import {
  DEFAULT_SANDBOX_CONTAINER_NAME,
  SandboxRuntimeAdapter,
  defaultSeccompProfilePath,
  type DetectedRuntimeResult,
} from "./runtime.ts";
import {
  ContainerExecTakeoverUpstream,
  TakeoverManager,
  type CreatedTakeoverSession,
  type TakeoverSocketData,
  type TakeoverUpstream,
} from "./takeover.ts";
import type {
  BrowserActRequest,
  BrowserActResult,
  BrowserSnapshotResult,
  SandboxControllerHealth,
  SandboxState,
  SandboxStatus,
} from "./types.ts";
import { SandboxError } from "./types.ts";

export interface SandboxManagerOptions {
  readonly config: SandboxConfig;
  readonly runtime?: SandboxRuntimeAdapter | undefined;
  readonly client?: SandboxClient | undefined;
  readonly takeoverUpstream?: TakeoverUpstream | undefined;
  readonly dnsLookup?: DnsLookupFn | undefined;
  readonly healthTimeoutMs?: number | undefined;
  readonly healthPollIntervalMs?: number | undefined;
  readonly takeoverKeepaliveIntervalMs?: number | undefined;
  readonly now?: (() => number) | undefined;
}

const DEFAULT_HEALTH_TIMEOUT_MS = 20_000;
const DEFAULT_HEALTH_POLL_INTERVAL_MS = 250;

function waitForDelay(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted === true) {
      reject(new SandboxError("sandbox_start_failed", "The sandbox start was aborted."));
      return;
    }
    const timer = setTimeout(() => {
      cleanup();
      resolve();
    }, Math.max(0, ms));
    timer.unref?.();
    const onAbort = (): void => {
      cleanup();
      reject(new SandboxError("sandbox_start_failed", "The sandbox start was aborted."));
    };
    const cleanup = (): void => {
      clearTimeout(timer);
      signal?.removeEventListener("abort", onAbort);
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

function remainingSecondsFromHealth(health: SandboxControllerHealth): number | null {
  const watchdog = health.watchdog as unknown as Record<string, unknown>;
  const seconds = watchdog["remainingSeconds"];
  if (typeof seconds === "number" && Number.isFinite(seconds)) {
    return Math.max(0, Math.floor(seconds));
  }
  const ms = watchdog["remainingMs"];
  if (typeof ms === "number" && Number.isFinite(ms)) {
    return Math.max(0, Math.floor(ms / 1000));
  }
  return null;
}

export class SandboxManager {
  readonly enabled: boolean;
  readonly containerName: string;
  private readonly config: SandboxConfig;
  private readonly runtimeAdapter: SandboxRuntimeAdapter;
  private readonly externalClient: SandboxClient | undefined;
  private readonly takeoverUpstream: TakeoverUpstream | undefined;
  private readonly dnsLookup: DnsLookupFn | undefined;
  private readonly healthTimeoutMs: number;
  private readonly healthPollIntervalMs: number;
  private readonly takeoverKeepaliveIntervalMs: number;
  private readonly takeover: TakeoverManager;
  private readonly now: () => number;
  private state: SandboxState;
  private lastError: string | null = null;
  private detected: DetectedRuntimeResult | null = null;
  private detectPromise: Promise<DetectedRuntimeResult> | null = null;
  private startPromise: Promise<SandboxClient> | null = null;
  private stopPromise: Promise<void> | null = null;
  private client: SandboxClient | null = null;
  private bridge: SandboxLoopbackBridge | null = null;
  private currentRuntime: DetectedSandboxRuntime | null = null;
  private takeoverKeepaliveTimer: ReturnType<typeof setInterval> | null = null;
  private lastTakeoverActivityAtMs = 0;

  constructor(options: SandboxManagerOptions) {
    this.config = options.config;
    this.enabled = options.config.enabled;
    this.containerName = DEFAULT_SANDBOX_CONTAINER_NAME;
    this.runtimeAdapter = options.runtime ?? new SandboxRuntimeAdapter();
    this.externalClient =
      options.client ??
      (options.config.enabled && options.config.controllerUrl !== undefined
        ? new SandboxClient({ baseUrl: options.config.controllerUrl, timeoutMs: 10_000 })
        : undefined);
    this.takeoverUpstream = options.takeoverUpstream;
    this.dnsLookup = options.dnsLookup;
    this.healthTimeoutMs = options.healthTimeoutMs ?? DEFAULT_HEALTH_TIMEOUT_MS;
    this.healthPollIntervalMs = options.healthPollIntervalMs ?? DEFAULT_HEALTH_POLL_INTERVAL_MS;
    const defaultKeepaliveMs = Math.max(
      2_000,
      Math.min(30_000, Math.floor((options.config.idleTimeoutSeconds * 1000) / 3)),
    );
    this.takeoverKeepaliveIntervalMs = options.takeoverKeepaliveIntervalMs ?? defaultKeepaliveMs;
    this.now = options.now ?? Date.now;
    this.takeover = new TakeoverManager({
      ttlSeconds: options.config.takeoverTtlSeconds,
      now: this.now,
      onActivity: () => {
        this.touchTakeoverActivity();
      },
      onSessionsEmpty: () => {
        this.stopTakeoverKeepalive();
      },
    });
    this.state = this.enabled ? "stopped" : "disabled";
  }

  get websocketHandler(): WebSocketHandler<TakeoverSocketData> {
    return this.takeover.websocketHandler;
  }

  private async detectRuntimeOnce(): Promise<DetectedRuntimeResult> {
    if (this.detected !== null) return this.detected;
    if (this.detectPromise !== null) return this.detectPromise;
    this.detectPromise = (async () => {
      try {
        return await this.runtimeAdapter.detect(this.config.runtime);
      } catch {
        return {
          runtime: null,
          available: false,
          reason: "Container runtime detection failed.",
        };
      }
    })();
    try {
      const result = await this.detectPromise;
      this.detected = result;
      return result;
    } finally {
      this.detectPromise = null;
    }
  }

  async ensureRunning(signal?: AbortSignal): Promise<SandboxClient> {
    if (!this.enabled) {
      throw new SandboxError("sandbox_disabled", "The sandbox is disabled on this server.");
    }
    if (this.externalClient !== undefined) {
      try {
        const health = await this.externalClient.health(signal);
        if (health.ok !== true) {
          throw new SandboxError("sandbox_unavailable", "The configured sandbox controller is not healthy.");
        }
        this.state = "running";
        this.lastError = null;
        return this.externalClient;
      } catch (error) {
        this.state = "unavailable";
        this.lastError = "The configured sandbox controller is not reachable.";
        if (error instanceof SandboxError && error.code === "sandbox_invalid_url") throw error;
        throw new SandboxError("sandbox_unavailable", "The configured sandbox controller is not reachable.");
      }
    }
    if (this.state === "running" && this.client !== null && this.currentRuntime !== null) {
      const running = await this.runtimeAdapter.isContainerRunning(
        this.currentRuntime,
        this.containerName,
      );
      if (running) return this.client;
      await this.cleanupRuntime(this.currentRuntime);
      this.state = "stopped";
      this.lastError = null;
    }
    if (this.startPromise !== null) return this.startPromise;
    const startPromise = this.startContainer(signal);
    this.startPromise = startPromise;
    try {
      return await startPromise;
    } finally {
      if (this.startPromise === startPromise) this.startPromise = null;
    }
  }

  private async waitForHealth(client: SandboxClient, signal?: AbortSignal): Promise<void> {
    const deadline = Date.now() + this.healthTimeoutMs;
    let lastError: unknown = null;
    while (true) {
      if (signal?.aborted === true) {
        throw new SandboxError("sandbox_start_failed", "The sandbox start was aborted.");
      }
      const remaining = deadline - Date.now();
      if (remaining < 0) {
        throw new SandboxError("sandbox_start_failed", "The sandbox did not become healthy in time.");
      }
      const controller = new AbortController();
      let pollTimedOut = false;
      const pollTimer = setTimeout(() => {
        pollTimedOut = true;
        controller.abort();
      }, Math.max(1, remaining));
      pollTimer.unref?.();
      const onAbort = (): void => controller.abort();
      if (signal !== undefined) {
        if (signal.aborted) controller.abort();
        else signal.addEventListener("abort", onAbort, { once: true });
      }
      try {
        const health = await client.health(controller.signal);
        if (health.ok === true) return;
        lastError = new Error("The sandbox is not healthy yet.");
      } catch (error) {
        lastError = error;
      } finally {
        clearTimeout(pollTimer);
        if (signal !== undefined) signal.removeEventListener("abort", onAbort);
      }
      if (pollTimedOut || Date.now() >= deadline) {
        if (lastError instanceof SandboxError) {
          throw new SandboxError("sandbox_start_failed", lastError.message);
        }
        throw new SandboxError("sandbox_start_failed", "The sandbox did not become healthy in time.");
      }
      const remainingAfter = deadline - Date.now();
      if (remainingAfter <= 0) {
        throw new SandboxError("sandbox_start_failed", "The sandbox did not become healthy in time.");
      }
      await waitForDelay(Math.min(this.healthPollIntervalMs, remainingAfter), signal);
    }
  }

  private async startContainer(signal?: AbortSignal): Promise<SandboxClient> {
    this.state = "starting";
    this.lastError = null;
    const detected = await this.detectRuntimeOnce();
    if (!detected.available || detected.runtime === null) {
      this.state = "unavailable";
      this.lastError = detected.reason ?? "No supported container runtime is available.";
      throw new SandboxError("sandbox_unavailable", "No supported container runtime is available.");
    }
    const runtime = detected.runtime;
    this.currentRuntime = runtime;
    const seccompProfilePath = this.config.seccompProfilePath ?? defaultSeccompProfilePath();
    let bridge: SandboxLoopbackBridge | null = null;
    try {
      await this.runtimeAdapter.startContainer({
        runtime,
        containerName: this.containerName,
        image: this.config.image,
        seccompProfilePath,
        idleTimeoutSeconds: this.config.idleTimeoutSeconds,
      });
      if (signal?.aborted === true) {
        throw new SandboxError("sandbox_start_failed", "The sandbox start was aborted.");
      }
      bridge = new SandboxLoopbackBridge({
        runtime,
        containerName: this.containerName,
        adapter: this.runtimeAdapter,
        ...(this.config.controllerPort === undefined ? {} : { port: this.config.controllerPort }),
      });
      const client = new SandboxClient({
        baseUrl: bridge.url,
        authToken: bridge.token,
        timeoutMs: 10_000,
      });
      await this.waitForHealth(client, signal);
      this.bridge = bridge;
      this.client = client;
      this.state = "running";
      this.lastError = null;
      return client;
    } catch (error) {
      if (bridge !== null) {
        try {
          await bridge.stop();
        } catch {
          // Best-effort cleanup.
        }
      }
      try {
        await this.runtimeAdapter.stopContainer(runtime, this.containerName);
      } catch {
        // Best-effort cleanup.
      }
      try {
        await this.runtimeAdapter.removeContainer(runtime, this.containerName);
      } catch {
        // Best-effort cleanup.
      }
      this.bridge = null;
      this.client = null;
      this.currentRuntime = null;
      this.state = "error";
      if (error instanceof SandboxError && error.code === "seccomp_profile_missing") {
        this.lastError = error.message;
        throw error;
      }
      const message =
        error instanceof SandboxError ? error.message : "The sandbox failed to start.";
      this.lastError = message;
      throw new SandboxError("sandbox_start_failed", message);
    }
  }

  private async cleanupRuntime(runtime: DetectedSandboxRuntime | null): Promise<void> {
    if (this.bridge !== null) {
      try {
        await this.bridge.stop();
      } catch {
        // Best-effort cleanup.
      }
      this.bridge = null;
    }
    this.client = null;
    if (runtime !== null) {
      try {
        await this.runtimeAdapter.stopContainer(runtime, this.containerName);
      } catch {
        // Best-effort cleanup.
      }
      try {
        await this.runtimeAdapter.removeContainer(runtime, this.containerName);
      } catch {
        // Best-effort cleanup.
      }
    }
    this.currentRuntime = null;
  }

  async status(): Promise<SandboxStatus> {
    const activeTakeoverCount = this.takeover.activeCount();
    const takeoverActive = this.takeover.hasActive();
    const base = {
      enabled: this.enabled,
      image: this.config.image,
      idleTimeoutSeconds: this.config.idleTimeoutSeconds,
      activeTakeoverCount,
      takeoverActive,
    };
    if (!this.enabled) {
      return {
        ...base,
        runtime: null,
        available: false,
        state: "disabled",
        idleRemainingSeconds: null,
        uptimeMs: null,
        error: null,
      };
    }
    if (this.externalClient !== undefined) {
      try {
        const health = await this.externalClient.health();
        this.state = "running";
        this.lastError = null;
        return {
          ...base,
          runtime: null,
          available: true,
          state: "running",
          idleRemainingSeconds: remainingSecondsFromHealth(health),
          uptimeMs: typeof health.uptimeMs === "number" ? health.uptimeMs : null,
          error: null,
        };
      } catch {
        this.state = "unavailable";
        this.lastError = "The configured sandbox controller is not reachable.";
        return {
          ...base,
          runtime: null,
          available: false,
          state: "unavailable",
          idleRemainingSeconds: null,
          uptimeMs: null,
          error: this.lastError,
        };
      }
    }
    const detected = await this.detectRuntimeOnce();
    let state = this.state;
    let idleRemainingSeconds: number | null = null;
    let uptimeMs: number | null = null;
    let error = this.lastError;
    if (!detected.available || detected.runtime === null) {
      if (state === "stopped" || state === "starting") {
        state = "unavailable";
        error = error ?? detected.reason ?? "No supported container runtime is available.";
      }
    }
    if (state === "running" && this.client !== null && detected.runtime !== null) {
      let running = false;
      try {
        running = await this.runtimeAdapter.isContainerRunning(
          detected.runtime,
          this.containerName,
        );
      } catch {
        running = false;
      }
      if (!running) {
        await this.cleanupRuntime(detected.runtime);
        this.state = "stopped";
        this.lastError = null;
        state = "stopped";
        error = null;
      } else {
        try {
          const health = await this.client.health();
          idleRemainingSeconds = remainingSecondsFromHealth(health);
          uptimeMs = typeof health.uptimeMs === "number" ? health.uptimeMs : null;
          error = null;
        } catch {
          await this.cleanupRuntime(detected.runtime);
          this.state = "error";
          this.lastError = "The sandbox controller is not responding.";
          state = "error";
          error = this.lastError;
        }
      }
    }
    return {
      ...base,
      runtime: detected.runtime,
      available: detected.available,
      state,
      idleRemainingSeconds,
      uptimeMs,
      error,
    };
  }

  private assertTakeoverInactive(): void {
    if (this.takeover.hasActive()) {
      throw new SandboxError(
        "sandbox_takeover_active",
        "Browser actions are paused while a human takeover session is active.",
      );
    }
  }

  async openUrl(rawUrl: string, signal?: AbortSignal): Promise<{ ok: true; url: string }> {
    this.assertTakeoverInactive();
    const checked = validatePublicUrl(rawUrl);
    if (!checked.ok) throw new SsrfError(checked.reason);
    await resolveAndValidateHost(checked.url.hostname, this.dnsLookup);
    const client = await this.ensureRunning(signal);
    return client.openUrl(rawUrl, signal);
  }

  async snapshot(
    options?: { readonly maxNodes?: number; readonly maxDepth?: number; readonly includeScreenshot?: boolean },
    signal?: AbortSignal,
  ): Promise<BrowserSnapshotResult> {
    this.assertTakeoverInactive();
    const client = await this.ensureRunning(signal);
    return client.snapshot(options, signal);
  }

  async act(action: BrowserActRequest, signal?: AbortSignal): Promise<BrowserActResult> {
    this.assertTakeoverInactive();
    const client = await this.ensureRunning(signal);
    return client.act(action, signal);
  }

  async close(): Promise<void> {
    this.assertTakeoverInactive();
    await this.stop();
  }

  async createTakeover(
    options?: { readonly ttlSeconds?: number },
    signal?: AbortSignal,
  ): Promise<CreatedTakeoverSession> {
    await this.ensureRunning(signal);
    const created = this.takeover.create(options);
    this.startTakeoverKeepalive();
    return created;
  }

  private recordTakeoverActivityNow(): void {
    const client = this.client ?? this.externalClient;
    if (client === undefined) return;
    this.lastTakeoverActivityAtMs = this.now();
    void client.recordActivity("human_takeover").catch(() => {
      // Best-effort keepalive while a human takeover session is active.
    });
  }

  private touchTakeoverActivity(): void {
    if (!this.takeover.hasActive()) {
      this.stopTakeoverKeepalive();
      return;
    }
    const minGapMs = Math.min(2_000, Math.max(10, Math.floor(this.takeoverKeepaliveIntervalMs / 2)));
    if (this.now() - this.lastTakeoverActivityAtMs < minGapMs) return;
    this.recordTakeoverActivityNow();
  }

  private startTakeoverKeepalive(): void {
    this.recordTakeoverActivityNow();
    if (this.takeoverKeepaliveTimer !== null) return;
    const timer = setInterval(() => {
      if (!this.takeover.hasActive()) {
        this.stopTakeoverKeepalive();
        return;
      }
      this.recordTakeoverActivityNow();
    }, this.takeoverKeepaliveIntervalMs) as ReturnType<typeof setInterval> & { unref?: () => void };
    timer.unref?.();
    this.takeoverKeepaliveTimer = timer;
  }

  private stopTakeoverKeepalive(): void {
    if (this.takeoverKeepaliveTimer !== null) {
      clearInterval(this.takeoverKeepaliveTimer);
      this.takeoverKeepaliveTimer = null;
    }
  }

  revokeTakeover(id: string): boolean {
    return this.takeover.revoke(id);
  }

  handleTakeoverProxy(
    id: string,
    subpath: string,
    request: Request,
    server?: Server<undefined>,
  ): Response | undefined | Promise<Response | undefined> {
    let upstream: TakeoverUpstream;
    if (this.takeoverUpstream !== undefined) {
      upstream = this.takeoverUpstream;
    } else if (this.currentRuntime !== null) {
      upstream = new ContainerExecTakeoverUpstream(this.currentRuntime, this.containerName, {
        adapter: this.runtimeAdapter,
      });
    } else {
      return Response.json(
        { error: "sandbox_unavailable", message: "The sandbox is not running." },
        { status: 503, headers: { "Cache-Control": "no-store" } },
      );
    }
    return this.takeover.handleProxyRequest(id, subpath, request, server, upstream);
  }

  stop(): Promise<void> {
    if (this.stopPromise !== null) return this.stopPromise;
    this.stopPromise = this.doStop().finally(() => {
      this.stopPromise = null;
    });
    return this.stopPromise;
  }

  private async doStop(): Promise<void> {
    const wasUnavailable = this.state === "unavailable";
    this.stopTakeoverKeepalive();
    this.takeover.revokeAll();
    if (this.startPromise !== null) {
      try {
        await this.startPromise;
      } catch {
        // A failed start has already cleaned up.
      }
    }
    if (this.enabled) {
      if (this.state !== "unavailable") this.state = "stopping";
      const client = this.client ?? this.externalClient;
      if (client !== undefined) {
        try {
          await client.shutdown();
        } catch {
          // Best-effort shutdown request.
        }
      }
      if (this.bridge !== null) {
        try {
          await this.bridge.stop();
        } catch {
          // Best-effort cleanup.
        }
        this.bridge = null;
      }
      this.client = null;
      if (this.externalClient === undefined && this.currentRuntime !== null) {
        const runtime = this.currentRuntime;
        try {
          await this.runtimeAdapter.stopContainer(runtime, this.containerName);
        } catch {
          // Best-effort cleanup.
        }
        try {
          await this.runtimeAdapter.removeContainer(runtime, this.containerName);
        } catch {
          // Best-effort cleanup.
        }
        this.currentRuntime = null;
      }
      if (wasUnavailable) {
        this.state = "unavailable";
      } else {
        this.state = "stopped";
        this.lastError = null;
      }
    } else {
      this.state = "disabled";
    }
  }

  async shutdown(): Promise<void> {
    await this.stop();
  }
}
