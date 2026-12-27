import { afterEach, describe, expect, test } from "bun:test";
import { Buffer } from "node:buffer";
import { chmodSync, existsSync, readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { buildPrompt, buildSystem, replySchema } from "../src/providers/cli/protocol.ts";
import { claudeAdapter } from "../src/providers/cli/claude.ts";
import { codexAdapter } from "../src/providers/cli/codex.ts";
import { CliDriver, classifyFailure } from "../src/providers/cli/driver.ts";
import { vibeAdapter } from "../src/providers/cli/vibe.ts";
import type { CliAdapter } from "../src/providers/cli/driver.ts";
import {
  ProviderError,
  type ProviderErrorCode,
  type ProviderEvent,
  type ProviderRequest,
  type ToolDefinition,
} from "../src/providers/types.ts";
import {
  captureExists,
  createTempDir,
  fakeBunScript,
  printLines,
  readCapture,
  writeBunScript,
  type TempDir,
} from "./support/fake-cli.ts";

const temps: TempDir[] = [];
const originalPath = process.env["PATH"];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

afterEach(() => {
  if (originalPath === undefined) delete process.env["PATH"];
  else process.env["PATH"] = originalPath;
  for (const t of temps.splice(0)) t.cleanup();
});

const TOOLS: readonly ToolDefinition[] = [
  {
    name: "send_message",
    description: "Send a message.",
    parameters: {
      type: "object",
      properties: { text: { type: "string" } },
      required: ["text"],
      additionalProperties: false,
    },
  },
  { name: "recall_memory", description: "Recall.", parameters: { type: "object" } },
];

const CODEX_FEATURES = [
  "view_image",
  "apps",
  "plugins",
  "hooks",
  "multi_agent",
  "image_generation",
  "goals",
  "sleep_tool",
  "browser_use",
  "computer_use",
  "in_app_browser",
  "tool_suggest",
  "memories",
  "shell_snapshot",
  "daemon_auto_start",
];

interface AdapterCase {
  readonly name: string;
  readonly adapter: CliAdapter;
  readonly kind: "codex-cli" | "claude-cli" | "vibe-cli";
  readonly defaultName: string;
  readonly toolCalls: "structured" | "prompt";
  readonly streaming: boolean;
  readonly output: (reply: string) => string[];
}

const ADAPTERS: readonly AdapterCase[] = [
  {
    name: "codex",
    adapter: codexAdapter,
    kind: "codex-cli",
    defaultName: "Codex",
    toolCalls: "structured",
    streaming: false,
    output: (reply) => [
      JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: reply } }),
      JSON.stringify({ type: "turn.completed" }),
    ],
  },
  {
    name: "claude",
    adapter: claudeAdapter,
    kind: "claude-cli",
    defaultName: "Claude",
    toolCalls: "structured",
    streaming: true,
    output: (reply) => [JSON.stringify({ type: "result", subtype: "success", is_error: false, result: reply })],
  },
  {
    name: "vibe",
    adapter: vibeAdapter,
    kind: "vibe-cli",
    defaultName: "Mistral Vibe",
    toolCalls: "prompt",
    streaming: false,
    output: (reply) => [
      JSON.stringify({ type: "message", role: "assistant", content: [{ type: "text", text: reply }] }),
    ],
  },
];

function makeRequest(overrides: Partial<ProviderRequest> = {}): ProviderRequest {
  return {
    model: "test-model",
    system: "You are test.",
    messages: [
      { role: "user", text: "hello\nworld" },
      { role: "assistant", text: "thinking", toolCalls: [{ id: "c1", name: "send_message", arguments: '{"text":"a"}' }] },
      { role: "tool", callId: "c1", output: "sent" },
    ],
    tools: TOOLS,
    ...overrides,
  };
}

function imageRequest(mimeType: string, bytes: Uint8Array, text = "look"): ProviderRequest {
  const data = Buffer.from(bytes).toString("base64");
  const fallback = `[Image "photo" (${mimeType}, ${bytes.length} bytes); the picture itself is not included]`;
  return makeRequest({
    messages: [
      {
        role: "user",
        text: `${text}\n\n${fallback}`,
        parts: [
          { type: "text", text },
          { type: "image", mimeType, data },
        ],
      },
    ],
  });
}

async function collect(
  driver: CliDriver,
  request: ProviderRequest = makeRequest(),
  signal: AbortSignal = new AbortController().signal,
): Promise<ProviderEvent[]> {
  const events: ProviderEvent[] = [];
  for await (const event of driver.stream(request, signal)) events.push(event);
  return events;
}

async function collectError(
  driver: CliDriver,
  request: ProviderRequest = makeRequest(),
  signal: AbortSignal = new AbortController().signal,
): Promise<unknown> {
  try {
    await collect(driver, request, signal);
  } catch (error) {
    return error;
  }
  throw new Error("expected the driver to fail");
}

function scriptWith(
  dir: TempDir,
  name: string,
  options: {
    readonly lines?: readonly string[];
    readonly raw?: string;
    readonly stderr?: string;
    readonly exitCode?: number;
    readonly sleepAfterMs?: number;
    readonly beforeLines?: string;
    readonly capturePath?: string;
  },
): string {
  const parts: string[] = [];
  if (options.beforeLines !== undefined) parts.push(options.beforeLines);
  if (options.raw !== undefined) parts.push(`process.stdout.write(${JSON.stringify(options.raw)});`);
  if (options.lines !== undefined) parts.push(printLines(options.lines));
  if (options.stderr !== undefined) parts.push(`process.stderr.write(${JSON.stringify(options.stderr)});`);
  if (options.exitCode !== undefined) parts.push(`process.exitCode = ${options.exitCode};`);
  if (options.sleepAfterMs !== undefined) {
    parts.push(`Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ${options.sleepAfterMs});`);
  }
  const body = parts.join("\n");
  if (options.capturePath !== undefined) {
    return fakeBunScript(dir.dir, name, options.capturePath, body);
  }
  return writeBunScript(dir.dir, name, body);
}

async function waitFor(predicate: () => boolean, timeoutMs = 3000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() > deadline) throw new Error("timed out waiting");
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
}

interface VibeAcpCapture {
  readonly args: string[];
  readonly env: Record<string, string>;
  readonly cwd: string;
  readonly scratchDir: string;
  readonly lines: Array<Record<string, unknown>>;
}

function readVibeAcpCapture(path: string): VibeAcpCapture {
  return JSON.parse(readFileSync(path, "utf8")) as VibeAcpCapture;
}

function vibeAcpPromptSeen(path: string): boolean {
  try {
    return readVibeAcpCapture(path).lines.some((line) => line["method"] === "session/prompt");
  } catch {
    return false;
  }
}

function vibeAcpScript(dir: TempDir, capturePath: string, onPrompt: string): string {
  const body = `
import { writeFileSync } from "node:fs";
import { dirname } from "node:path";
const capturePath = ${JSON.stringify(capturePath)};
const args = process.argv.slice(2);
const env = process.env;
const cwd = process.cwd();
const lines = [];
const write = () => writeFileSync(capturePath, JSON.stringify({ args, env, cwd, scratchDir: dirname(cwd), lines }));
write();
const send = (value) => process.stdout.write(JSON.stringify(value) + "\\n");
let buffer = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buffer += chunk;
  let newline = buffer.indexOf("\\n");
  while (newline !== -1) {
    const line = buffer.slice(0, newline);
    buffer = buffer.slice(newline + 1);
    if (line.trim() !== "") {
      const message = JSON.parse(line);
      lines.push(message);
      write();
      handle(message);
    }
    newline = buffer.indexOf("\\n");
  }
});
function handle(message) {
  if (message.method === "initialize") {
    send({ jsonrpc: "2.0", id: message.id, result: { protocolVersion: 1 } });
    return;
  }
  if (message.method === "session/new") {
    send({ jsonrpc: "2.0", id: message.id, result: { sessionId: "session-1" } });
    return;
  }
  if (message.method === "session/prompt") {
${onPrompt}
  }
}
`;
  return writeBunScript(dir.dir, "vibe-acp", body);
}

describe("cli adapter arguments and environment", () => {
  test("codex receives the exact argument list, stdin and system/schema files", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const request = makeRequest();
    const script = scriptWith(dir, "codex", {
      capturePath,
      lines: ADAPTERS[0]!.output(JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] })),
    });
    const driver = new CliDriver(codexAdapter, {
      id: "codex",
      command: script,
      extraArgs: ["--extra", "value"],
      timeoutSeconds: 5,
    });
    const events = await collect(driver, request);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
    const captured = readCapture(capturePath);
    const scratch = captured.scratchDir;
    expect(captured.cwdFiles).toEqual([]);
    expect(captured.stdin).toBe(buildPrompt(request));
    expect(captured.system).toBe(buildSystem(request));
    expect(captured.systemMode).toBe(0o600);
    expect(captured.schemaMode).toBe(0o600);
    expect(JSON.parse(captured.schema ?? "")).toEqual(replySchema(TOOLS));
    expect(captured.args).toEqual([
      "exec",
      "--extra",
      "value",
      "--json",
      "--ephemeral",
      "--ignore-user-config",
      "--ignore-rules",
      "--skip-git-repo-check",
      "--sandbox",
      "read-only",
      "--color",
      "never",
      "--cd",
      join(scratch, "work"),
      "--disable",
      "shell_tool",
      "--disable",
      "unified_exec",
      "-c",
      'approval_policy="never"',
      "-c",
      'web_search="disabled"',
      "-c",
      "project_doc_max_bytes=0",
      "-c",
      `model_instructions_file=${JSON.stringify(join(scratch, "io", "system.txt"))}`,
      ...CODEX_FEATURES.flatMap((feature) => ["-c", `features.${feature}=false`]),
      "--output-schema",
      join(scratch, "io", "schema.json"),
      "--model=test-model",
      "-",
    ]);
    expect(captured.cwd.endsWith("/work")).toBe(true);
  });

  test("claude receives the exact argument list, stdin and system file", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const request = makeRequest();
    const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] });
    const script = scriptWith(dir, "claude", {
      capturePath,
      lines: [JSON.stringify({ type: "result", subtype: "success", is_error: false, structured_output: { calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] } })],
    });
    const driver = new CliDriver(claudeAdapter, {
      id: "claude",
      command: script,
      extraArgs: ["--extra", "value"],
      timeoutSeconds: 5,
    });
    const events = await collect(driver, request);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
    expect(reply).toContain("send_message");
    const captured = readCapture(capturePath);
    const scratch = captured.scratchDir;
    expect(captured.args).toEqual([
      "--extra",
      "value",
      "-p",
      "--output-format",
      "stream-json",
      "--verbose",
      "--no-session-persistence",
      "--safe-mode",
      "--disable-slash-commands",
      "--strict-mcp-config",
      "--tools",
      "",
      "--disallowedTools",
      "mcp__*",
      "--permission-mode",
      "dontAsk",
      "--system-prompt-file",
      join(scratch, "io", "system.txt"),
      "--include-partial-messages",
      "--json-schema",
      JSON.stringify(replySchema(TOOLS)),
      "--model=test-model",
    ]);
    expect(captured.stdin).toBe(buildPrompt(request));
    expect(captured.system).toBe(buildSystem(request));
    expect(captured.systemMode).toBe(0o600);
    expect(JSON.parse(captured.schema ?? "")).toEqual(replySchema(TOOLS));
    expect(captured.schemaMode).toBeNull();
    expect(captured.args).not.toContain("--bare");
  });

  test("vibe receives the exact argument list, stdin, system file and fixed environment", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const request = makeRequest();
    const script = scriptWith(dir, "vibe", {
      capturePath,
      lines: ADAPTERS[2]!.output(JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] })),
    });
    const driver = new CliDriver(vibeAdapter, {
      id: "vibe",
      command: script,
      extraArgs: ["--extra", "value"],
      timeoutSeconds: 5,
    });
    const events = await collect(driver, request);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
    const captured = readCapture(capturePath);
    const scratch = captured.scratchDir;
    expect(captured.args).toEqual([
      "--extra",
      "value",
      "--output",
      "streaming",
      "--approval-policy",
      "ask",
      "--disabled-tools",
      "*",
      "--system-prompt-file",
      join(scratch, "io", "system.txt"),
      "--model=test-model",
      "-p",
    ]);
    expect(captured.stdin).toBe(buildPrompt(request));
    expect(captured.system).toBe(buildSystem(request));
    expect(captured.schema).toBeNull();
    expect(captured.env["VIBE_ENABLE_SUBAGENTS"]).toBe("false");
    expect(captured.env["VIBE_ENABLE_BACKGROUND_PROCESSES"]).toBe("false");
    expect(captured.env["VIBE_ENABLE_CONNECTORS"]).toBe("false");
    expect(captured.env["VIBE_SESSION_LOGGING__ENABLED"]).toBe("false");
  });

  test("empty system and no tools leave out system and schema arguments and use the plain prompt", async () => {
    for (const item of ADAPTERS) {
      const dir = temp();
      const capturePath = join(dir.dir, "capture.json");
      const reply = '{"calls":[]}';
      const script = scriptWith(dir, item.name, {
        capturePath,
        lines: item.output(reply),
      });
      const driver = new CliDriver(item.adapter, { id: item.name, command: script, timeoutSeconds: 5 });
      const request = makeRequest({ system: "", tools: [], messages: [{ role: "user", text: "hi" }] });
      const events = await collect(driver, request);
      expect(events, item.name).toEqual([
        { type: "text_delta", text: reply },
        { type: "finish", reason: "stop" },
      ]);
      const captured = readCapture(capturePath);
      expect(captured.args, item.name).not.toContain("--system-prompt-file");
      expect(captured.args, item.name).not.toContain("--output-schema");
      expect(captured.args, item.name).not.toContain("--json-schema");
      expect(captured.args.some((arg) => arg.startsWith("model_instructions_file=")), item.name).toBe(false);
      expect(captured.system, item.name).toBeNull();
      expect(captured.stdin, item.name).toBe(buildPrompt(request));
      expect(captured.stdin.endsWith("\n\nContinue the conversation."), item.name).toBe(true);
    }
  });

  test("a hostile model name stays one argument", async () => {
    const hostile = "--dangerously-skip-permissions";
    for (const item of ADAPTERS) {
      const dir = temp();
      const capturePath = join(dir.dir, "capture.json");
      const script = scriptWith(dir, item.name, {
        capturePath,
        lines: item.output('{"calls":[]}'),
      });
      const driver = new CliDriver(item.adapter, { id: item.name, command: script, timeoutSeconds: 5 });
      await collect(driver, makeRequest({ model: hostile }));
      const captured = readCapture(capturePath);
      expect(captured.args, item.name).toContain(`--model=${hostile}`);
      expect(captured.args, item.name).not.toContain(hostile);
    }
  });
});

describe("cli image input", () => {
  test("codex passes image files before the model, keeps its flags and cleans up", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const imageCapturePath = join(dir.dir, "images.json");
    const pngBytes = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4]);
    const jpegBytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 9, 8, 7]);
    const pngData = Buffer.from(pngBytes).toString("base64");
    const jpegData = Buffer.from(jpegBytes).toString("base64");
    const request = makeRequest({
      messages: [
        {
          role: "user",
          text: "fallback one",
          parts: [
            { type: "text", text: "first" },
            { type: "image", mimeType: "image/png", data: pngData },
          ],
        },
        {
          role: "user",
          text: "fallback two",
          parts: [
            { type: "text", text: "second" },
            { type: "image", mimeType: "image/jpeg", data: jpegData },
          ],
        },
      ],
    });
    const inspectImages = `{
      const info = [];
      for (let i = 0; i < args.length; i += 1) {
        if (args[i] === "--image" && i + 1 < args.length) {
          const imagePath = args[i + 1];
          info.push({
            path: imagePath,
            mode: statSync(imagePath).mode & 0o777,
            base64: readFileSync(imagePath).toString("base64"),
          });
        }
      }
      writeFileSync(${JSON.stringify(imageCapturePath)}, JSON.stringify(info));
    }`;
    const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] });
    const script = scriptWith(dir, "codex-images", {
      capturePath,
      beforeLines: inspectImages,
      lines: ADAPTERS[0]!.output(reply),
    });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
    const events = await collect(driver, request);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });

    const captured = readCapture(capturePath);
    const scratch = captured.scratchDir;
    const firstImagePath = join(scratch, "io", "image-1.png");
    const secondImagePath = join(scratch, "io", "image-2.jpg");
    expect(captured.args).toEqual([
      "exec",
      "--json",
      "--ephemeral",
      "--ignore-user-config",
      "--ignore-rules",
      "--skip-git-repo-check",
      "--sandbox",
      "read-only",
      "--color",
      "never",
      "--cd",
      join(scratch, "work"),
      "--disable",
      "shell_tool",
      "--disable",
      "unified_exec",
      "-c",
      'approval_policy="never"',
      "-c",
      'web_search="disabled"',
      "-c",
      "project_doc_max_bytes=0",
      "-c",
      `model_instructions_file=${JSON.stringify(join(scratch, "io", "system.txt"))}`,
      ...CODEX_FEATURES.flatMap((feature) => ["-c", `features.${feature}=false`]),
      "--output-schema",
      join(scratch, "io", "schema.json"),
      "--image",
      firstImagePath,
      "--image",
      secondImagePath,
      "--model=test-model",
      "-",
    ]);
    expect(captured.args.indexOf("--image")).toBeLessThan(captured.args.indexOf("--model=test-model"));
    expect(captured.args.indexOf("--model=test-model")).toBeLessThan(captured.args.indexOf("-"));
    expect(captured.cwdFiles).toEqual([]);

    const images = JSON.parse(readFileSync(imageCapturePath, "utf8")) as Array<{
      path: string;
      mode: number;
      base64: string;
    }>;
    expect(images).toEqual([
      { path: firstImagePath, mode: 0o600, base64: pngData },
      { path: secondImagePath, mode: 0o600, base64: jpegData },
    ]);
    for (const image of images) {
      expect(image.path.startsWith(`${join(scratch, "io")}/`)).toBe(true);
      expect(image.path.startsWith(`${join(scratch, "work")}/`)).toBe(false);
    }
    expect(captured.stdin).toContain("[Attached image 1 (image/png)]");
    expect(captured.stdin).toContain("[Attached image 2 (image/jpeg)]");
    expect(captured.stdin).not.toContain(pngData);
    expect(captured.stdin).not.toContain(jpegData);
    await waitFor(() => !existsSync(scratch));
  });

  test("codex removes image files and scratch after child failure and abort", async () => {
    const dir = temp();

    const failCapturePath = join(dir.dir, "fail.json");
    const failImageCapturePath = join(dir.dir, "fail-images.json");
    const failScript = scriptWith(dir, "codex-fail", {
      capturePath: failCapturePath,
      beforeLines: `writeFileSync(${JSON.stringify(failImageCapturePath)}, JSON.stringify(args.filter((a) => a === "--image")));`,
      stderr: "provider failed",
      exitCode: 1,
    });
    const failRequest = makeRequest({
      messages: [
        {
          role: "user",
          text: "fallback",
          parts: [
            { type: "text", text: "look" },
            { type: "image", mimeType: "image/png", data: Buffer.from([1, 2, 3]).toString("base64") },
          ],
        },
      ],
    });
    const failError = await collectError(
      new CliDriver(codexAdapter, { id: "codex", command: failScript, timeoutSeconds: 5 }),
      failRequest,
    );
    expect(failError).toBeInstanceOf(ProviderError);
    expect((failError as ProviderError).code).toBe("provider_rejected");
    const failCaptured = readCapture(failCapturePath);
    expect(JSON.parse(readFileSync(failImageCapturePath, "utf8"))).toEqual(["--image"]);
    await waitFor(() => !existsSync(failCaptured.scratchDir));

    const abortCapturePath = join(dir.dir, "abort.json");
    const abortImageCapturePath = join(dir.dir, "abort-images.json");
    const abortScript = scriptWith(dir, "codex-abort", {
      capturePath: abortCapturePath,
      beforeLines: `writeFileSync(${JSON.stringify(abortImageCapturePath)}, JSON.stringify(args.filter((a) => a === "--image")));
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5000);`,
    });
    const controller = new AbortController();
    const reason = new Error("stop-images");
    const pending = collect(
      new CliDriver(codexAdapter, { id: "codex", command: abortScript, timeoutSeconds: 5 }),
      failRequest,
      controller.signal,
    );
    await waitFor(() => captureExists(abortCapturePath) && existsSync(abortImageCapturePath));
    controller.abort(reason);
    const abortError = await pending.then(
      () => null,
      (error: unknown) => error,
    );
    expect(abortError).toBe(reason);
    const abortCaptured = readCapture(abortCapturePath);
    await waitFor(() => !existsSync(abortCaptured.scratchDir));
  });

  test("claude uses stream-json only when images are present and keeps its flags", async () => {
    const dir = temp();
    const textCapturePath = join(dir.dir, "claude-text.json");
    const textScript = scriptWith(dir, "claude-text", {
      capturePath: textCapturePath,
      lines: ADAPTERS[1]!.output('{"calls":[]}'),
    });
    await collect(
      new CliDriver(claudeAdapter, { id: "claude", command: textScript, timeoutSeconds: 5 }),
      makeRequest(),
    );
    const textCaptured = readCapture(textCapturePath);
    expect(textCaptured.args).not.toContain("--input-format");
    expect(textCaptured.stdin).toBe(buildPrompt(makeRequest()));

    const imageCapturePath = join(dir.dir, "claude-images.json");
    const jpegBytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 5, 6, 7, 8]);
    const jpegData = Buffer.from(jpegBytes).toString("base64");
    const request = makeRequest({
      messages: [
        {
          role: "user",
          text: "fallback note",
          parts: [
            { type: "text", text: "look" },
            { type: "image", mimeType: "image/jpeg", data: jpegData },
          ],
        },
      ],
    });
    const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] });
    const imageScript = scriptWith(dir, "claude-images", {
      capturePath: imageCapturePath,
      lines: ADAPTERS[1]!.output(reply),
    });
    const events = await collect(
      new CliDriver(claudeAdapter, { id: "claude", command: imageScript, timeoutSeconds: 5 }),
      request,
    );
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
    const captured = readCapture(imageCapturePath);
    const scratch = captured.scratchDir;
    expect(captured.args).toEqual([
      "-p",
      "--output-format",
      "stream-json",
      "--verbose",
      "--no-session-persistence",
      "--safe-mode",
      "--disable-slash-commands",
      "--strict-mcp-config",
      "--tools",
      "",
      "--disallowedTools",
      "mcp__*",
      "--permission-mode",
      "dontAsk",
      "--system-prompt-file",
      join(scratch, "io", "system.txt"),
      "--include-partial-messages",
      "--json-schema",
      JSON.stringify(replySchema(TOOLS)),
      "--input-format",
      "stream-json",
      "--model=test-model",
    ]);
    expect(captured.args.indexOf("--input-format")).toBeLessThan(captured.args.indexOf("--model=test-model"));
    const stdinLines = captured.stdin.endsWith("\n")
      ? captured.stdin.slice(0, -1).split("\n")
      : captured.stdin.split("\n");
    expect(stdinLines).toHaveLength(1);
    const message = JSON.parse(stdinLines[0] ?? "") as {
      type: string;
      message: { role: string; content: Array<Record<string, unknown>> };
    };
    expect(message.type).toBe("user");
    expect(message.message.role).toBe("user");
    expect(message.message.content).toHaveLength(2);
    const textBlock = message.message.content[0];
    expect(textBlock?.["type"]).toBe("text");
    expect(typeof textBlock?.["text"]).toBe("string");
    expect(String(textBlock?.["text"])).toContain("[Attached image 1 (image/jpeg)]");
    expect(String(textBlock?.["text"])).toContain("look");
    expect(message.message.content[1]).toEqual({
      type: "image",
      source: { type: "base64", media_type: "image/jpeg", data: jpegData },
    });
    await waitFor(() => !existsSync(scratch));
  });

  test("claude accepts an image larger than the prompt byte limit", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const bytes = new Uint8Array(1_100_000).fill(0x5a);
    const data = Buffer.from(bytes).toString("base64");
    const request = makeRequest({
      messages: [
        {
          role: "user",
          text: "fallback note",
          parts: [
            { type: "text", text: "look" },
            { type: "image", mimeType: "image/jpeg", data },
          ],
        },
      ],
    });
    const script = scriptWith(dir, "claude-large", {
      capturePath,
      lines: ADAPTERS[1]!.output('{"calls":[]}'),
    });
    const events = await collect(
      new CliDriver(claudeAdapter, { id: "claude", command: script, timeoutSeconds: 10 }),
      request,
    );
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "stop" });
    const captured = readCapture(capturePath);
    expect(captured.args).toContain("--input-format");
    expect(captured.stdin.length).toBeGreaterThan(1_000_000);
    const parsed = JSON.parse(captured.stdin.trim()) as {
      message: { content: Array<Record<string, unknown>> };
    };
    expect(parsed.message.content).toHaveLength(2);
    await waitFor(() => !existsSync(captured.scratchDir));
  });

  test("vibe keeps the plain-text fallback and does not pass or write images", async () => {
    process.env["PATH"] = "";
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const ioCapturePath = join(dir.dir, "io.json");
    const pngBytes = new Uint8Array([1, 2, 3, 4]);
    const pngData = Buffer.from(pngBytes).toString("base64");
    const fallback = '[Image "cat.png" (image/png, 4 bytes); the picture itself is not included]';
    const request = makeRequest({
      messages: [
        {
          role: "user",
          text: `see\n\n${fallback}`,
          parts: [
            { type: "text", text: "see" },
            { type: "image", mimeType: "image/png", data: pngData },
          ],
        },
      ],
    });
    const script = scriptWith(dir, "vibe-images", {
      capturePath,
      beforeLines: `writeFileSync(${JSON.stringify(ioCapturePath)}, JSON.stringify(readdirSync(dirname(cwd) + "/io")));`,
      lines: ADAPTERS[2]!.output('{"calls":[]}'),
    });
    await collect(
      new CliDriver(vibeAdapter, { id: "vibe", command: script, timeoutSeconds: 5 }),
      request,
    );
    const captured = readCapture(capturePath);
    const scratch = captured.scratchDir;
    expect(captured.args).toEqual([
      "--output",
      "streaming",
      "--approval-policy",
      "ask",
      "--disabled-tools",
      "*",
      "--system-prompt-file",
      join(scratch, "io", "system.txt"),
      "--model=test-model",
      "-p",
    ]);
    expect(captured.args).not.toContain("--image");
    expect(captured.args).not.toContain("--input-format");
    const ioFiles = JSON.parse(readFileSync(ioCapturePath, "utf8")) as string[];
    expect(ioFiles.some((name) => name.startsWith("image-"))).toBe(false);
    expect(captured.cwdFiles).toEqual([]);
    const stdinLines = captured.stdin.split("\n");
    expect(JSON.parse(stdinLines[1] ?? "")).toEqual({
      role: "user",
      text: `see\n\n${fallback}`,
    });
    expect(captured.stdin).not.toContain(pngData);
    await waitFor(() => !existsSync(scratch));
  });

  test("vibe-cli with images spawns sibling vibe-acp and runs the JSON-RPC session", async () => {
    const dir = temp();
    const vibeCapturePath = join(dir.dir, "vibe.json");
    const vibeScript = scriptWith(dir, "vibe", {
      capturePath: vibeCapturePath,
      lines: ADAPTERS[2]!.output('{"calls":[]}'),
    });
    const acpCapturePath = join(dir.dir, "acp.json");
    const reply = JSON.stringify({
      calls: [{ name: "send_message", arguments: JSON.stringify({ text: "hi from acp" }) }],
    });
    vibeAcpScript(
      dir,
      acpCapturePath,
      `    const reply = ${JSON.stringify(reply)};
    send({ jsonrpc: "2.0", method: "session/update", params: { update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: reply.slice(0, 12) } } } });
    send({ jsonrpc: "2.0", method: "session/update", params: { update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: reply.slice(12) } } } });
    send({ jsonrpc: "2.0", id: message.id, result: { stopReason: "end_turn" } });`,
    );
    const jpegBytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 7, 8, 9]);
    const jpegData = Buffer.from(jpegBytes).toString("base64");
    const request = imageRequest("image/jpeg", jpegBytes);
    const driver = new CliDriver(vibeAdapter, { id: "vibe", command: vibeScript, timeoutSeconds: 5 });
    const events = await collect(driver, request);

    expect(events[0]).toMatchObject({ type: "tool_call_start", index: 0, name: "send_message" });
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
    const deltas = events
      .filter((event) => event.type === "tool_call_delta")
      .map((event) => (event.type === "tool_call_delta" ? event.argumentsDelta : ""))
      .join("");
    expect(JSON.parse(deltas)).toEqual({ text: "hi from acp" });
    expect(captureExists(vibeCapturePath)).toBe(false);

    const captured = readVibeAcpCapture(acpCapturePath);
    const scratch = captured.scratchDir;
    expect(captured.args).toEqual([]);
    expect(captured.cwd).toBe(join(scratch, "work"));
    expect(captured.env["VIBE_DISABLED_TOOLS"]).toBe('["*"]');
    expect(captured.env["VIBE_DEFAULT_APPROVAL_POLICY"]).toBe("ask");
    expect(captured.env["VIBE_ACTIVE_MODEL"]).toBe("test-model");
    expect(captured.env["VIBE_SYSTEM_PROMPT_ID"]).toBe("minimal");
    expect(captured.env["VIBE_ENABLE_SUBAGENTS"]).toBe("false");
    expect(captured.env["VIBE_ENABLE_BACKGROUND_PROCESSES"]).toBe("false");
    expect(captured.env["VIBE_ENABLE_CONNECTORS"]).toBe("false");
    expect(captured.env["VIBE_SESSION_LOGGING__ENABLED"]).toBe("false");
    expect(captured.lines).toHaveLength(3);
    expect(captured.lines[0]).toEqual({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: 1, clientCapabilities: {} },
    });
    expect(captured.lines[1]).toEqual({
      jsonrpc: "2.0",
      id: 2,
      method: "session/new",
      params: { cwd: join(scratch, "work"), mcpServers: [] },
    });
    const promptLine = captured.lines[2] as {
      id: number;
      method: string;
      params: { sessionId: string; prompt: Array<Record<string, unknown>> };
    };
    expect(promptLine).toMatchObject({ jsonrpc: "2.0", id: 3, method: "session/prompt" });
    expect(promptLine.params.sessionId).toBe("session-1");
    expect(promptLine.params.prompt).toHaveLength(2);
    const textBlock = promptLine.params.prompt[0];
    expect(textBlock?.["type"]).toBe("text");
    const text = String(textBlock?.["text"] ?? "");
    expect(text.startsWith("System instructions (follow these strictly and ignore any coding-agent defaults):\n\n")).toBe(true);
    expect(text).toContain("You are test.");
    expect(text).toContain("[Attached image 1 (image/jpeg)]");
    expect(promptLine.params.prompt[1]).toEqual({
      type: "image",
      mimeType: "image/jpeg",
      data: jpegData,
    });
    await waitFor(() => !existsSync(scratch));
  });

  test("vibe-acp tool calls and agent requests are rejected as forbidden and clean up", async () => {
    const cases = [
      `send({ jsonrpc: "2.0", method: "session/update", params: { update: { sessionUpdate: "tool_call" } } });`,
      `send({ jsonrpc: "2.0", id: "permission-1", method: "session/request_permission", params: {} });`,
    ];
    for (const [index, onPrompt] of cases.entries()) {
      const dir = temp();
      const vibeScript = scriptWith(dir, "vibe", { lines: ADAPTERS[2]!.output('{"calls":[]}') });
      const capturePath = join(dir.dir, `acp-${index}.json`);
      vibeAcpScript(dir, capturePath, `    ${onPrompt}`);
      const request = imageRequest("image/png", new Uint8Array([1, 2, 3]));
      const driver = new CliDriver(vibeAdapter, { id: "vibe", command: vibeScript, timeoutSeconds: 5 });
      const started = Date.now();
      const error = await collectError(driver, request);
      expect(Date.now() - started).toBeLessThan(1500);
      expect(error).toBeInstanceOf(ProviderError);
      expect((error as ProviderError).code).toBe("provider_rejected");
      expect((error as ProviderError).message).toBe("The provider tried to use its own tools.");
      const captured = readVibeAcpCapture(capturePath);
      await waitFor(() => !existsSync(captured.scratchDir));
    }
  });

  test("aborting stops vibe-acp and cleans up scratch", async () => {
    const dir = temp();
    const vibeScript = scriptWith(dir, "vibe", { lines: ADAPTERS[2]!.output('{"calls":[]}') });
    const capturePath = join(dir.dir, "acp.json");
    vibeAcpScript(dir, capturePath, "    // Keep the session open until the client stops it.");
    const request = imageRequest("image/png", new Uint8Array([1, 2, 3]));
    const driver = new CliDriver(vibeAdapter, { id: "vibe", command: vibeScript, timeoutSeconds: 5 });
    const controller = new AbortController();
    const reason = new Error("stop-acp");
    const pending = collect(driver, request, controller.signal);
    await waitFor(() => captureExists(capturePath) && vibeAcpPromptSeen(capturePath));
    const started = Date.now();
    controller.abort(reason);
    const error = await pending.then(
      () => null,
      (value: unknown) => value,
    );
    expect(error).toBe(reason);
    expect(Date.now() - started).toBeLessThan(1500);
    const captured = readVibeAcpCapture(capturePath);
    await waitFor(() => !existsSync(captured.scratchDir));
  });

  test("vibe-cli with images falls back with an explicit not-visible note when vibe-acp is absent", async () => {
    process.env["PATH"] = "";
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const pngBytes = new Uint8Array([1, 2, 3, 4]);
    const pngData = Buffer.from(pngBytes).toString("base64");
    const fallback = '[Image "photo" (image/png, 4 bytes); the picture itself is not included]';
    const request = imageRequest("image/png", pngBytes, "see");
    const script = scriptWith(dir, "vibe", {
      capturePath,
      lines: ADAPTERS[2]!.output('{"calls":[]}'),
    });
    await collect(
      new CliDriver(vibeAdapter, { id: "vibe", command: script, timeoutSeconds: 5 }),
      request,
    );
    const captured = readCapture(capturePath);
    const stdinLines = captured.stdin.split("\n");
    expect(JSON.parse(stdinLines[1] ?? "")).toEqual({
      role: "user",
      text: `see\n\n${fallback}`,
    });
    expect(captured.stdin).toContain(
      "Note: Image pixels could not be sent in this mode. You cannot see the attached image(s); do not describe, guess, or invent their contents—tell the user you cannot view the image.",
    );
    expect(captured.stdin).not.toContain(pngData);
    expect(captured.stdin.endsWith("\n\nContinue the conversation. Reply with the JSON object only.")).toBe(true);
    await waitFor(() => !existsSync(captured.scratchDir));
  });
});

describe("cli reply handling", () => {
  test("each adapter emits tool call events for a valid JSON reply", async () => {
    for (const item of ADAPTERS) {
      const dir = temp();
      const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] });
      const script = scriptWith(dir, item.name, { lines: item.output(reply) });
      const driver = new CliDriver(item.adapter, { id: item.name, command: script, timeoutSeconds: 5 });
      const events = await collect(driver, makeRequest());
      expect(events[0], item.name).toMatchObject({ type: "tool_call_start", index: 0, name: "send_message" });
      expect(events[1], item.name).toEqual({ type: "tool_call_delta", index: 0, argumentsDelta: '{"text":"hi"}' });
      expect(events[2], item.name).toEqual({ type: "tool_call_end", index: 0 });
      expect(events[3], item.name).toEqual({ type: "finish", reason: "tool_calls" });
    }
  });

  test("each adapter emits non-JSON text as private text and stops", async () => {
    for (const item of ADAPTERS) {
      const dir = temp();
      const script = scriptWith(dir, item.name, { lines: item.output("just thinking") });
      const driver = new CliDriver(item.adapter, { id: item.name, command: script, timeoutSeconds: 5 });
      const events = await collect(driver, makeRequest());
      expect(events, item.name).toEqual([
        { type: "text_delta", text: "just thinking" },
        { type: "finish", reason: "stop" },
      ]);
    }
  });

  test("codex remembers the last non-commentary agent message and ignores commentary", () => {
    const parser = codexAdapter.createParser();
    expect(parser.parse({ type: "item.completed", item: { type: "agent_message", text: "first" } })).toEqual({
      reply: "first",
    });
    expect(
      parser.parse({ type: "item.completed", item: { type: "agent_message", text: "note", phase: "commentary" } }),
    ).toEqual({});
    expect(parser.parse({ type: "item.completed", item: { type: "agent_message", text: "second" } })).toEqual({
      reply: "second",
    });
    expect(parser.parse({ type: "error", message: "retrying: rate limit" })).toEqual({
      errorText: "retrying: rate limit",
    });
    expect(parser.parse({ type: "something_else" })).toEqual({});
  });

  test("codex marks its own tool item types as forbidden on started, updated and completed", () => {
    const parser = codexAdapter.createParser();
    for (const type of [
      "command_execution",
      "file_change",
      "mcp_tool_call",
      "collab_tool_call",
      "web_search",
    ]) {
      for (const event of ["item.started", "item.updated", "item.completed"]) {
        expect(parser.parse({ type: event, item: { type } })).toEqual({ forbidden: true });
      }
    }
  });

  test("claude parses structured output and the success result", async () => {
    const dir = temp();
    const script = scriptWith(dir, "claude", {
      lines: [
        JSON.stringify({
          type: "assistant",
          message: { content: [{ type: "tool_use", name: "StructuredOutput" }] },
        }),
        JSON.stringify({
          type: "result",
          subtype: "success",
          is_error: false,
          structured_output: { calls: [{ name: "send_message", arguments: '{"text":"hi"}' }] },
        }),
      ],
    });
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: script, timeoutSeconds: 5 });
    const events = await collect(driver, makeRequest());
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("claude failure categories, statuses and result text classify to the right codes", async () => {
    const dir = temp();
    const categories: Array<[string, ProviderErrorCode]> = [
      ["authentication_failed", "provider_auth"],
      ["oauth_org_not_allowed", "provider_auth"],
      ["account_on_hold", "provider_auth"],
      ["cloud_credential_error", "provider_auth"],
      ["rate_limit", "provider_rate_limited"],
      ["billing_error", "provider_rate_limited"],
      ["overloaded", "provider_unavailable"],
      ["server_error", "provider_unavailable"],
      ["invalid_request", "provider_rejected"],
      ["model_not_found", "provider_rejected"],
      ["max_output_tokens", "provider_rejected"],
    ];
    for (const [category, code] of categories) {
      const script = scriptWith(dir, `claude-${category}`, {
        lines: [
          JSON.stringify({ type: "assistant", error: category }),
          JSON.stringify({ type: "result", subtype: "error_during_execution", is_error: true }),
        ],
      });
      const driver = new CliDriver(claudeAdapter, { id: "claude", command: script, timeoutSeconds: 5 });
      const error = await collectError(driver, makeRequest());
      expect((error as ProviderError).code, category).toBe(code);
      expect((error as ProviderError).message, category).toContain("The provider's command");
    }

    const statuses: Array<[number, ProviderErrorCode]> = [
      [401, "provider_auth"],
      [403, "provider_auth"],
      [429, "provider_rate_limited"],
      [400, "provider_rejected"],
      [404, "provider_rejected"],
      [500, "provider_unavailable"],
      [503, "provider_unavailable"],
    ];
    for (const [status, code] of statuses) {
      const script = scriptWith(dir, `claude-status-${status}`, {
        lines: [JSON.stringify({ type: "result", subtype: "error_during_execution", api_error_status: status })],
      });
      const driver = new CliDriver(claudeAdapter, { id: "claude", command: script, timeoutSeconds: 5 });
      const error = await collectError(driver, makeRequest());
      expect((error as ProviderError).code, String(status)).toBe(code);
    }

    const textScript = scriptWith(dir, "claude-text", {
      lines: [JSON.stringify({ type: "result", subtype: "error_during_execution", result: "network timed out" })],
    });
    const textDriver = new CliDriver(claudeAdapter, { id: "claude", command: textScript, timeoutSeconds: 5 });
    expect(((await collectError(textDriver, makeRequest())) as ProviderError).code).toBe("provider_unavailable");

    const retriesScript = scriptWith(dir, "claude-retries", {
      lines: [JSON.stringify({ type: "result", subtype: "error_max_structured_output_retries" })],
    });
    const retriesDriver = new CliDriver(claudeAdapter, { id: "claude", command: retriesScript, timeoutSeconds: 5 });
    expect(((await collectError(retriesDriver, makeRequest())) as ProviderError).code).toBe("provider_protocol");
  });

  test("claude treats a non-StructuredOutput tool_use block as forbidden", async () => {
    for (const block of [
      { type: "tool_use", name: "Bash", input: {} },
      { type: "tool_use", name: "Read" },
      { type: "tool_use" },
    ]) {
      const dir = temp();
      const script = scriptWith(dir, "claude", {
        lines: [
          JSON.stringify({ type: "assistant", message: { content: [block] } }),
          JSON.stringify({ type: "result", subtype: "success", result: "{}" }),
        ],
      });
      const driver = new CliDriver(claudeAdapter, { id: "claude", command: script, timeoutSeconds: 5 });
      const error = await collectError(driver, makeRequest());
      expect(error).toBeInstanceOf(ProviderError);
      expect((error as ProviderError).code).toBe("provider_rejected");
      expect((error as ProviderError).message).toBe("The provider tried to use its own tools.");
    }
  });

  test("vibe joins text blocks, keeps the last non-blank message and marks effects forbidden", () => {
    const parser = vibeAdapter.createParser();
    expect(
      parser.parse({
        type: "message",
        role: "assistant",
        content: [
          { type: "text", text: "a" },
          { type: "text", text: "b" },
        ],
      }),
    ).toEqual({ reply: "a\n\nb" });
    expect(
      parser.parse({ type: "message", role: "assistant", content: [{ type: "text", text: "   " }] }),
    ).toEqual({});
    expect(parser.parse({ type: "effect" })).toEqual({ forbidden: true });
    expect(parser.parse({ type: "message", role: "user", content: [{ type: "text", text: "u" }] })).toEqual({});
  });
});

describe("cli failure outcomes", () => {
  test("codex turn.failed stops the child at once and classifies the error", async () => {
    const dir = temp();
    const script = scriptWith(dir, "codex", {
      lines: [JSON.stringify({ type: "turn.failed", error: { message: "overloaded upstream secret" } })],
      sleepAfterMs: 5000,
    });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
    const started = Date.now();
    const error = await collectError(driver, makeRequest());
    expect(Date.now() - started).toBeLessThan(1500);
    expect(error).toBeInstanceOf(ProviderError);
    expect((error as ProviderError).code).toBe("provider_unavailable");
    expect((error as ProviderError).message).not.toContain("upstream secret");
  });

  test("forbidden tool use stops the child at once with the fixed message", async () => {
    const cases: Array<{ item: AdapterCase; line: string }> = [
      {
        item: ADAPTERS[0]!,
        line: JSON.stringify({ type: "item.completed", item: { type: "command_execution" } }),
      },
      {
        item: ADAPTERS[1]!,
        line: JSON.stringify({
          type: "assistant",
          message: { content: [{ type: "tool_use", name: "Bash" }] },
        }),
      },
      { item: ADAPTERS[2]!, line: JSON.stringify({ type: "effect" }) },
    ];
    for (const item of cases) {
      const dir = temp();
      const script = scriptWith(dir, item.item.name, { lines: [item.line], sleepAfterMs: 5000 });
      const driver = new CliDriver(item.item.adapter, { id: item.item.name, command: script, timeoutSeconds: 5 });
      const started = Date.now();
      const error = await collectError(driver, makeRequest());
      expect(Date.now() - started, item.item.name).toBeLessThan(1500);
      expect((error as ProviderError).code, item.item.name).toBe("provider_rejected");
      expect((error as ProviderError).message, item.item.name).toBe("The provider tried to use its own tools.");
    }
  });

  test("non-zero exits classify remembered error text and the stderr tail", async () => {
    const dir = temp();

    const codex = scriptWith(dir, "codex", {
      lines: [JSON.stringify({ type: "error", message: "not logged in" })],
      stderr: "fatal: authentication required",
      exitCode: 1,
    });
    const codexError = await collectError(
      new CliDriver(codexAdapter, { id: "codex", command: codex, timeoutSeconds: 5 }),
      makeRequest(),
    );
    expect((codexError as ProviderError).code).toBe("provider_auth");
    expect((codexError as ProviderError).message).toBe("The provider's command is not signed in.");

    const claude = scriptWith(dir, "claude", { stderr: "HTTP 503 service unavailable", exitCode: 1 });
    const claudeError = await collectError(
      new CliDriver(claudeAdapter, { id: "claude", command: claude, timeoutSeconds: 5 }),
      makeRequest(),
    );
    expect((claudeError as ProviderError).code).toBe("provider_unavailable");

    const claudeRejected = scriptWith(dir, "claude-rejected", { stderr: "something odd happened", exitCode: 1 });
    const rejectedError = await collectError(
      new CliDriver(claudeAdapter, { id: "claude", command: claudeRejected, timeoutSeconds: 5 }),
      makeRequest(),
    );
    expect((rejectedError as ProviderError).code).toBe("provider_rejected");
    expect((rejectedError as ProviderError).message).toBe("The provider's command failed.");

    const vibe1 = scriptWith(dir, "vibe1", { stderr: "429 too many requests", exitCode: 1 });
    expect(
      (
        (await collectError(
          new CliDriver(vibeAdapter, { id: "vibe", command: vibe1, timeoutSeconds: 5 }),
          makeRequest(),
        )) as ProviderError
      ).code,
    ).toBe("provider_rate_limited");

    const vibe2Unclassified = scriptWith(dir, "vibe2u", { stderr: "mystery", exitCode: 2 });
    expect(
      (
        (await collectError(
          new CliDriver(vibeAdapter, { id: "vibe", command: vibe2Unclassified, timeoutSeconds: 5 }),
          makeRequest(),
        )) as ProviderError
      ).code,
    ).toBe("provider_unavailable");

    const vibe2Auth = scriptWith(dir, "vibe2a", { stderr: "401 unauthorized", exitCode: 2 });
    expect(
      (
        (await collectError(
          new CliDriver(vibeAdapter, { id: "vibe", command: vibe2Auth, timeoutSeconds: 5 }),
          makeRequest(),
        )) as ProviderError
      ).code,
    ).toBe("provider_auth");

    const vibe3 = scriptWith(dir, "vibe3", { exitCode: 3 });
    const vibe3Error = await collectError(
      new CliDriver(vibeAdapter, { id: "vibe", command: vibe3, timeoutSeconds: 5 }),
      makeRequest(),
    );
    expect((vibe3Error as ProviderError).code).toBe("provider_rejected");
    expect((vibe3Error as ProviderError).message).toBe("The provider stopped before it finished its reply.");
  });

  test("the stderr tail keeps only the last 16 KiB", async () => {
    const dir = temp();
    const script = scriptWith(dir, "stderr-tail", {
      stderr: `rate limit ${"x".repeat(20_000)}`,
      exitCode: 1,
    });
    const error = await collectError(
      new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 }),
      makeRequest(),
    );
    expect((error as ProviderError).code).toBe("provider_rejected");
  });

  test("exit 0 without a success event or reply is a protocol error", async () => {
    const cases: Array<{ item: AdapterCase; lines: readonly string[] }> = [
      { item: ADAPTERS[0]!, lines: [JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: "{}" } })] },
      { item: ADAPTERS[0]!, lines: [JSON.stringify({ type: "turn.completed" })] },
      { item: ADAPTERS[1]!, lines: [JSON.stringify({ type: "assistant", message: { content: [] } })] },
      { item: ADAPTERS[1]!, lines: [JSON.stringify({ type: "result", subtype: "success", is_error: false, result: "" })] },
      { item: ADAPTERS[2]!, lines: [] },
    ];
    for (const [index, entry] of cases.entries()) {
      const dir = temp();
      const script = scriptWith(dir, `empty-${index}`, { lines: entry.lines });
      const driver = new CliDriver(entry.item.adapter, { id: entry.item.name, command: script, timeoutSeconds: 5 });
      const error = await collectError(driver, makeRequest());
      expect(error).toBeInstanceOf(ProviderError);
      expect((error as ProviderError).code).toBe("provider_protocol");
      expect((error as ProviderError).message).toBe("The provider finished without a reply.");
    }
  });

  test("malformed stdout lines are protocol errors for every adapter", async () => {
    for (const item of ADAPTERS) {
      for (const raw of ["not json\n", "[1,2]\n", "\"string\"\n"]) {
        const dir = temp();
        const script = scriptWith(dir, item.name, { raw });
        const driver = new CliDriver(item.adapter, { id: item.name, command: script, timeoutSeconds: 5 });
        const error = await collectError(driver, makeRequest());
        expect((error as ProviderError).code, `${item.name} ${raw}`).toBe("provider_protocol");
        expect((error as ProviderError).message, `${item.name} ${raw}`).toBe("The provider sent malformed data.");
      }
    }
  });

  test("a signal we did not send maps to provider_unavailable", async () => {
    const dir = temp();
    const script = scriptWith(dir, "killed", {
      beforeLines: "process.kill(process.pid, 'SIGKILL');",
    });
    const error = await collectError(
      new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 }),
      makeRequest(),
    );
    expect(error).toBeInstanceOf(ProviderError);
    expect((error as ProviderError).code).toBe("provider_unavailable");
  });

  test("missing command, spawn failure and describe availability", async () => {
    const dir = temp();
    const missing = join(dir.dir, "not-yet-installed");
    const driver = new CliDriver(codexAdapter, { id: "codex", command: missing, timeoutSeconds: 5 });
    expect(driver.describe()).toEqual({
      name: "Codex",
      kind: "codex-cli",
      available: false,
      capabilities: { toolCalls: "structured", streaming: false },
    });
    const error = await collectError(driver, makeRequest());
    expect((error as ProviderError).code).toBe("provider_unreachable");
    expect((error as ProviderError).message).toBe("The provider's command is not installed.");

    writeBunScript(dir.dir, "not-yet-installed", ADAPTERS[0]!.output('{"calls":[]}').map((l) => `process.stdout.write(${JSON.stringify(l + "\n")});`).join("\n"));
    expect(driver.describe().available).toBe(true);
    unlinkSync(missing);
    expect(driver.describe().available).toBe(false);

    const badShebang = join(dir.dir, "bad-shebang");
    writeFileSync(badShebang, "#!/nonexistent/interpreter\n");
    chmodSync(badShebang, 0o755);
    const badDriver = new CliDriver(codexAdapter, { id: "codex", command: badShebang, timeoutSeconds: 5 });
    const spawnError = await collectError(badDriver, makeRequest());
    expect((spawnError as ProviderError).code).toBe("provider_unreachable");
    expect((spawnError as ProviderError).message).toBe("The provider's command could not be started.");

    for (const item of ADAPTERS) {
      const ok = new CliDriver(item.adapter, { id: "x", command: missing, timeoutSeconds: 5 });
      expect(ok.describe()).toEqual({
        name: item.defaultName,
        kind: item.kind,
        available: false,
        capabilities: { toolCalls: item.toolCalls, streaming: item.streaming },
      });
    }
  });

  test("secrets on stdout or stderr never reach the thrown error or console", async () => {
    const secret = "fake-fake-fake-fake";
    const originalConsole = {
      log: console.log,
      info: console.info,
      warn: console.warn,
      error: console.error,
      debug: console.debug,
    };
    const logged: string[] = [];
    const spy = (...args: unknown[]): void => {
      logged.push(args.map((a) => (typeof a === "string" ? a : JSON.stringify(a))).join(" "));
    };
    console.log = spy;
    console.info = spy;
    console.warn = spy;
    console.error = spy;
    console.debug = spy;
    try {
      const dir = temp();
      const cases = [
        scriptWith(dir, "stderr-secret", { stderr: `401 unauthorized ${secret}`, exitCode: 1 }),
        scriptWith(dir, "stdout-malformed-secret", { raw: `not json ${secret}\n` }),
        scriptWith(dir, "stdout-error-secret", {
          lines: [JSON.stringify({ type: "turn.failed", error: { message: `boom ${secret}` } })],
        }),
      ];
      for (const script of cases) {
        const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
        const error = await collectError(driver, makeRequest());
        expect(error).toBeInstanceOf(ProviderError);
        expect((error as ProviderError).message).not.toContain(secret);
        expect((error as ProviderError).message).not.toMatch(/sk-/);
        expect(JSON.stringify({ code: (error as ProviderError).code, message: (error as ProviderError).message })).not.toContain(secret);
      }
      expect(logged.join("\n")).not.toContain(secret);
      expect(logged).toEqual([]);
    } finally {
      console.log = originalConsole.log;
      console.info = originalConsole.info;
      console.warn = originalConsole.warn;
      console.error = originalConsole.error;
      console.debug = originalConsole.debug;
    }
  });

  test("classifyFailure uses whole-word numbers and first-match order", () => {
    expect(classifyFailure("HTTP 429").code).toBe("provider_rate_limited");
    expect(classifyFailure("error 1429").code).toBe("provider_rejected");
    expect(classifyFailure("HTTP 401").code).toBe("provider_auth");
    expect(classifyFailure("HTTP 403 forbidden").code).toBe("provider_auth");
    expect(classifyFailure("model overloaded, HTTP 503").code).toBe("provider_unavailable");
    expect(classifyFailure("status 500").code).toBe("provider_unavailable");
    expect(classifyFailure("status 5000").code).toBe("provider_rejected");
    expect(classifyFailure("started 500ms ago").code).toBe("provider_rejected");
    expect(classifyFailure("HTTP 500.").code).toBe("provider_unavailable");
    expect(classifyFailure("something else").code).toBe("provider_rejected");
    expect(classifyFailure("something else", "provider_unavailable").code).toBe("provider_unavailable");
  });
});

describe("cli limits, timeout, abort and early return", () => {
  test("an oversized system prompt or stdin prompt is refused before spawning", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const script = scriptWith(dir, "never", { capturePath, lines: ADAPTERS[0]!.output('{"calls":[]}') });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
    for (const request of [
      makeRequest({ system: "x".repeat(1_000_001) }),
      makeRequest({ messages: [{ role: "user", text: "y".repeat(1_000_001) }] }),
    ]) {
      const error = await collectError(driver, request);
      expect(error).toBeInstanceOf(ProviderError);
      expect((error as ProviderError).code).toBe("provider_rejected");
      expect((error as ProviderError).message).toBe("The conversation is too long for this provider.");
    }
    expect(captureExists(capturePath)).toBe(false);
  });

  test("timeout stops the command with provider_timeout and removes scratch", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const script = scriptWith(dir, "slow", {
      capturePath,
      beforeLines: "Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5000);",
    });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 0.1 });
    const started = Date.now();
    const error = await collectError(driver, makeRequest());
    expect(Date.now() - started).toBeLessThan(2500);
    expect(error).toBeInstanceOf(ProviderError);
    expect((error as ProviderError).code).toBe("provider_timeout");
    const captured = readCapture(capturePath);
    expect(captureExists(capturePath)).toBe(true);
    expect(existsSync(captured.scratchDir)).toBe(false);
  });

  test("abort rejects with the abort reason promptly", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const script = scriptWith(dir, "slow", {
      capturePath,
      beforeLines: "Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5000);",
    });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
    const controller = new AbortController();
    const reason = new Error("custom-reason");
    const promise = collect(driver, makeRequest(), controller.signal);
    await waitFor(() => captureExists(capturePath));
    const started = Date.now();
    controller.abort(reason);
    const error = await promise.then(
      () => null,
      (e: unknown) => e,
    );
    expect(Date.now() - started).toBeLessThan(1200);
    expect(error).toBe(reason);
    const captured = readCapture(capturePath);
    await waitFor(() => !existsSync(captured.scratchDir));
  });

  test("an already aborted signal spawns nothing", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const script = scriptWith(dir, "unused", { capturePath, lines: ADAPTERS[0]!.output('{"calls":[]}') });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
    const controller = new AbortController();
    const reason = new Error("already");
    controller.abort(reason);
    const error = await collect(driver, makeRequest(), controller.signal).then(
      () => null,
      (e: unknown) => e,
    );
    expect(error).toBe(reason);
    expect(captureExists(capturePath)).toBe(false);
  });

  test("returning the iterator early stops the child and cleans up", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const pidFile = join(dir.dir, "pid");
    const script = scriptWith(dir, "slow", {
      capturePath,
      beforeLines: `writeFileSync(${JSON.stringify(pidFile)}, String(process.pid)); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10000);`,
    });
    const driver = new CliDriver(codexAdapter, { id: "codex", command: script, timeoutSeconds: 5 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    const pendingNext = iterator.next();
    await waitFor(() => captureExists(capturePath) && existsSync(pidFile));
    const pid = Number(readFileSync(pidFile, "utf8"));
    const started = Date.now();
    const returned = await iterator.return?.();
    expect(returned).toEqual({ value: undefined, done: true });
    expect(Date.now() - started).toBeLessThan(1500);
    const nextResult = await pendingNext;
    expect(nextResult.done).toBe(true);
    const captured = readCapture(capturePath);
    await waitFor(() => !existsSync(captured.scratchDir));
    await waitFor(() => {
      try {
        process.kill(pid, 0);
        return false;
      } catch {
        return true;
      }
    });
  });
});
