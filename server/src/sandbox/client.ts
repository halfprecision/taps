import { isRecord } from "../domain/blocks.ts";
import { typingTimeoutMs } from "./bridge.ts";
import type {
  AtSpiSnapshot,
  BrowserActRequest,
  BrowserActResult,
  BrowserScreenshot,
  BrowserSnapshotResult,
  SandboxControllerHealth,
  ScreenshotMetadata,
} from "./types.ts";
import { SandboxError } from "./types.ts";

export function assertLoopbackHttpUrl(rawUrl: string): URL {
  let url: URL;
  try {
    url = new URL(rawUrl);
  } catch {
    throw new SandboxError("sandbox_invalid_url", "The sandbox URL must be a valid loopback http URL.");
  }
  if (url.protocol !== "http:") {
    throw new SandboxError("sandbox_invalid_url", "The sandbox URL must use http.");
  }
  if (url.hostname !== "127.0.0.1" && url.hostname !== "[::1]" && url.hostname !== "::1") {
    throw new SandboxError("sandbox_invalid_url", "The sandbox URL must point to a loopback address.");
  }
  if (url.username !== "" || url.password !== "") {
    throw new SandboxError("sandbox_invalid_url", "The sandbox URL must not include user info.");
  }
  return url;
}

export interface SandboxClientOptions {
  readonly baseUrl: string;
  readonly authToken?: string;
  readonly timeoutMs?: number;
  readonly maxJsonBytes?: number;
  readonly maxBinaryBytes?: number;
  readonly fetchFn?: typeof fetch;
}

const DEFAULT_TIMEOUT_MS = 20_000;
const DEFAULT_MAX_JSON_BYTES = 4 * 1024 * 1024;
const DEFAULT_MAX_BINARY_BYTES = 8 * 1024 * 1024;

interface RawResponse {
  readonly status: number;
  readonly headers: Headers;
  readonly bytes: Uint8Array;
}

function parseJsonObject(bytes: Uint8Array): Record<string, unknown> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new SandboxError("sandbox_request_failed", "The sandbox returned invalid JSON.");
  }
  if (!isRecord(parsed)) {
    throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected response.");
  }
  return parsed;
}

function parseImageDimension(raw: string | null): number | null {
  if (raw === null) return null;
  const value = raw.trim();
  if (!/^\d+$/.test(value)) return null;
  const parsed = Number(value);
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : null;
}

export class SandboxClient {
  private readonly baseUrl: string;
  private readonly authToken: string | undefined;
  private readonly timeoutMs: number;
  private readonly maxJsonBytes: number;
  private readonly maxBinaryBytes: number;
  private readonly fetchFn: typeof fetch;

  constructor(options: SandboxClientOptions) {
    assertLoopbackHttpUrl(options.baseUrl);
    this.baseUrl = options.baseUrl.replace(/\/+$/, "");
    this.authToken = options.authToken;
    this.timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
    this.maxJsonBytes = options.maxJsonBytes ?? DEFAULT_MAX_JSON_BYTES;
    this.maxBinaryBytes = options.maxBinaryBytes ?? DEFAULT_MAX_BINARY_BYTES;
    this.fetchFn = options.fetchFn ?? fetch;
  }

  private async request(
    method: "GET" | "POST",
    path: string,
    body: unknown,
    signal: AbortSignal | undefined,
    maxBytes: number,
    timeoutMsOverride?: number,
  ): Promise<RawResponse> {
    const url = `${this.baseUrl}${path}`;
    assertLoopbackHttpUrl(url);
    const controller = new AbortController();
    let timedOut = false;
    let callerAborted = false;
    const effectiveTimeoutMs = timeoutMsOverride ?? this.timeoutMs;
    const timer = setTimeout(() => {
      timedOut = true;
      controller.abort();
    }, effectiveTimeoutMs);
    timer.unref?.();
    const onCallerAbort = (): void => {
      callerAborted = true;
      controller.abort();
    };
    if (signal !== undefined) {
      if (signal.aborted) onCallerAbort();
      else signal.addEventListener("abort", onCallerAbort, { once: true });
    }
    const headers: Record<string, string> = { Accept: "application/json" };
    if (this.authToken !== undefined && this.authToken !== "") {
      headers["Authorization"] = `Bearer ${this.authToken}`;
    }
    const init: RequestInit = {
      method,
      headers,
      redirect: "manual",
      signal: controller.signal,
    };
    if (body !== undefined) {
      headers["Content-Type"] = "application/json";
      init.body = JSON.stringify(body);
    }
    try {
      let response: Response;
      try {
        response = await this.fetchFn(url, init);
      } catch {
        if (timedOut) throw new SandboxError("sandbox_request_failed", "The sandbox request timed out.");
        if (callerAborted) throw new SandboxError("sandbox_request_failed", "The sandbox request was aborted.");
        throw new SandboxError("sandbox_request_failed", "The sandbox request failed.");
      }
      if (response.status >= 300 && response.status < 400) {
        try {
          await response.body?.cancel();
        } catch {
          // The body is being discarded.
        }
        throw new SandboxError("sandbox_request_failed", "Redirects are not allowed on the sandbox loopback client.");
      }
      if (response.status < 200 || response.status >= 300) {
        try {
          await response.body?.cancel();
        } catch {
          // The body is being discarded.
        }
        throw new SandboxError(
          "sandbox_request_failed",
          `The sandbox request returned HTTP ${response.status}.`,
        );
      }
      const declared = response.headers.get("content-length");
      if (declared !== null && /^\d+$/.test(declared.trim()) && Number(declared) > maxBytes) {
        try {
          await response.body?.cancel();
        } catch {
          // The body is being discarded.
        }
        throw new SandboxError("sandbox_request_failed", "Sandbox response exceeded size limit.");
      }
      const bytes = await this.readLimited(response, maxBytes);
      return { status: response.status, headers: response.headers, bytes };
    } finally {
      clearTimeout(timer);
      if (signal !== undefined) signal.removeEventListener("abort", onCallerAbort);
    }
  }

  private async readLimited(response: Response, maxBytes: number): Promise<Uint8Array> {
    const stream = response.body;
    if (stream === null) return new Uint8Array(0);
    const reader = stream.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;
    try {
      while (true) {
        const next = await reader.read();
        if (next.done) break;
        const chunk = next.value;
        total += chunk.byteLength;
        if (total > maxBytes) {
          try {
            await reader.cancel();
          } catch {
            // The stream is already being torn down.
          }
          throw new SandboxError("sandbox_request_failed", "Sandbox response exceeded size limit.");
        }
        chunks.push(chunk);
      }
    } finally {
      reader.releaseLock();
    }
    const out = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
      out.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return out;
  }

  async health(signal?: AbortSignal): Promise<SandboxControllerHealth> {
    const response = await this.request("GET", "/health", undefined, signal, this.maxJsonBytes);
    const parsed = parseJsonObject(response.bytes);
    if (parsed["ok"] !== true || !isRecord(parsed["watchdog"]) || typeof parsed["uptimeMs"] !== "number") {
      throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected health response.");
    }
    return parsed as unknown as SandboxControllerHealth;
  }

  async recordActivity(source: string, signal?: AbortSignal): Promise<void> {
    await this.request("POST", "/activity", { source }, signal, this.maxJsonBytes);
  }

  async checkEgress(
    target: { readonly url?: string; readonly host?: string; readonly ip?: string },
    signal?: AbortSignal,
  ): Promise<{ allowed: boolean; reason?: string }> {
    const response = await this.request("POST", "/egress/check", target, signal, this.maxJsonBytes);
    const parsed = parseJsonObject(response.bytes);
    if (parsed["ok"] !== true || !isRecord(parsed["decision"])) {
      throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected egress response.");
    }
    const decision = parsed["decision"];
    const allowed = decision["allowed"];
    if (typeof allowed !== "boolean") {
      throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected egress response.");
    }
    const reason = decision["reason"];
    return typeof reason === "string" ? { allowed, reason } : { allowed };
  }

  async shutdown(signal?: AbortSignal): Promise<void> {
    await this.request("POST", "/shutdown", undefined, signal, this.maxJsonBytes);
  }

  async openUrl(url: string, signal?: AbortSignal): Promise<{ ok: true; url: string }> {
    const response = await this.request(
      "POST",
      "/browser/open",
      { url },
      signal,
      this.maxJsonBytes,
      Math.max(this.timeoutMs, typingTimeoutMs(url.length) + 10_000),
    );
    const parsed = parseJsonObject(response.bytes);
    if (parsed["ok"] !== true || typeof parsed["url"] !== "string") {
      throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected browser response.");
    }
    return { ok: true, url: parsed["url"] };
  }

  async snapshot(
    options?: { readonly maxNodes?: number; readonly maxDepth?: number; readonly includeScreenshot?: boolean },
    signal?: AbortSignal,
  ): Promise<BrowserSnapshotResult> {
    const body: Record<string, unknown> = {};
    if (options?.maxNodes !== undefined) body["maxNodes"] = options.maxNodes;
    if (options?.maxDepth !== undefined) body["maxDepth"] = options.maxDepth;
    if (options?.includeScreenshot !== undefined) body["includeScreenshot"] = options.includeScreenshot;
    const response = await this.request("POST", "/browser/snapshot", body, signal, this.maxJsonBytes);
    const parsed = parseJsonObject(response.bytes);
    if (!isRecord(parsed["snapshot"]) || typeof parsed["summary"] !== "string") {
      throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected snapshot response.");
    }
    const screenshotRaw = parsed["screenshot"];
    let screenshot: ScreenshotMetadata | null = null;
    if (screenshotRaw !== null && screenshotRaw !== undefined) {
      if (!isRecord(screenshotRaw)) {
        throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected snapshot response.");
      }
      const width = screenshotRaw["width"];
      const height = screenshotRaw["height"];
      const sizeBytes = screenshotRaw["sizeBytes"];
      if (
        (width !== null && typeof width !== "number") ||
        (height !== null && typeof height !== "number") ||
        typeof sizeBytes !== "number"
      ) {
        throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected snapshot response.");
      }
      screenshot = { mimeType: "image/png", width, height, sizeBytes };
    }
    return {
      snapshot: parsed["snapshot"] as unknown as AtSpiSnapshot,
      summary: parsed["summary"],
      screenshot,
    };
  }

  async screenshot(signal?: AbortSignal): Promise<BrowserScreenshot> {
    const response = await this.request("POST", "/browser/screenshot", undefined, signal, this.maxBinaryBytes);
    return {
      mimeType: "image/png",
      width: parseImageDimension(response.headers.get("x-taps-image-width")),
      height: parseImageDimension(response.headers.get("x-taps-image-height")),
      sizeBytes: response.bytes.byteLength,
      data: response.bytes,
    };
  }

  async act(action: BrowserActRequest, signal?: AbortSignal): Promise<BrowserActResult> {
    const timeoutMsOverride =
      action.action === "type" && action.text !== undefined
        ? Math.max(this.timeoutMs, typingTimeoutMs(action.text.length) + 5_000)
        : undefined;
    const response = await this.request(
      "POST",
      "/browser/act",
      action,
      signal,
      this.maxJsonBytes,
      timeoutMsOverride,
    );
    const parsed = parseJsonObject(response.bytes);
    if (parsed["ok"] !== true) {
      throw new SandboxError("sandbox_request_failed", "The sandbox returned an unexpected browser response.");
    }
    return { ok: true, action: action.action };
  }
}
