import { afterEach, describe, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { claudeAdapter } from "../src/providers/cli/claude.ts";
import { codexAdapter } from "../src/providers/cli/codex.ts";
import { CliDriver } from "../src/providers/cli/driver.ts";
import { vibeAdapter } from "../src/providers/cli/vibe.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { ProviderError, type ProviderEvent, type ProviderErrorCode, type ProviderRequest, type ToolDefinition } from "../src/providers/types.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { listMessagePage } from "../src/store/messages.ts";
import { getTurn } from "../src/store/turns.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { parseSendMessage } from "../src/turns/send-message.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import {
  createTempDir,
  printLines,
  waitForFileCode,
  writeBunScript,
  type TempDir,
} from "./support/fake-cli.ts";

const temps: TempDir[] = [];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

afterEach(() => {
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

function makeRequest(overrides: Partial<ProviderRequest> = {}): ProviderRequest {
  return {
    model: "test-model",
    system: "You are test.",
    messages: [{ role: "user", text: "hello" }],
    tools: TOOLS,
    ...overrides,
  };
}

function script(dir: TempDir, name: string, body: string): string {
  return writeBunScript(dir.dir, name, `import { writeFileSync } from "node:fs";\n${body}`);
}

async function waitFor(predicate: () => boolean, timeoutMs = 5000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() > deadline) throw new Error("timed out waiting");
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}

function processAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
  } catch {
    return false;
  }
  try {
    const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
    const close = stat.lastIndexOf(")");
    const state = stat.slice(close + 2, close + 3);
    return state !== "Z";
  } catch {
    return false;
  }
}

function streamEvent(event: Record<string, unknown>, parent: string | null = null): string {
  return JSON.stringify({ type: "stream_event", event, parent_tool_use_id: parent });
}

function messageStart(): string {
  return streamEvent({ type: "message_start", message: { id: "msg_1" } });
}

function toolStart(index = 0): string {
  return streamEvent({
    type: "content_block_start",
    index,
    content_block: { type: "tool_use", id: "toolu_1", name: "StructuredOutput", input: {} },
  });
}

function textStart(index = 0): string {
  return streamEvent({
    type: "content_block_start",
    index,
    content_block: { type: "text", text: "" },
  });
}

function toolDelta(partialJson: string, index = 0): string {
  return streamEvent({
    type: "content_block_delta",
    index,
    delta: { type: "input_json_delta", partial_json: partialJson },
  });
}

function textDelta(text: string, index = 0): string {
  return streamEvent({
    type: "content_block_delta",
    index,
    delta: { type: "text_delta", text },
  });
}

function blockStop(index = 0): string {
  return streamEvent({ type: "content_block_stop", index });
}

function assistantLine(): string {
  return JSON.stringify({
    type: "assistant",
    message: { content: [{ type: "tool_use", name: "StructuredOutput" }] },
  });
}

function resultStructured(calls: readonly { name: string; arguments: string }[]): string {
  return JSON.stringify({
    type: "result",
    subtype: "success",
    is_error: false,
    structured_output: { calls },
  });
}

function resultText(text: string): string {
  return JSON.stringify({ type: "result", subtype: "success", is_error: false, result: text });
}

function replyJson(text: string): string {
  return JSON.stringify({ calls: [{ name: "send_message", arguments: JSON.stringify({ text }) }] });
}

interface StreamSummary {
  readonly calls: Array<{ index: number; name: string; args: string; ended: boolean }>;
  readonly finish: ProviderEvent | null;
}

function summarise(events: readonly ProviderEvent[]): StreamSummary {
  const calls = new Map<number, { index: number; name: string; args: string; ended: boolean }>();
  let finish: ProviderEvent | null = null;
  for (const event of events) {
    if (event.type === "tool_call_start") {
      calls.set(event.index, { index: event.index, name: event.name, args: "", ended: false });
    } else if (event.type === "tool_call_delta") {
      const call = calls.get(event.index);
      if (call !== undefined) call.args += event.argumentsDelta;
    } else if (event.type === "tool_call_end") {
      const call = calls.get(event.index);
      if (call !== undefined) call.ended = true;
    } else if (event.type === "finish") {
      finish = event;
    }
  }
  return {
    calls: [...calls.values()].sort((a, b) => a.index - b.index),
    finish,
  };
}

async function collect(iterable: AsyncIterable<ProviderEvent>): Promise<ProviderEvent[]> {
  const events: ProviderEvent[] = [];
  for await (const event of iterable) events.push(event);
  return events;
}

async function collectWithError(iterable: AsyncIterable<ProviderEvent>): Promise<{ events: ProviderEvent[]; error: unknown }> {
  const events: ProviderEvent[] = [];
  try {
    for await (const event of iterable) events.push(event);
    return { events, error: null };
  } catch (error) {
    return { events, error };
  }
}

describe("claude streaming through CliDriver", () => {
  test("deltas arrive before exit, split inside escapes, and concatenate to the non-streaming result", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const pidFile = join(dir.dir, "pid");
    const innerArgs = String.raw`{"text":"a\nb \u00e9 \"q\" \\ 😀"}`;
    const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: innerArgs }] });
    const escapeAt = reply.indexOf("\\\\u00e9");
    expect(escapeAt).toBeGreaterThan(0);
    const chunks = [reply.slice(0, escapeAt + 1), reply.slice(escapeAt + 1, escapeAt + 3), reply.slice(escapeAt + 3)];
    const streamScript = script(
      dir,
      "claude-stream",
      `
writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));
${printLines([messageStart(), toolStart(), ...chunks.map((chunk) => toolDelta(chunk)), blockStop()])}
${waitForFileCode(releaseFile)}
${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: innerArgs }])])}
`,
    );
    const plainScript = script(
      dir,
      "claude-plain",
      `${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: innerArgs }])])}`,
    );
    const request = makeRequest();
    const streaming = new CliDriver(claudeAdapter, { id: "claude", command: streamScript, timeoutSeconds: 10 });
    const iterator = streaming.stream(request, new AbortController().signal)[Symbol.asyncIterator]();
    const events: ProviderEvent[] = [];
    let released = false;
    while (true) {
      const result = await iterator.next();
      if (result.done) break;
      events.push(result.value);
      if (!released && result.value.type === "tool_call_delta") {
        released = true;
        const pid = Number(readFileSync(pidFile, "utf8"));
        expect(processAlive(pid)).toBe(true);
        expect(existsSync(releaseFile)).toBe(false);
        writeFileSync(releaseFile, "go");
      }
    }
    expect(released).toBe(true);
    expect(events.filter((event) => event.type === "tool_call_delta").length).toBeGreaterThan(1);

    const plain = new CliDriver(claudeAdapter, { id: "claude", command: plainScript, timeoutSeconds: 10 });
    const plainEvents = await collect(plain.stream(request, new AbortController().signal));
    expect(summarise(events)).toEqual(summarise(plainEvents));
    expect(summarise(events).calls[0]?.args).toBe(innerArgs);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("a stdout write split inside a multi-byte character decodes correctly", async () => {
    const dir = temp();
    const markerFile = join(dir.dir, "marker");
    const releaseFile = join(dir.dir, "release");
    const innerArgs = '{"text":"split 😀 bytes"}';
    const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: innerArgs }] });
    const line = toolDelta(reply);
    const resultLine = resultStructured([{ name: "send_message", arguments: innerArgs }]);
    const streamScript = script(
      dir,
      "claude-utf8",
      `
${printLines([messageStart(), toolStart()])}
const buf = Buffer.from(${JSON.stringify(`${line}\n`)}, "utf8");
const emoji = Buffer.from("😀", "utf8");
const at = buf.indexOf(emoji);
process.stdout.write(buf.subarray(0, at + 2));
writeFileSync(${JSON.stringify(markerFile)}, "1");
${waitForFileCode(releaseFile)}
process.stdout.write(buf.subarray(at + 2));
${printLines([blockStop(), assistantLine(), resultLine])}
`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: streamScript, timeoutSeconds: 10 });
    const events: ProviderEvent[] = [];
    const done = (async () => {
      for await (const event of driver.stream(makeRequest(), new AbortController().signal)) events.push(event);
    })();
    await waitFor(() => existsSync(markerFile));
    expect(events).toEqual([]);
    writeFileSync(releaseFile, "go");
    await done;
    expect(summarise(events).calls[0]?.args).toBe(innerArgs);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("the text-block stream variant drafts the reply JSON", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const pidFile = join(dir.dir, "pid");
    const innerArgs = '{"text":"via text"}';
    const reply = replyJson("via text");
    const pieces = [reply.slice(0, 10), reply.slice(10, 25), reply.slice(25)];
    const streamScript = script(
      dir,
      "claude-text",
      `
writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));
${printLines([messageStart(), textStart(), ...pieces.map((piece) => textDelta(piece)), blockStop()])}
${waitForFileCode(releaseFile)}
${printLines([resultText(reply)])}
`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: streamScript, timeoutSeconds: 10 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    const events: ProviderEvent[] = [];
    let released = false;
    while (true) {
      const result = await iterator.next();
      if (result.done) break;
      events.push(result.value);
      if (!released && result.value.type === "tool_call_delta") {
        released = true;
        const pid = Number(readFileSync(pidFile, "utf8"));
        expect(processAlive(pid)).toBe(true);
        writeFileSync(releaseFile, "go");
      }
    }
    expect(released).toBe(true);
    expect(summarise(events).calls[0]?.args).toBe(innerArgs);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("a second StructuredOutput attempt with different text ends in the final text", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const firstReply = replyJson("First attempt");
    const secondReply = replyJson("Second attempt");
    const secondArgs = '{"text":"Second attempt"}';
    const streamScript = script(
      dir,
      "claude-two-attempts",
      `
${printLines([messageStart(), toolStart(), toolDelta(firstReply), blockStop()])}
${waitForFileCode(releaseFile)}
${printLines([
  messageStart(),
  toolStart(),
  toolDelta(secondReply),
  blockStop(),
  assistantLine(),
  resultStructured([{ name: "send_message", arguments: secondArgs }]),
])}
`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: streamScript, timeoutSeconds: 10 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    const events: ProviderEvent[] = [];
    let released = false;
    while (true) {
      const result = await iterator.next();
      if (result.done) break;
      events.push(result.value);
      if (!released && result.value.type === "tool_call_delta") {
        released = true;
        expect(result.value.argumentsDelta).toContain("First attempt");
        writeFileSync(releaseFile, "go");
      }
    }
    expect(released).toBe(true);
    const summary = summarise(events);
    expect(summary.calls).toHaveLength(1);
    expect(parseSendMessage(summary.calls[0]?.args ?? "")).toEqual({ ok: true, text: "Second attempt" });
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("subagent stream events are ignored", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const mainArgs = '{"text":"Main"}';
    const subReply = replyJson("Sub");
    const mainReply = replyJson("Main");
    const streamScript = script(
      dir,
      "claude-subagent",
      `
${printLines([
  messageStart(),
  streamEvent(
    { type: "content_block_start", index: 0, content_block: { type: "tool_use", name: "StructuredOutput" } },
    "toolu_sub",
  ),
  streamEvent(
    { type: "content_block_delta", index: 0, delta: { type: "input_json_delta", partial_json: subReply } },
    "toolu_sub",
  ),
  blockStop(),
  toolStart(),
  toolDelta(mainReply),
  blockStop(),
])}
${waitForFileCode(releaseFile)}
${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: mainArgs }])])}
`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: streamScript, timeoutSeconds: 10 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    const events: ProviderEvent[] = [];
    let released = false;
    while (true) {
      const result = await iterator.next();
      if (result.done) break;
      events.push(result.value);
      if (!released && result.value.type === "tool_call_delta") {
        released = true;
        expect(result.value.argumentsDelta).not.toContain("Sub");
        expect(result.value.argumentsDelta).toContain("Main");
        writeFileSync(releaseFile, "go");
      }
    }
    expect(released).toBe(true);
    expect(JSON.stringify(events)).not.toContain("Sub");
    expect(summarise(events).calls[0]?.args).toBe(mainArgs);
  });

  test("thinking blocks are ignored", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const markerFile = join(dir.dir, "marker");
    const args = '{"text":"Final"}';
    const streamScript = script(
      dir,
      "claude-thinking",
      `
${printLines([
  messageStart(),
  streamEvent({
    type: "content_block_start",
    index: 0,
    content_block: { type: "thinking", thinking: "" },
  }),
  streamEvent({
    type: "content_block_delta",
    index: 0,
    delta: { type: "thinking_delta", thinking: "private thought" },
  }),
  streamEvent({
    type: "content_block_delta",
    index: 0,
    delta: { type: "signature_delta", signature: "sig" },
  }),
  blockStop(),
])}
writeFileSync(${JSON.stringify(markerFile)}, "1");
${waitForFileCode(releaseFile)}
${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: args }])])}
`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: streamScript, timeoutSeconds: 10 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    let settled = false;
    const firstNext = iterator.next().then((result) => {
      settled = true;
      return result;
    });
    await waitFor(() => existsSync(markerFile));
    expect(settled).toBe(false);
    writeFileSync(releaseFile, "go");
    const first = await firstNext;
    expect(first.done).toBe(false);
    const events: ProviderEvent[] = [];
    if (!first.done) events.push(first.value);
    while (true) {
      const result = await iterator.next();
      if (result.done) break;
      events.push(result.value);
    }
    expect(JSON.stringify(events)).not.toContain("private thought");
    expect(events.map((event) => event.type)).toEqual([
      "tool_call_start",
      "tool_call_delta",
      "tool_call_end",
      "finish",
    ]);
    expect(summarise(events).calls[0]?.args).toBe(args);
  });

  test("without partial events the claude events are the same as before", async () => {
    const dir = temp();
    const args = '{"text":"no partials"}';
    const plainScript = script(
      dir,
      "claude-no-partials",
      `${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: args }])])}`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: plainScript, timeoutSeconds: 10 });
    const events = await collect(driver.stream(makeRequest(), new AbortController().signal));
    expect(events.map((event) => event.type)).toEqual([
      "tool_call_start",
      "tool_call_delta",
      "tool_call_end",
      "finish",
    ]);
    expect(events[0]).toMatchObject({ type: "tool_call_start", index: 0, name: "send_message" });
    expect(events[1]).toEqual({ type: "tool_call_delta", index: 0, argumentsDelta: args });
    expect(events[2]).toEqual({ type: "tool_call_end", index: 0 });
    expect(events[3]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("codex and vibe emit nothing before the final line and everything after exit", async () => {
    const cases = [
      {
        name: "codex",
        adapter: codexAdapter,
        lines: (reply: string) => [
          JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: reply } }),
          JSON.stringify({ type: "turn.completed" }),
        ],
      },
      {
        name: "vibe",
        adapter: vibeAdapter,
        lines: (reply: string) => [
          JSON.stringify({ type: "message", role: "assistant", content: [{ type: "text", text: reply }] }),
        ],
      },
    ];
    for (const item of cases) {
      const dir = temp();
      const startedFile = join(dir.dir, "started");
      const allowFinal = join(dir.dir, "allow-final");
      const afterFinal = join(dir.dir, "after-final");
      const allowExit = join(dir.dir, "allow-exit");
      const args = `{"text":"${item.name} late"}`;
      const reply = replyJson(`${item.name} late`);
      const fake = script(
        dir,
        `${item.name}-gated`,
        `
writeFileSync(${JSON.stringify(startedFile)}, "1");
${waitForFileCode(allowFinal)}
${printLines(item.lines(reply))}
writeFileSync(${JSON.stringify(afterFinal)}, "1");
${waitForFileCode(allowExit)}
`,
      );
      const driver = new CliDriver(item.adapter, { id: item.name, command: fake, timeoutSeconds: 10 });
      const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
      let settled = false;
      let failure: unknown = null;
      const firstNext = iterator.next().then(
        (result) => {
          settled = true;
          return result;
        },
        (error: unknown) => {
          settled = true;
          failure = error;
          return null;
        },
      );
      await waitFor(() => existsSync(startedFile));
      expect(settled, item.name).toBe(false);
      writeFileSync(allowFinal, "go");
      await waitFor(() => existsSync(afterFinal));
      expect(settled, item.name).toBe(false);
      writeFileSync(allowExit, "go");
      const first = await firstNext;
      if (failure !== null) throw failure;
      expect(first).not.toBeNull();
      if (first === null || first.done) throw new Error("expected an event");
      const events: ProviderEvent[] = [first.value];
      while (true) {
        const result = await iterator.next();
        if (result.done) break;
        events.push(result.value);
      }
      expect(summarise(events).calls[0]?.args, item.name).toBe(args);
      expect(events[events.length - 1], item.name).toEqual({ type: "finish", reason: "tool_calls" });
    }
  });

  test("unknown and odd-shaped stream_event lines are ignored", async () => {
    const dir = temp();
    const readyFile = join(dir.dir, "ready");
    const releaseFile = join(dir.dir, "release");
    const args = '{"text":"clean"}';
    const oddLines = [
      JSON.stringify({ type: "unknown_event", value: 1 }),
      JSON.stringify({ type: "stream_event" }),
      JSON.stringify({ type: "stream_event", parent_tool_use_id: null, event: null }),
      JSON.stringify({ type: "stream_event", parent_tool_use_id: null, event: "text" }),
      streamEvent({ type: "content_block_start" }),
      streamEvent({ type: "content_block_start", index: 0, content_block: { type: "thinking" } }),
      streamEvent({ type: "content_block_delta", index: 0, delta: { type: "input_json_delta", partial_json: "bogus" } }),
      streamEvent({ type: "content_block_delta", index: 0 }),
      streamEvent({ type: "content_block_delta", index: 0, delta: { type: "input_json_delta", partial_json: "" } }),
      streamEvent({ type: "content_block_stop", index: 0 }),
      streamEvent({ type: "message_start" }),
    ];
    const oddScript = script(
      dir,
      "claude-odd",
      `
${printLines(oddLines)}
writeFileSync(${JSON.stringify(readyFile)}, "1");
${waitForFileCode(releaseFile)}
${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: args }])])}
`,
    );
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: oddScript, timeoutSeconds: 10 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    let settled = false;
    const firstNext = iterator.next().then((result) => {
      settled = true;
      return result;
    });
    await waitFor(() => existsSync(readyFile));
    expect(settled).toBe(false);
    writeFileSync(releaseFile, "go");
    const first = await firstNext;
    if (first.done) throw new Error("expected an event");
    const events: ProviderEvent[] = [first.value];
    while (true) {
      const result = await iterator.next();
      if (result.done) break;
      events.push(result.value);
    }
    expect(events.map((event) => event.type)).toEqual([
      "tool_call_start",
      "tool_call_delta",
      "tool_call_end",
      "finish",
    ]);
    expect(summarise(events).calls[0]?.args).toBe(args);
  });
});

describe("claude streaming failures after deltas", () => {
  const partialReply = JSON.stringify({ calls: [{ name: "send_message", arguments: '{"text":"Partial"}' }] });
  const partialLines = [messageStart(), toolStart(), toolDelta(partialReply), blockStop()];

  function failureScript(dir: TempDir, name: string, after: string): string {
    return script(
      dir,
      name,
      `
${printLines(partialLines)}
${after}
`,
    );
  }

  test("non-zero exit, forbidden tool, missing result line and malformed line keep their ProviderError", async () => {
    const cases: Array<{ name: string; after: string; code: ProviderErrorCode; message: string }> = [
      {
        name: "exit",
        after: `process.stderr.write("HTTP 503 unavailable"); process.exitCode = 1;`,
        code: "provider_unavailable",
        message: "The provider's command is unavailable.",
      },
      {
        name: "forbidden",
        after: printLines([
          JSON.stringify({ type: "assistant", message: { content: [{ type: "tool_use", name: "Bash" }] } }),
        ]),
        code: "provider_rejected",
        message: "The provider tried to use its own tools.",
      },
      {
        name: "missing-result",
        after: printLines([assistantLine()]),
        code: "provider_protocol",
        message: "The provider finished without a reply.",
      },
      {
        name: "malformed",
        after: `process.stdout.write("not json\\n");`,
        code: "provider_protocol",
        message: "The provider sent malformed data.",
      },
    ];
    for (const item of cases) {
      const dir = temp();
      const fake = failureScript(dir, `claude-${item.name}`, item.after);
      const driver = new CliDriver(claudeAdapter, { id: "claude", command: fake, timeoutSeconds: 10 });
      const { events, error } = await collectWithError(driver.stream(makeRequest(), new AbortController().signal));
      expect(events.some((event) => event.type === "tool_call_delta"), item.name).toBe(true);
      expect(error, item.name).toBeInstanceOf(ProviderError);
      expect((error as ProviderError).code, item.name).toBe(item.code);
      expect((error as ProviderError).message, item.name).toBe(item.message);
    }
  });
});

describe("claude streaming abort and early return", () => {
  function runningScript(dir: TempDir, name: string): { file: string; pidFile: string; grandchildFile: string; workFile: string } {
    const pidFile = join(dir.dir, "leader.pid");
    const grandchildFile = join(dir.dir, "grandchild.pid");
    const workFile = join(dir.dir, "work.txt");
    const file = script(
      dir,
      name,
      `
const grandchild = Bun.spawn(["sleep", "60"], { stdio: ["ignore", "ignore", "ignore"] });
writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));
writeFileSync(${JSON.stringify(grandchildFile)}, String(grandchild.pid));
writeFileSync(${JSON.stringify(workFile)}, process.cwd());
${printLines([messageStart(), toolStart(), toolDelta(replyJson("Live")), blockStop()])}
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 60000);
`,
    );
    return { file, pidFile, grandchildFile, workFile };
  }

  async function waitForDelta(iterator: AsyncIterator<ProviderEvent>): Promise<void> {
    while (true) {
      const result = await iterator.next();
      if (result.done) throw new Error("stream ended before a delta");
      if (result.value.type === "tool_call_delta") return;
    }
  }

  test("aborting after a delta rejects with the reason and removes child, grandchild and scratch", async () => {
    const dir = temp();
    const running = runningScript(dir, "claude-abort");
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: running.file, timeoutSeconds: 20 });
    const controller = new AbortController();
    const iterator = driver.stream(makeRequest(), controller.signal)[Symbol.asyncIterator]();
    await waitForDelta(iterator);
    const leaderPid = Number(readFileSync(running.pidFile, "utf8"));
    const grandchildPid = Number(readFileSync(running.grandchildFile, "utf8"));
    const scratchWork = readFileSync(running.workFile, "utf8");
    const scratchDir = dirname(scratchWork);
    expect(processAlive(leaderPid)).toBe(true);
    expect(processAlive(grandchildPid)).toBe(true);
    expect(existsSync(scratchDir)).toBe(true);
    const reason = new Error("stop-stream");
    controller.abort(reason);
    const next = await iterator.next().then(
      (result) => ({ done: result.done, error: null as unknown }),
      (error: unknown) => ({ done: false, error }),
    );
    expect(next.error).toBe(reason);
    const after = await iterator.next();
    expect(after.done).toBe(true);
    await waitFor(() => !processAlive(leaderPid) && !processAlive(grandchildPid) && !existsSync(scratchDir), 6000);
  });

  test("return() after a delta stops everything and next() is done", async () => {
    const dir = temp();
    const running = runningScript(dir, "claude-return");
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: running.file, timeoutSeconds: 20 });
    const iterator = driver.stream(makeRequest(), new AbortController().signal)[Symbol.asyncIterator]();
    await waitForDelta(iterator);
    const leaderPid = Number(readFileSync(running.pidFile, "utf8"));
    const grandchildPid = Number(readFileSync(running.grandchildFile, "utf8"));
    const scratchDir = dirname(readFileSync(running.workFile, "utf8"));
    expect(processAlive(leaderPid)).toBe(true);
    expect(processAlive(grandchildPid)).toBe(true);
    const returned = await iterator.return?.();
    expect(returned).toEqual({ value: undefined, done: true });
    const after = await iterator.next();
    expect(after.done).toBe(true);
    const returnedAgain = await iterator.return?.();
    expect(returnedAgain).toEqual({ value: undefined, done: true });
    await waitFor(() => !processAlive(leaderPid) && !processAlive(grandchildPid) && !existsSync(scratchDir), 6000);
  });
});

describe("claude streaming through TurnRunner", () => {
  interface RunnerHarness {
    readonly db: Database;
    readonly runner: TurnRunner;
    readonly bot: Bot;
    readonly chat: Chat;
  }

  function runnerHarness(scriptPath: string): RunnerHarness {
    const db = openDatabase(":memory:");
    const driver = new CliDriver(claudeAdapter, { id: "claude", command: scriptPath, timeoutSeconds: 20 });
    const runner = new TurnRunner({ db, providers: new ProviderRegistry([driver]) });
    const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "claude", model: "test-model" });
    const chat = insertChat(db, { botId: bot.id, title: "" });
    return { db, runner, bot, chat };
  }

  interface Collector {
    readonly events: TurnEvent[];
    readonly emit: (event: TurnEvent) => void;
    readonly finished: Promise<void>;
  }

  function collector(onDelta?: () => void): Collector {
    const events: TurnEvent[] = [];
    let resolveFinished!: () => void;
    const finished = new Promise<void>((resolve) => {
      resolveFinished = resolve;
    });
    return {
      events,
      emit: (event) => {
        events.push(event);
        if (event.type === "block.delta") onDelta?.();
        if (event.type === "turn.completed" || event.type === "turn.failed") resolveFinished();
      },
      finished,
    };
  }

  test("block.delta is emitted while the child is alive and the message completes with the full text", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const pidFile = join(dir.dir, "pid");
    const args = '{"text":"Hello world"}';
    const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: args }] });
    const cut = reply.indexOf(" world");
    expect(cut).toBeGreaterThan(0);
    const fake = script(
      dir,
      "claude-turn",
      `
writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));
${printLines([messageStart(), toolStart(), toolDelta(reply.slice(0, cut)), toolDelta(reply.slice(cut)), blockStop()])}
${waitForFileCode(releaseFile)}
${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: args }])])}
`,
    );
    const h = runnerHarness(fake);
    let childAliveAtDelta = false;
    let chatted = false;
    const c = collector(() => {
      if (chatted) return;
      chatted = true;
      const pid = Number(readFileSync(pidFile, "utf8"));
      childAliveAtDelta = processAlive(pid);
      expect(existsSync(releaseFile)).toBe(false);
      writeFileSync(releaseFile, "go");
    });
    h.runner.start({ chat: h.chat, bot: h.bot, text: "hi", signal: new AbortController().signal, emit: c.emit });
    await c.finished;
    expect(chatted).toBe(true);
    expect(childAliveAtDelta).toBe(true);
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    const assistant = page.messages.find((message) => message.role === "assistant");
    expect(assistant?.status).toBe("complete");
    expect(assistant?.blocks).toEqual([{ type: "text", text: "Hello world" }]);
    const turnId = c.events[0]?.type === "turn.started" ? c.events[0].turnId : "";
    expect(getTurn(h.db, turnId)?.status).toBe("completed");
    h.db.close();
  });

  test("the repair case stores the authoritative final text", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const finalArgs = '{"text":"Right"}';
    const wrongReply = replyJson("Wrong");
    const fake = script(
      dir,
      "claude-repair",
      `
${printLines([messageStart(), toolStart(), toolDelta(wrongReply), blockStop()])}
${waitForFileCode(releaseFile)}
${printLines([assistantLine(), resultStructured([{ name: "send_message", arguments: finalArgs }])])}
`,
    );
    const h = runnerHarness(fake);
    let chatted = false;
    const c = collector(() => {
      if (chatted) return;
      chatted = true;
      writeFileSync(releaseFile, "go");
    });
    h.runner.start({ chat: h.chat, bot: h.bot, text: "hi", signal: new AbortController().signal, emit: c.emit });
    await c.finished;
    expect(chatted).toBe(true);
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    const assistant = page.messages.find((message) => message.role === "assistant");
    expect(assistant?.status).toBe("complete");
    expect(assistant?.blocks).toEqual([{ type: "text", text: "Right" }]);
    h.db.close();
  });

  test("a non-zero exit after deltas fails the message and turn with the classified code", async () => {
    const dir = temp();
    const releaseFile = join(dir.dir, "release");
    const fake = script(
      dir,
      "claude-fail",
      `
${printLines([messageStart(), toolStart(), toolDelta(replyJson("Partial")), blockStop()])}
${waitForFileCode(releaseFile)}
process.stderr.write("HTTP 429 rate limit");
process.exitCode = 1;
`,
    );
    const h = runnerHarness(fake);
    let chatted = false;
    const c = collector(() => {
      if (chatted) return;
      chatted = true;
      writeFileSync(releaseFile, "go");
    });
    h.runner.start({ chat: h.chat, bot: h.bot, text: "hi", signal: new AbortController().signal, emit: c.emit });
    await c.finished;
    expect(chatted).toBe(true);
    const failedMessage = c.events.find((event) => event.type === "message.failed");
    expect(failedMessage).toBeDefined();
    if (failedMessage?.type === "message.failed") {
      expect(failedMessage.message.status).toBe("failed");
      expect(failedMessage.message.blocks).toEqual([{ type: "text", text: "Partial" }]);
    }
    const last = c.events[c.events.length - 1];
    expect(last).toMatchObject({ type: "turn.failed", error: { code: "provider_rate_limited" } });
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    const assistant = page.messages.find((message) => message.role === "assistant");
    expect(assistant?.status).toBe("failed");
    h.db.close();
  });
});
