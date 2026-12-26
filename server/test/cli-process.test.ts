import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  readFileSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  buildChildEnv,
  createScratch,
  findCommand,
  startCommand,
  stopAllCommands,
  type CommandResult,
} from "../src/providers/cli/process.ts";
import {
  captureExists,
  createTempDir,
  fakeBunScript,
  readCapture,
  writeBashScript,
  writeBunScript,
  type TempDir,
} from "./support/fake-cli.ts";

const temps: TempDir[] = [];
const savedEnv: Record<string, string | undefined> = {};
const envKeys = [
  "TAPS_CHAT_API_KEY",
  "UNRELATED_SECRET",
  "MISTRAL_API_KEY",
  "TEST_FIXED",
  "CODEX_HOME",
  "LC_TEST",
  "XDG_TEST",
  "https_proxy",
];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

afterEach(() => {
  for (const key of envKeys) {
    if (savedEnv[key] === undefined) delete process.env[key];
    else process.env[key] = savedEnv[key];
  }
  for (const t of temps.splice(0)) t.cleanup();
});

function saveEnv(): void {
  for (const key of envKeys) {
    if (!(key in savedEnv)) savedEnv[key] = process.env[key];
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

async function waitFor(predicate: () => boolean, timeoutMs = 3000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() > deadline) throw new Error("timed out waiting");
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
}

describe("findCommand", () => {
  test("resolves absolute paths and bare names on PATH", () => {
    const dir = temp();
    const script = writeBunScript(dir.dir, "tool", "process.exit(0);");
    expect(findCommand(script, "")).toBe(script);
    expect(findCommand(join(dir.dir, "missing"), "")).toBeNull();

    const notExecutable = join(dir.dir, "not-exec");
    writeFileSync(notExecutable, "hello");
    expect(findCommand(notExecutable, "")).toBeNull();
    expect(findCommand(dir.dir, "")).toBeNull();

    const pathVar = ["", "relative/dir", dir.dir].join(":");
    expect(findCommand("tool", pathVar)).toBe(script);
    expect(findCommand("missing", pathVar)).toBeNull();
    expect(findCommand("relative/tool", pathVar)).toBeNull();
    expect(findCommand("tool", undefined)).toBeNull();
  });
});

describe("environment allowlist", () => {
  test("passes only the allowlist, config home, passEnv and fixed variables", () => {
    const env = buildChildEnv(
      { configHomeEnv: "CODEX_HOME", fixedEnv: { TEST_FIXED: "fixed", SHARED: "fixed" } },
      ["MISTRAL_API_KEY", "SHARED"],
      {
        HOME: "/home/u",
        PATH: "/usr/bin",
        LC_ALL: "C.UTF-8",
        XDG_CACHE_HOME: "/cache",
        HTTP_PROXY: "http://proxy",
        https_proxy: "http://proxy-ssl",
        CODEX_HOME: "/home/u/.codex",
        MISTRAL_API_KEY: "passed-key",
        TAPS_CHAT_API_KEY: "taps-key",
        UNRELATED_SECRET: "leak",
        SHARED: "from-source",
        IGNORED: "x",
      },
    );
    expect(env).toEqual({
      HOME: "/home/u",
      PATH: "/usr/bin",
      LC_ALL: "C.UTF-8",
      XDG_CACHE_HOME: "/cache",
      HTTP_PROXY: "http://proxy",
      https_proxy: "http://proxy-ssl",
      CODEX_HOME: "/home/u/.codex",
      MISTRAL_API_KEY: "passed-key",
      TEST_FIXED: "fixed",
      SHARED: "fixed",
    });
  });

  test("the child really receives the filtered environment", async () => {
    saveEnv();
    process.env["TAPS_CHAT_API_KEY"] = "taps-secret";
    process.env["UNRELATED_SECRET"] = "leak-secret";
    process.env["MISTRAL_API_KEY"] = "pass-me";
    process.env["CODEX_HOME"] = "/tmp/codex-home";
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const script = fakeBunScript(dir.dir, "fake", capturePath, "");
    const scratch = createScratch();
    const controller = new AbortController();
    const env = buildChildEnv({ configHomeEnv: "CODEX_HOME", fixedEnv: { VIBE_TEST: "1" } }, ["MISTRAL_API_KEY"]);
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env,
      stdinText: "",
      timeoutMs: 5000,
      signal: controller.signal,
      scratch,
      onLine: () => undefined,
    });
    const result = await handle.result;
    await handle.done;
    expect(result.kind).toBe("exited");
    const captured = readCapture(capturePath);
    expect(captured.cwdFiles).toEqual([]);
    expect(captured.env["TAPS_CHAT_API_KEY"]).toBeUndefined();
    expect(captured.env["UNRELATED_SECRET"]).toBeUndefined();
    expect(captured.env["MISTRAL_API_KEY"]).toBe("pass-me");
    expect(captured.env["CODEX_HOME"]).toBe("/tmp/codex-home");
    expect(captured.env["VIBE_TEST"]).toBe("1");
    expect(existsSync(scratch.dir)).toBe(false);
  });
});

describe("scratch directory and process lifecycle", () => {
  test("scratch directory has private modes and is always removed", () => {
    const scratch = createScratch();
    expect(scratch.dir.startsWith(join(tmpdir(), "taps-cli-"))).toBe(true);
    expect(statSync(scratch.dir).mode & 0o777).toBe(0o700);
    expect(statSync(scratch.workDir).mode & 0o777).toBe(0o700);
    expect(statSync(scratch.ioDir).mode & 0o777).toBe(0o700);
    const file = scratch.writeIoFile("system.txt", "hello");
    expect(statSync(file).mode & 0o777).toBe(0o600);
    scratch.remove();
    expect(existsSync(scratch.dir)).toBe(false);
    scratch.remove();
  });

  test("removes scratch after success, failure and spawn failure", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");

    const successScript = fakeBunScript(dir.dir, "ok", capturePath, "process.exit(0);");
    const scratch1 = createScratch();
    const ok = startCommand({
      file: successScript,
      args: [],
      cwd: scratch1.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: new AbortController().signal,
      scratch: scratch1,
      onLine: () => undefined,
    });
    const okResult = await ok.result;
    await ok.done;
    expect(okResult).toMatchObject({ kind: "exited", exitCode: 0 });
    expect(existsSync(scratch1.dir)).toBe(false);

    const failScript = fakeBunScript(dir.dir, "fail", capturePath, "process.stderr.write('boom'); process.exit(2);");
    const scratch2 = createScratch();
    const failed = startCommand({
      file: failScript,
      args: [],
      cwd: scratch2.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: new AbortController().signal,
      scratch: scratch2,
      onLine: () => undefined,
    });
    const failedResult = await failed.result;
    await failed.done;
    expect(failedResult.kind).toBe("exited");
    expect(failedResult.exitCode).toBe(2);
    expect(existsSync(scratch2.dir)).toBe(false);

    const badShebang = join(dir.dir, "bad-shebang");
    writeFileSync(badShebang, "#!/nonexistent/interpreter\n");
    chmodSync(badShebang, 0o755);
    const scratch3 = createScratch();
    const spawnFailed = startCommand({
      file: badShebang,
      args: [],
      cwd: scratch3.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: new AbortController().signal,
      scratch: scratch3,
      onLine: () => undefined,
    });
    const spawnResult = await spawnFailed.result;
    await spawnFailed.done;
    expect(spawnResult.kind).toBe("spawn_error");
    expect(existsSync(scratch3.dir)).toBe(false);
  });

  test("decodes multi-byte text split across chunks, CRLF, blank lines and a last line without newline", async () => {
    const dir = temp();
    const script = writeBunScript(
      dir.dir,
      "utf8",
      `
const buf = Buffer.from("a😀b\\r\\n\\r\\n" + JSON.stringify({ text: "😀" }) + "\\r\\n" + JSON.stringify({ last: true }));
const emoji = Buffer.from("😀");
const at = buf.indexOf(emoji) + 2;
process.stdout.write(buf.subarray(0, at));
setTimeout(() => process.stdout.write(buf.subarray(at)), 20);
`,
    );
    const scratch = createScratch();
    const lines: string[] = [];
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: new AbortController().signal,
      scratch,
      onLine: (line) => {
        lines.push(line);
      },
    });
    const result = await handle.result;
    await handle.done;
    expect(result.kind).toBe("exited");
    expect(lines).toHaveLength(3);
    expect(lines[0]).toBe("a😀b");
    expect(JSON.parse(lines[1] ?? "")).toEqual({ text: "😀" });
    expect(JSON.parse(lines[2] ?? "")).toEqual({ last: true });
    expect(existsSync(scratch.dir)).toBe(false);
  });

  test("timeout stops the child and removes scratch", async () => {
    const dir = temp();
    const leaderFile = join(dir.dir, "leader.pid");
    const script = writeBashScript(
      dir.dir,
      "slow",
      `echo $$ > ${JSON.stringify(leaderFile)}\nsleep 60 &\nwait\n`,
    );
    const scratch = createScratch();
    const started = Date.now();
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 120,
      signal: new AbortController().signal,
      scratch,
      onLine: () => undefined,
    });
    const result = await handle.result;
    await handle.done;
    expect(result.kind).toBe("timeout");
    expect(Date.now() - started).toBeLessThan(3000);
    expect(existsSync(scratch.dir)).toBe(false);
    const pid = Number(readFileSync(leaderFile, "utf8").trim());
    await waitFor(() => !processAlive(pid));
  });

  test("stdout over 4 MiB stops the command", async () => {
    const dir = temp();
    const script = writeBunScript(
      dir.dir,
      "flood",
      `process.stdout.write(Buffer.alloc(4 * 1024 * 1024 + 1024, 97)); setInterval(() => {}, 10000);`,
    );
    const scratch = createScratch();
    const started = Date.now();
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: new AbortController().signal,
      scratch,
      onLine: () => undefined,
    });
    const result = await handle.result;
    await handle.done;
    expect(result.stdoutLimitExceeded).toBe(true);
    expect(Date.now() - started).toBeLessThan(3000);
    expect(existsSync(scratch.dir)).toBe(false);
  });

  test("more than 4 MiB of partial lines passes", async () => {
    const dir = temp();
    const script = writeBunScript(
      dir.dir,
      "partial-flood",
      `
process.stdout.on("error", () => {});
const line = "P" + "x".repeat(1022) + "\\n";
for (let i = 0; i < 4200; i += 1) process.stdout.write(line);
`,
    );
    const scratch = createScratch();
    let lines = 0;
    let bytes = 0;
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 10_000,
      signal: new AbortController().signal,
      scratch,
      onLine: (line) => {
        lines += 1;
        bytes += Buffer.byteLength(line, "utf8") + 1;
        return { partial: true };
      },
    });
    const result = await handle.result;
    await handle.done;
    expect(result.kind).toBe("exited");
    expect(result.exitCode).toBe(0);
    expect(result.stdoutLimitExceeded).toBe(false);
    expect(lines).toBe(4200);
    expect(bytes).toBeGreaterThan(4 * 1024 * 1024);
    expect(existsSync(scratch.dir)).toBe(false);
  });

  test("more than 4 MiB of ordinary lines still fails when mixed with partial lines", async () => {
    const dir = temp();
    const script = writeBunScript(
      dir.dir,
      "mixed-flood",
      `
process.stdout.on("error", () => {});
const partial = "P" + "x".repeat(1022) + "\\n";
const ordinary = "O" + "x".repeat(1022) + "\\n";
for (let i = 0; i < 4200; i += 1) process.stdout.write(partial);
for (let i = 0; i < 4200; i += 1) process.stdout.write(ordinary);
`,
    );
    const scratch = createScratch();
    let partialBytes = 0;
    let ordinaryBytes = 0;
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 10_000,
      signal: new AbortController().signal,
      scratch,
      onLine: (line) => {
        if (line.startsWith("P")) {
          partialBytes += Buffer.byteLength(line, "utf8") + 1;
          return { partial: true };
        }
        ordinaryBytes += Buffer.byteLength(line, "utf8") + 1;
        return undefined;
      },
    });
    const result = await handle.result;
    await handle.done;
    expect(result.stdoutLimitExceeded).toBe(true);
    expect(partialBytes).toBe(4200 * 1024);
    expect(ordinaryBytes).toBeGreaterThan(0);
    expect(existsSync(scratch.dir)).toBe(false);
  });

  test("a grandchild holding stdout open does not hang the driver", async () => {
    const dir = temp();
    const pidFile = join(dir.dir, "grandchild.pid");
    const script = writeBashScript(
      dir.dir,
      "holder",
      `sleep 60 &\necho $! > ${JSON.stringify(pidFile)}\nprintf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"ok"}}'\nprintf '%s\\n' '{"type":"turn.completed"}'\nexit 0\n`,
    );
    const scratch = createScratch();
    const lines: string[] = [];
    const started = Date.now();
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: new AbortController().signal,
      scratch,
      onLine: (line) => {
        lines.push(line);
      },
    });
    const result = await handle.result;
    await handle.done;
    expect(result.kind).toBe("exited");
    expect(result.exitCode).toBe(0);
    expect(lines).toHaveLength(2);
    expect(Date.now() - started).toBeLessThan(1800);
    expect(existsSync(scratch.dir)).toBe(false);
    const pid = Number(readFileSync(pidFile, "utf8").trim());
    await waitFor(() => !processAlive(pid));
  });

  test("abort rejects promptly and kills a grandchild even when both ignore SIGTERM", async () => {
    const dir = temp();
    const leaderFile = join(dir.dir, "leader.pid");
    const grandchildFile = join(dir.dir, "grandchild.pid");
    const script = writeBashScript(
      dir.dir,
      "stubborn",
      `trap '' TERM\necho $$ > ${JSON.stringify(leaderFile)}\nsleep 60 &\necho $! > ${JSON.stringify(grandchildFile)}\nwait\n`,
    );
    const scratch = createScratch();
    const controller = new AbortController();
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 10_000,
      signal: controller.signal,
      scratch,
      onLine: () => undefined,
    });
    await waitFor(() => existsSync(leaderFile) && existsSync(grandchildFile));
    const leaderPid = Number(readFileSync(leaderFile, "utf8").trim());
    const grandchildPid = Number(readFileSync(grandchildFile, "utf8").trim());
    const reason = new Error("stop-now");
    const abortedAt = Date.now();
    controller.abort(reason);
    const result: CommandResult = await handle.result;
    expect(result.kind).toBe("aborted");
    expect(Date.now() - abortedAt).toBeLessThan(1200);
    expect(processAlive(leaderPid)).toBe(true);
    await handle.done;
    expect(existsSync(scratch.dir)).toBe(false);
    await waitFor(() => !processAlive(leaderPid) && !processAlive(grandchildPid), 4000);
  });

  test("an already aborted signal spawns nothing", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const script = fakeBunScript(dir.dir, "never", capturePath, "process.exit(0);");
    const scratch = createScratch();
    const controller = new AbortController();
    controller.abort(new Error("early"));
    const handle = startCommand({
      file: script,
      args: [],
      cwd: scratch.workDir,
      env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
      stdinText: "",
      timeoutMs: 5000,
      signal: controller.signal,
      scratch,
      onLine: () => undefined,
    });
    const result = await handle.result;
    await handle.done;
    expect(result.kind).toBe("aborted");
    expect(captureExists(capturePath)).toBe(false);
    expect(existsSync(scratch.dir)).toBe(false);
  });

  test("stopAllCommands stops every running child and removes its scratch", async () => {
    const dir = temp();
    const pids: string[] = [];
    const handles: Array<{ done: Promise<void>; scratchDir: string }> = [];
    for (let i = 0; i < 2; i += 1) {
      const pidFile = join(dir.dir, `pid-${i}`);
      pids.push(pidFile);
      const script = writeBashScript(dir.dir, `sleeper-${i}`, `echo $$ > ${JSON.stringify(pidFile)}\nsleep 60 &\nwait\n`);
      const scratch = createScratch();
      const handle = startCommand({
        file: script,
        args: [],
        cwd: scratch.workDir,
        env: { PATH: process.env["PATH"] ?? "/usr/bin:/bin" },
        stdinText: "",
        timeoutMs: 10_000,
        signal: new AbortController().signal,
        scratch,
        onLine: () => undefined,
      });
      handles.push({ done: handle.done, scratchDir: scratch.dir });
    }
    await waitFor(() => pids.every((file) => existsSync(file)));
    const pidNumbers = pids.map((file) => Number(readFileSync(file, "utf8").trim()));
    const started = Date.now();
    await stopAllCommands();
    expect(Date.now() - started).toBeLessThan(2500);
    for (const handle of handles) {
      await handle.done;
      expect(existsSync(handle.scratchDir)).toBe(false);
    }
    await waitFor(() => pidNumbers.every((pid) => !processAlive(pid)));
    await stopAllCommands();
  });
});
