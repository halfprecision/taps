import { afterEach, describe, expect, test } from "bun:test";
import { join } from "node:path";
import { McpError, type McpErrorCode } from "../src/mcp/errors.ts";
import { McpSession } from "../src/mcp/session.ts";
import { McpStdioTransport, type StdioTransportOptions } from "../src/mcp/stdio.ts";
import { createTempDir, type TempDir } from "./support/fake-cli.ts";
import {
  processExists,
  waitForFile,
  waitForGone,
  writeFakeMcpStdio,
  type FakeStdioMcpOptions,
} from "./support/mock-mcp.ts";

const temps: TempDir[] = [];
const sessions: McpSession[] = [];
const savedEnv: Record<string, string | undefined> = {};

function temp(): TempDir {
  const dir = createTempDir();
  temps.push(dir);
  return dir;
}

function setEnv(name: string, value: string): void {
  if (!(name in savedEnv)) savedEnv[name] = process.env[name];
  process.env[name] = value;
}

function clearEnv(name: string): void {
  if (!(name in savedEnv)) savedEnv[name] = process.env[name];
  delete process.env[name];
}

function makeSession(
  options: Omit<StdioTransportOptions, "command"> & { command: string },
  sessionOptions: { timeoutMs?: number; onClosed?: () => void } = {},
): McpSession {
  const transport = new McpStdioTransport(options);
  const session = new McpSession(transport, sessionOptions);
  sessions.push(session);
  return session;
}

const signal = (): AbortSignal => new AbortController().signal;

afterEach(async () => {
  for (const session of sessions.splice(0)) await session.close().catch(() => {});
  for (const [name, value] of Object.entries(savedEnv)) {
    if (value === undefined) delete process.env[name];
    else process.env[name] = value;
    delete savedEnv[name];
  }
  for (const dir of temps.splice(0)) dir.cleanup();
});

async function expectMcpError(promise: Promise<unknown>, code: McpErrorCode): Promise<McpError> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(McpError);
    const mcp = error as McpError;
    expect(mcp.code).toBe(code);
    return mcp;
  }
  throw new Error("expected McpError");
}

function writeFake(dir: TempDir, extra: Partial<FakeStdioMcpOptions>): { command: string; pidFile: string } {
  const pidFile = join(dir.dir, "server.pid");
  const command = writeFakeMcpStdio({
    dir: dir.dir,
    pidFile,
    ...extra,
  });
  return { command, pidFile };
}

describe("MCP stdio transport", () => {
  test("performs the handshake and call, passes env, ignores banners and answers a server ping", async () => {
    const dir = temp();
    const envDumpFile = join(dir.dir, "env.json");
    const requestLogFile = join(dir.dir, "requests.log");
    const { command, pidFile } = writeFake(dir, {
      banner: "banner: this is not json",
      envDumpFile,
      requestLogFile,
      pingAfterInitialize: true,
    });
    setEnv("TAPS_CHAT_API_KEY", "taps-secret-value");
    setEnv("TAPS_OTHER", "taps-other");
    setEnv("PASSED_VAR", "passed-value");
    clearEnv("NOT_PASSED");
    setEnv("NOT_PASSED", "hidden");
    const session = makeSession({
      command,
      args: [],
      env: { FIXED_VAR: "fixed-value", PATH: process.env["PATH"] ?? "" },
      passEnv: ["PASSED_VAR", "TAPS_OTHER"],
    });
    await session.initialize(signal());
    const tools = await session.listTools(signal());
    expect(tools.map((tool) => tool.name)).toEqual(["echo"]);
    const result = await session.callTool("echo", { text: "hello" }, signal());
    expect(result).toEqual({ content: [{ type: "text", text: "stdio-ok" }] });

    const env = JSON.parse(await Bun.file(envDumpFile).text()) as Record<string, string>;
    expect(env["FIXED_VAR"]).toBe("fixed-value");
    expect(env["PASSED_VAR"]).toBe("passed-value");
    expect(env["NOT_PASSED"]).toBeUndefined();
    expect(Object.keys(env).filter((key) => key.startsWith("TAPS_"))).toEqual([]);

    await Bun.sleep(50);
    const log = (await Bun.file(requestLogFile).text())
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line) as Record<string, unknown>);
    const pingReply = log.find((message) => message["id"] === "srv-ping");
    expect(pingReply).toMatchObject({ jsonrpc: "2.0", id: "srv-ping", result: {} });

    const pid = Number(await waitForFile(pidFile));
    await session.close();
    expect(await waitForGone(pid)).toBe(true);
  });

  test("rejects a missing command as unreachable", async () => {
    const session = makeSession({
      command: "/nonexistent/path/to/mcp-command",
      args: [],
      env: {},
    });
    await expectMcpError(session.initialize(signal()), "unreachable");
    await session.close();
  });

  test("exits mid-call: pending calls reject closed and onClosed fires", async () => {
    const dir = temp();
    const { command, pidFile } = writeFake(dir, { exitOnCall: true });
    let closedCount = 0;
    const session = makeSession({ command, args: [], env: {} }, { onClosed: () => (closedCount += 1) });
    await session.initialize(signal());
    await expectMcpError(session.callTool("echo", { text: "die" }, signal()), "closed");
    const pid = Number(await waitForFile(pidFile));
    await Bun.sleep(50);
    expect(closedCount).toBe(1);
    expect(await waitForGone(pid)).toBe(true);
    await session.close();
  });

  test("kills the child on an oversized response line", async () => {
    const dir = temp();
    const { command, pidFile } = writeFake(dir, {
      callText: "x".repeat(2000),
      tools: [{ name: "t", inputSchema: { type: "object" } }],
    });
    const session = makeSession({
      command,
      args: [],
      env: {},
      maxResponseBytes: 400,
    });
    await session.initialize(signal());
    await session.listTools(signal());
    await expectMcpError(session.callTool("t", {}, signal()), "too_large");
    const pid = Number(await waitForFile(pidFile));
    expect(await waitForGone(pid)).toBe(true);
    await session.close();
  });

  test("close removes both the child and its grandchild", async () => {
    const dir = temp();
    const grandchildPidFile = join(dir.dir, "grandchild.pid");
    const { command, pidFile } = writeFake(dir, { grandchildPidFile });
    const session = makeSession({ command, args: [], env: {} });
    await session.initialize(signal());
    const pid = Number(await waitForFile(pidFile));
    const grandchildPid = Number(await waitForFile(grandchildPidFile));
    expect(processExists(pid)).toBe(true);
    expect(processExists(grandchildPid)).toBe(true);
    await session.close();
    expect(processExists(pid)).toBe(false);
    expect(processExists(grandchildPid)).toBe(false);
  });

  test("kills a SIGTERM-ignoring child after the grace period", async () => {
    const dir = temp();
    const { command, pidFile } = writeFake(dir, { ignoreSigterm: true, ignoreStdinEnd: true });
    const session = makeSession({ command, args: [], env: {} });
    await session.initialize(signal());
    const pid = Number(await waitForFile(pidFile));
    const started = Date.now();
    await session.close();
    const elapsed = Date.now() - started;
    expect(elapsed).toBeGreaterThanOrEqual(1800);
    expect(processExists(pid)).toBe(false);
  }, 10_000);

  test("times out a call, sends notifications/cancelled and aborts promptly", async () => {
    const dir = temp();
    const requestLogFile = join(dir.dir, "requests.log");
    const { command } = writeFake(dir, { callDelayMs: 1000, requestLogFile });
    const session = makeSession({ command, args: [], env: {} }, { timeoutMs: 60 });
    await session.initialize(signal());
    await session.listTools(signal());
    const started = Date.now();
    await expectMcpError(session.callTool("echo", { text: "slow" }, signal()), "timeout");
    expect(Date.now() - started).toBeLessThan(500);
    await Bun.sleep(50);
    const log = (await Bun.file(requestLogFile).text())
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line) as Record<string, unknown>);
    const call = log.find((message) => message["method"] === "tools/call");
    const cancelled = log.find((message) => message["method"] === "notifications/cancelled");
    expect(cancelled).toMatchObject({ params: { requestId: call?.["id"] } });

    const controller = new AbortController();
    const pending = session.callTool("echo", { text: "again" }, controller.signal);
    controller.abort();
    await expectMcpError(pending, "aborted");
    await session.close();
  });
});
