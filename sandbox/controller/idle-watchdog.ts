export type WatchdogState = "running" | "shutting_down" | "stopped";

export type ShutdownReason = "idle_timeout" | "manual" | "signal";

export interface WatchdogStatus {
  readonly state: WatchdogState;
  readonly lastActivityMs: number;
  readonly idleMs: number;
  readonly remainingMs: number;
  readonly timeoutMs: number;
  readonly activityCount: number;
  readonly lastActivitySource: string | null;
  readonly shutdownReason: ShutdownReason | null;
}

export interface IdleWatchdogOptions {
  readonly now?: () => number;
  readonly timeoutMs: number;
  readonly checkIntervalMs?: number;
  readonly onShutdown: (reason: ShutdownReason) => Promise<void> | void;
}

export class IdleWatchdog {
  private readonly now: () => number;
  private readonly timeoutMs: number;
  private readonly checkIntervalMs: number;
  private readonly onShutdown: (reason: ShutdownReason) => Promise<void> | void;
  private state: WatchdogState = "running";
  private lastActivityMs: number;
  private activityCount = 0;
  private lastActivitySource: string | null = null;
  private shutdownReason: ShutdownReason | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private shutdownPromise: Promise<void> | null = null;

  constructor(options: IdleWatchdogOptions) {
    if (!Number.isFinite(options.timeoutMs) || options.timeoutMs <= 0) {
      throw new Error("timeoutMs must be a positive number");
    }
    const checkIntervalMs = options.checkIntervalMs ?? 1000;
    if (!Number.isFinite(checkIntervalMs) || checkIntervalMs <= 0) {
      throw new Error("checkIntervalMs must be a positive number");
    }
    this.now = options.now ?? (() => Date.now());
    this.timeoutMs = options.timeoutMs;
    this.checkIntervalMs = checkIntervalMs;
    this.onShutdown = options.onShutdown;
    this.lastActivityMs = this.now();
  }

  start(): void {
    if (this.state !== "running" || this.timer !== null) return;
    this.timer = setInterval(() => {
      void this.tick().catch(() => {
        // Shutdown errors are surfaced to callers of shutdown(); timer ticks stay safe.
      });
    }, this.checkIntervalMs);
  }

  stop(): void {
    this.clearTimer();
    if (this.state === "running") {
      this.state = "stopped";
    }
  }

  recordActivity(source?: string): void {
    if (this.state !== "running") return;
    this.lastActivityMs = this.now();
    this.activityCount += 1;
    this.lastActivitySource = source ?? "activity";
  }

  async tick(): Promise<boolean> {
    if (this.state === "running" && this.now() - this.lastActivityMs >= this.timeoutMs) {
      await this.shutdown("idle_timeout");
      return true;
    }
    return false;
  }

  shutdown(reason: ShutdownReason): Promise<void> {
    if (this.shutdownPromise !== null) return this.shutdownPromise;
    if (this.state !== "running") return Promise.resolve();
    this.state = "shutting_down";
    this.shutdownReason = reason;
    this.clearTimer();
    this.shutdownPromise = (async () => {
      try {
        await this.onShutdown(reason);
      } finally {
        this.state = "stopped";
      }
    })();
    return this.shutdownPromise;
  }

  status(): WatchdogStatus {
    const nowMs = this.now();
    const idleMs = Math.max(0, nowMs - this.lastActivityMs);
    const remainingMs = Math.max(0, this.timeoutMs - idleMs);
    return {
      state: this.state,
      lastActivityMs: this.lastActivityMs,
      idleMs,
      remainingMs,
      timeoutMs: this.timeoutMs,
      activityCount: this.activityCount,
      lastActivitySource: this.lastActivitySource,
      shutdownReason: this.shutdownReason,
    };
  }

  private clearTimer(): void {
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }
}
