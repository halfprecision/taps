import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import type { Server } from "bun";
import type { DetectedSandboxRuntime } from "../config/sandbox.ts";
import { isRecord } from "../domain/blocks.ts";
import type { SandboxRuntimeAdapter, CommandResult } from "./runtime.ts";
import type { BrowserActAction, BrowserScrollDirection, ScreenshotMetadata } from "./types.ts";

class BridgeError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

const DISPLAY_ENV = { DISPLAY: ":99" } as const;
const SNAPSHOT_ENV = {
  DISPLAY: ":99",
  DBUS_SESSION_BUS_ADDRESS: "unix:path=/tmp/taps-runtime/bus",
} as const;
const MAX_BODY_BYTES = 64 * 1024;
const ACTIONS: readonly BrowserActAction[] = [
  "click",
  "double_click",
  "right_click",
  "type",
  "key",
  "scroll",
];
const DIRECTIONS: readonly BrowserScrollDirection[] = ["up", "down", "left", "right"];
const KEY_PATTERN = /^[A-Za-z0-9_+:-]{1,64}$/;
export const TYPE_DELAY_MS = 10;

export function typingTimeoutMs(charCount: number): number {
  return Math.max(10_000, charCount * TYPE_DELAY_MS * 2 + 10_000);
}

const PY_SNAPSHOT_META = [
  "import json,struct,sys",
  "with open(sys.argv[1], 'rb') as handle:",
  "    data = handle.read()",
  "if len(data) < 24 or data[:8] != b'\\x89PNG\\r\\n\\x1a\\n':",
  "    raise SystemExit(2)",
  "width, height = struct.unpack('>II', data[16:24])",
  "print(json.dumps({'width': width, 'height': height, 'sizeBytes': len(data)}))",
].join("\n");

const PY_READ_PNG = [
  "import sys",
  "with open(sys.argv[1], 'rb') as handle:",
  "    data = handle.read()",
  "if len(data) < 24 or data[:8] != b'\\x89PNG\\r\\n\\x1a\\n':",
  "    raise SystemExit(2)",
  "sys.stdout.buffer.write(data)",
].join("\n");

function hasControl(value: string): boolean {
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    if (code < 0x20 || code === 0x7f) return true;
  }
  return false;
}

function pngDimensions(bytes: Uint8Array): { width: number; height: number } | null {
  if (bytes.byteLength < 24) return null;
  const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  for (let index = 0; index < signature.length; index += 1) {
    if (bytes[index] !== signature[index]) return null;
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  return { width: view.getUint32(16, false), height: view.getUint32(20, false) };
}

function buildSummary(nodeList: readonly unknown[]): string {
  const lines: string[] = [];
  for (let index = 0; index < nodeList.length; index += 1) {
    const raw = nodeList[index];
    if (!isRecord(raw)) continue;
    const id = typeof raw["id"] === "string" ? raw["id"] : `n${index + 1}`;
    const role = typeof raw["role"] === "string" ? raw["role"] : "unknown";
    const name = typeof raw["name"] === "string" ? raw["name"] : "";
    let x = 0;
    let y = 0;
    if (
      isRecord(raw["center"]) &&
      typeof raw["center"]["x"] === "number" &&
      typeof raw["center"]["y"] === "number"
    ) {
      x = raw["center"]["x"];
      y = raw["center"]["y"];
    } else if (
      isRecord(raw["bounds"]) &&
      typeof raw["bounds"]["x"] === "number" &&
      typeof raw["bounds"]["y"] === "number" &&
      typeof raw["bounds"]["width"] === "number" &&
      typeof raw["bounds"]["height"] === "number"
    ) {
      x = raw["bounds"]["x"] + raw["bounds"]["width"] / 2;
      y = raw["bounds"]["y"] + raw["bounds"]["height"] / 2;
    }
    const states =
      Array.isArray(raw["states"]) ? raw["states"].filter((item): item is string => typeof item === "string") : [];
    const stateText = states.length > 0 ? ` [${states.join(" ")}]` : "";
    lines.push(`${id} ${role} ${JSON.stringify(name)} (${Math.round(x)},${Math.round(y)})${stateText}`);
  }
  return lines.join("\n");
}

function jsonError(status: number, code: string): Response {
  return Response.json({ ok: false, error: code }, { status, headers: { "Cache-Control": "no-store" } });
}

function decode(bytes: Uint8Array): string {
  return new TextDecoder().decode(bytes);
}

function parseIntInRange(
  raw: unknown,
  fallback: number,
  min: number,
  max: number,
): number | null {
  if (raw === undefined) return fallback;
  if (typeof raw !== "number" || !Number.isInteger(raw) || raw < min || raw > max) return null;
  return raw;
}

export interface SandboxLoopbackBridgeOptions {
  readonly runtime: DetectedSandboxRuntime;
  readonly containerName: string;
  readonly adapter: SandboxRuntimeAdapter;
  readonly port?: number;
}

export class SandboxLoopbackBridge {
  readonly url: string;
  readonly token: string;
  readonly port: number;
  private readonly runtime: DetectedSandboxRuntime;
  private readonly containerName: string;
  private readonly adapter: SandboxRuntimeAdapter;
  private readonly tokenDigest: Buffer;
  private readonly server: Server<undefined>;
  private stopped = false;

  constructor(options: SandboxLoopbackBridgeOptions) {
    this.runtime = options.runtime;
    this.containerName = options.containerName;
    this.adapter = options.adapter;
    this.token = randomBytes(32).toString("hex");
    this.tokenDigest = createHash("sha256").update(this.token).digest();
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: options.port ?? 0,
      fetch: (request) => this.handle(request),
    });
    this.server = server;
    this.port = server.port ?? 0;
    this.url = `http://127.0.0.1:${this.port}`;
  }

  async stop(): Promise<void> {
    if (this.stopped) return;
    this.stopped = true;
    await this.server.stop(true);
  }

  private authorized(request: Request): boolean {
    const header = request.headers.get("authorization") ?? "";
    const match = /^Bearer[ \t]+(.+)$/i.exec(header.trim());
    const presented = match?.[1];
    if (presented === undefined || presented === "") return false;
    const digest = createHash("sha256").update(presented).digest();
    return digest.length === this.tokenDigest.length && timingSafeEqual(digest, this.tokenDigest);
  }

  private async readJsonObject(request: Request): Promise<Record<string, unknown>> {
    const declared = request.headers.get("content-length");
    if (declared !== null && /^\d+$/.test(declared.trim()) && Number(declared) > MAX_BODY_BYTES) {
      throw new BridgeError(413, "payload_too_large");
    }
    const text = await request.text();
    if (new TextEncoder().encode(text).byteLength > MAX_BODY_BYTES) {
      throw new BridgeError(413, "payload_too_large");
    }
    if (text.trim() === "") return {};
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
    } catch {
      throw new BridgeError(400, "invalid_request");
    }
    if (!isRecord(parsed)) throw new BridgeError(400, "invalid_request");
    return parsed;
  }

  private async exec(
    argv: readonly string[],
    env?: Readonly<Record<string, string>>,
    options: { readonly timeoutMs?: number; readonly maxOutputBytes?: number } = {},
  ): Promise<CommandResult> {
    try {
      return await this.adapter.execInContainer(this.runtime, this.containerName, argv, {
        ...(env === undefined ? {} : { env }),
        ...(options.timeoutMs === undefined ? {} : { timeoutMs: options.timeoutMs }),
        ...(options.maxOutputBytes === undefined ? {} : { maxOutputBytes: options.maxOutputBytes }),
      });
    } catch (error) {
      if (error instanceof BridgeError) throw error;
      throw new BridgeError(502, "sandbox_request_failed");
    }
  }

  private async execOk(
    argv: readonly string[],
    env?: Readonly<Record<string, string>>,
    options: { readonly timeoutMs?: number; readonly maxOutputBytes?: number } = {},
  ): Promise<CommandResult> {
    const result = await this.exec(argv, env, options);
    if (result.exitCode !== 0) throw new BridgeError(502, "sandbox_request_failed");
    return result;
  }

  private async recordActivity(source: string): Promise<void> {
    try {
      await this.exec(
        [
          "curl",
          "-fsS",
          "--max-time",
          "5",
          "-X",
          "POST",
          "-H",
          "Content-Type: application/json",
          "-d",
          JSON.stringify({ source }),
          "http://127.0.0.1:8910/activity",
        ],
        undefined,
        { timeoutMs: 7000 },
      );
    } catch {
      // Activity recording is best-effort.
    }
  }

  private async handle(request: Request): Promise<Response> {
    if (!this.authorized(request)) return jsonError(401, "unauthorized");
    try {
      return await this.route(request);
    } catch (error) {
      if (error instanceof BridgeError) return jsonError(error.status, error.code);
      return jsonError(500, "internal_error");
    }
  }

  private async route(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname;
    const method = request.method.toUpperCase();

    if (method === "GET" && path === "/health") {
      const result = await this.execOk(
        ["curl", "-fsS", "--max-time", "5", "http://127.0.0.1:8910/health"],
        undefined,
        { timeoutMs: 7000 },
      );
      return this.jsonFromStdout(result.stdout);
    }

    if (method === "POST" && path === "/activity") {
      const body = await this.readJsonObject(request);
      const sourceRaw = body["source"];
      const source =
        typeof sourceRaw === "string" && sourceRaw.trim().length > 0 && sourceRaw.length <= 128
          ? sourceRaw.trim()
          : "bridge";
      const result = await this.execOk(
        [
          "curl",
          "-fsS",
          "--max-time",
          "5",
          "-X",
          "POST",
          "-H",
          "Content-Type: application/json",
          "-d",
          JSON.stringify({ source }),
          "http://127.0.0.1:8910/activity",
        ],
        undefined,
        { timeoutMs: 7000 },
      );
      return this.jsonFromStdout(result.stdout);
    }

    if (method === "POST" && path === "/egress/check") {
      const body = await this.readJsonObject(request);
      const result = await this.execOk(
        [
          "curl",
          "-fsS",
          "--max-time",
          "5",
          "-X",
          "POST",
          "-H",
          "Content-Type: application/json",
          "-d",
          JSON.stringify(body),
          "http://127.0.0.1:8910/egress/check",
        ],
        undefined,
        { timeoutMs: 7000 },
      );
      return this.jsonFromStdout(result.stdout);
    }

    if (method === "POST" && path === "/shutdown") {
      const result = await this.execOk(
        ["curl", "-fsS", "--max-time", "5", "-X", "POST", "http://127.0.0.1:8910/shutdown"],
        undefined,
        { timeoutMs: 7000 },
      );
      const parsed = this.parseRecord(result.stdout);
      if (parsed === null) throw new BridgeError(502, "sandbox_request_failed");
      return Response.json(parsed, { status: 202, headers: { "Cache-Control": "no-store" } });
    }

    if (method === "POST" && path === "/browser/open") {
      return this.openUrl(request);
    }
    if (method === "POST" && path === "/browser/snapshot") {
      return this.snapshot(request);
    }
    if (method === "POST" && path === "/browser/screenshot") {
      return this.screenshot();
    }
    if (method === "POST" && path === "/browser/act") {
      return this.act(request);
    }

    return jsonError(404, "not_found");
  }

  private jsonFromStdout(stdout: Uint8Array): Response {
    const parsed = this.parseRecord(stdout);
    if (parsed === null) throw new BridgeError(502, "sandbox_request_failed");
    return Response.json(parsed, { headers: { "Cache-Control": "no-store" } });
  }

  private parseRecord(stdout: Uint8Array): Record<string, unknown> | null {
    let parsed: unknown;
    try {
      parsed = JSON.parse(decode(stdout));
    } catch {
      return null;
    }
    return isRecord(parsed) ? parsed : null;
  }

  private async openUrl(request: Request): Promise<Response> {
    const body = await this.readJsonObject(request);
    const rawUrl = body["url"];
    if (
      typeof rawUrl !== "string" ||
      rawUrl.length === 0 ||
      rawUrl.length > 2048 ||
      hasControl(rawUrl)
    ) {
      throw new BridgeError(400, "invalid_request");
    }
    const search = await this.exec(
      ["xdotool", "search", "--onlyvisible", "--class", "chromium"],
      DISPLAY_ENV,
      { timeoutMs: 5000 },
    );
    if (search.exitCode !== 0) throw new BridgeError(502, "browser_window_not_found");
    const firstId = decode(search.stdout)
      .split("\n")
      .map((line) => line.trim())
      .find((line) => line.length > 0);
    if (firstId === undefined || !/^\d+$/.test(firstId)) {
      throw new BridgeError(502, "browser_window_not_found");
    }
    await this.execOk(["xdotool", "windowactivate", "--sync", firstId], DISPLAY_ENV, {
      timeoutMs: 5000,
    });
    await this.execOk(["xdotool", "key", "--clearmodifiers", "ctrl+l"], DISPLAY_ENV, {
      timeoutMs: 5000,
    });
    await this.execOk(["xdotool", "key", "--clearmodifiers", "BackSpace"], DISPLAY_ENV, {
      timeoutMs: 5000,
    });
    await this.execOk(
      ["xdotool", "type", "--delay", String(TYPE_DELAY_MS), "--clearmodifiers", "--", rawUrl],
      DISPLAY_ENV,
      { timeoutMs: typingTimeoutMs(rawUrl.length) },
    );
    await this.execOk(["xdotool", "key", "--clearmodifiers", "Return"], DISPLAY_ENV, {
      timeoutMs: 5000,
    });
    await this.recordActivity("browser_open");
    return Response.json({ ok: true, url: rawUrl }, { headers: { "Cache-Control": "no-store" } });
  }

  private async snapshot(request: Request): Promise<Response> {
    const body = await this.readJsonObject(request);
    const maxNodes = parseIntInRange(body["maxNodes"], 200, 1, 500);
    const maxDepth = parseIntInRange(body["maxDepth"], 20, 1, 30);
    if (maxNodes === null || maxDepth === null) throw new BridgeError(400, "invalid_request");
    const rawInclude = body["includeScreenshot"];
    if (rawInclude !== undefined && typeof rawInclude !== "boolean") {
      throw new BridgeError(400, "invalid_request");
    }
    const includeScreenshot = rawInclude === true;
    const result = await this.execOk(
      [
        "python3",
        "/opt/taps-sandbox/bench/atspi-dump.py",
        "--app",
        "chromium",
        "--max-nodes",
        String(maxNodes),
        "--max-depth",
        String(maxDepth),
      ],
      SNAPSHOT_ENV,
      { timeoutMs: 20_000, maxOutputBytes: 4 * 1024 * 1024 },
    );
    const parsed = this.parseRecord(result.stdout);
    if (parsed === null || !Array.isArray(parsed["nodes"])) {
      throw new BridgeError(502, "sandbox_request_failed");
    }
    const summary = buildSummary(parsed["nodes"]);
    let screenshot: ScreenshotMetadata | null = null;
    if (includeScreenshot) {
      await this.execOk(["scrot", "-o", "/tmp/taps-snapshot.png"], DISPLAY_ENV, {
        timeoutMs: 10_000,
      });
      const metaResult = await this.execOk(["python3", "-c", PY_SNAPSHOT_META, "/tmp/taps-snapshot.png"], undefined, {
        timeoutMs: 5000,
      });
      const meta = this.parseRecord(metaResult.stdout);
      const width = meta?.["width"];
      const height = meta?.["height"];
      const sizeBytes = meta?.["sizeBytes"];
      if (
        typeof width !== "number" ||
        typeof height !== "number" ||
        typeof sizeBytes !== "number"
      ) {
        throw new BridgeError(502, "sandbox_request_failed");
      }
      screenshot = { mimeType: "image/png", width, height, sizeBytes };
    }
    await this.recordActivity("browser_snapshot");
    return Response.json(
      { snapshot: parsed, summary, screenshot },
      { headers: { "Cache-Control": "no-store" } },
    );
  }

  private async screenshot(): Promise<Response> {
    await this.execOk(["scrot", "-o", "/tmp/taps-screenshot.png"], DISPLAY_ENV, {
      timeoutMs: 10_000,
    });
    const result = await this.execOk(
      ["python3", "-c", PY_READ_PNG, "/tmp/taps-screenshot.png"],
      undefined,
      { timeoutMs: 10_000, maxOutputBytes: 16 * 1024 * 1024 },
    );
    const dimensions = pngDimensions(result.stdout);
    const headers: Record<string, string> = {
      "Content-Type": "image/png",
      "Cache-Control": "no-store",
    };
    if (dimensions !== null) {
      headers["X-Taps-Image-Width"] = String(dimensions.width);
      headers["X-Taps-Image-Height"] = String(dimensions.height);
    }
    await this.recordActivity("browser_screenshot");
    return new Response(result.stdout, { status: 200, headers });
  }

  private async act(request: Request): Promise<Response> {
    const body = await this.readJsonObject(request);
    const actionRaw = body["action"];
    const action = ACTIONS.find((candidate) => candidate === actionRaw);
    if (action === undefined) throw new BridgeError(400, "invalid_request");

    const rawX = body["x"];
    const rawY = body["y"];
    let x: number | undefined;
    let y: number | undefined;
    if (rawX !== undefined) {
      if (typeof rawX !== "number" || !Number.isInteger(rawX) || rawX < 0 || rawX > 4096) {
        throw new BridgeError(400, "invalid_request");
      }
      x = rawX;
    }
    if (rawY !== undefined) {
      if (typeof rawY !== "number" || !Number.isInteger(rawY) || rawY < 0 || rawY > 4096) {
        throw new BridgeError(400, "invalid_request");
      }
      y = rawY;
    }

    if (action === "click" || action === "double_click" || action === "right_click") {
      if (x === undefined || y === undefined) throw new BridgeError(400, "invalid_request");
      const clickArgs =
        action === "click"
          ? ["click", "1"]
          : action === "double_click"
            ? ["click", "--repeat", "2", "1"]
            : ["click", "3"];
      await this.execOk(
        ["xdotool", "mousemove", "--sync", String(x), String(y), ...clickArgs],
        DISPLAY_ENV,
        { timeoutMs: 5000 },
      );
    } else if (action === "type") {
      const text = body["text"];
      if (typeof text !== "string" || text.length < 1 || text.length > 1000 || text.includes("\0")) {
        throw new BridgeError(400, "invalid_request");
      }
      await this.execOk(
        ["xdotool", "type", "--delay", String(TYPE_DELAY_MS), "--clearmodifiers", "--", text],
        DISPLAY_ENV,
        { timeoutMs: typingTimeoutMs(text.length) },
      );
    } else if (action === "key") {
      const key = body["key"];
      if (typeof key !== "string" || !KEY_PATTERN.test(key)) throw new BridgeError(400, "invalid_request");
      await this.execOk(["xdotool", "key", "--clearmodifiers", "--", key], DISPLAY_ENV, {
        timeoutMs: 5000,
      });
    } else {
      const direction = DIRECTIONS.find((candidate) => candidate === body["direction"]);
      if (direction === undefined) throw new BridgeError(400, "invalid_request");
      const rawAmount = body["amount"];
      let amount = 1;
      if (rawAmount !== undefined) {
        if (
          typeof rawAmount !== "number" ||
          !Number.isInteger(rawAmount) ||
          rawAmount < 1 ||
          rawAmount > 20
        ) {
          throw new BridgeError(400, "invalid_request");
        }
        amount = rawAmount;
      }
      const button = direction === "up" ? "4" : direction === "down" ? "5" : direction === "left" ? "6" : "7";
      if (x !== undefined && y !== undefined) {
        await this.execOk(["xdotool", "mousemove", "--sync", String(x), String(y)], DISPLAY_ENV, {
          timeoutMs: 5000,
        });
      }
      await this.execOk(["xdotool", "click", "--repeat", String(amount), button], DISPLAY_ENV, {
        timeoutMs: 5000,
      });
    }
    await this.recordActivity("browser_act");
    return Response.json({ ok: true, action }, { headers: { "Cache-Control": "no-store" } });
  }
}
