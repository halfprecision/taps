import type { DetectedSandboxRuntime } from "../config/sandbox.ts";

export type SandboxErrorCode =
  | "sandbox_disabled"
  | "sandbox_unavailable"
  | "seccomp_profile_missing"
  | "sandbox_start_failed"
  | "sandbox_request_failed"
  | "sandbox_invalid_url"
  | "sandbox_takeover_active"
  | "takeover_not_found"
  | "takeover_unauthorized";

export class SandboxError extends Error {
  override readonly name = "SandboxError";
  readonly code: SandboxErrorCode;

  constructor(code: SandboxErrorCode, message: string) {
    super(message);
    this.code = code;
  }
}

export type SandboxState =
  | "disabled"
  | "unavailable"
  | "stopped"
  | "starting"
  | "running"
  | "stopping"
  | "error";

export interface SandboxStatus {
  readonly enabled: boolean;
  readonly runtime: DetectedSandboxRuntime | null;
  readonly available: boolean;
  readonly state: SandboxState;
  readonly image: string;
  readonly idleTimeoutSeconds: number;
  readonly idleRemainingSeconds: number | null;
  readonly uptimeMs: number | null;
  readonly activeTakeoverCount: number;
  readonly takeoverActive: boolean;
  readonly error: string | null;
}

export interface AtSpiBounds {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

export interface AtSpiPoint {
  readonly x: number;
  readonly y: number;
}

export interface NormalizedAtSpiNode {
  readonly id: string;
  readonly role: string;
  readonly name: string;
  readonly value?: string;
  readonly bounds: AtSpiBounds;
  readonly center: AtSpiPoint;
  readonly states: readonly string[];
}

export interface AtSpiSnapshot {
  readonly version: 1;
  readonly capturedAt: string;
  readonly app: string;
  readonly nodes: readonly NormalizedAtSpiNode[];
}

export interface ScreenshotMetadata {
  readonly mimeType: "image/png";
  readonly width: number | null;
  readonly height: number | null;
  readonly sizeBytes: number;
}

export interface BrowserSnapshotResult {
  readonly snapshot: AtSpiSnapshot;
  readonly summary: string;
  readonly screenshot: ScreenshotMetadata | null;
}

export type BrowserActAction = "click" | "double_click" | "right_click" | "type" | "key" | "scroll";
export type BrowserScrollDirection = "up" | "down" | "left" | "right";

export interface BrowserActRequest {
  readonly action: BrowserActAction;
  readonly x?: number;
  readonly y?: number;
  readonly text?: string;
  readonly key?: string;
  readonly direction?: BrowserScrollDirection;
  readonly amount?: number;
}

export interface BrowserActResult {
  readonly ok: true;
  readonly action: BrowserActAction;
}

export interface SandboxWatchdogHealth {
  readonly state: string;
  readonly idleTimeoutSeconds: number;
  readonly lastActivityAt: string | number | null;
  readonly activityCount: number;
  readonly lastActivitySource: string | null;
  readonly idleForSeconds: number;
  readonly remainingSeconds: number;
}

export interface SandboxControllerHealth {
  readonly ok: boolean;
  readonly uptimeMs: number;
  readonly watchdog: SandboxWatchdogHealth;
}

export interface BrowserScreenshot {
  readonly mimeType: "image/png";
  readonly width: number | null;
  readonly height: number | null;
  readonly sizeBytes: number;
  readonly data: Uint8Array;
}
