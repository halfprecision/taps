import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { ProviderDetector } from "../src/providers/detect.ts";
import { createTempDir, writeBunScript, type TempDir } from "./support/fake-cli.ts";

const temps: TempDir[] = [];
const servers: Server<undefined>[] = [];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

async function closedBaseUrl(): Promise<string> {
  const server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: () => new Response("{}") });
  const port = server.port;
  await server.stop(true);
  return `http://127.0.0.1:${port}/v1`;
}

async function withPath<T>(dir: string, fn: () => Promise<T>): Promise<T> {
  const oldPath = process.env["PATH"];
  process.env["PATH"] = dir;
  try {
    return await fn();
  } finally {
    if (oldPath === undefined) delete process.env["PATH"];
    else process.env["PATH"] = oldPath;
  }
}

afterEach(async () => {
  for (const server of servers.splice(0)) await server.stop(true);
  for (const t of temps.splice(0)) t.cleanup();
});

function claudeScript(payload: string): string {
  return `process.stdout.write(${JSON.stringify(`${payload}\n`)});`;
}

describe("provider detection", () => {
  test("claude reads only loggedIn, omits account fields and returns fixed models", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    writeBunScript(
      dir.dir,
      "claude",
      claudeScript(JSON.stringify({ loggedIn: true, email: "secret@example.com", orgName: "Secret Org", plan: "pro" })),
    );
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl, commandTimeoutMs: 2000 });
      const entries = await detector.detect();
      expect(entries).toHaveLength(1);
      const entry = entries[0];
      expect(entry).toEqual({
        id: "claude-cli",
        kind: "claude-cli",
        preset: null,
        name: "Claude",
        baseUrl: null,
        state: "ready",
        reason: null,
        message: null,
        models: [
          { id: "sonnet", name: "Claude Sonnet" },
          { id: "opus", name: "Claude Opus" },
          { id: "haiku", name: "Claude Haiku" },
        ],
        suggestedModel: "sonnet",
      });
      const text = JSON.stringify(entry);
      expect(text).not.toContain("secret@example.com");
      expect(text).not.toContain("Secret Org");
      expect(text).not.toContain("pro");

      writeBunScript(dir.dir, "claude", claudeScript(JSON.stringify({ loggedIn: false, email: "secret@example.com" })));
      const signedOut = await detector.inspectCli("claude-cli");
      expect(signedOut).toMatchObject({
        state: "needs_step",
        reason: "signed_out",
        message: "Not signed in on the server.",
        suggestedModel: "sonnet",
      });
      expect(JSON.stringify(signedOut)).not.toContain("secret@example.com");

      writeBunScript(dir.dir, "claude", 'process.stdout.write("not json\\n");');
      const garbage = await detector.inspectCli("claude-cli");
      expect(garbage).toMatchObject({ state: "unverified", reason: null, message: null });
    });
  });

  test("claude timeout is unverified and leaves no process behind", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    const pidPath = join(dir.dir, "pid.txt");
    writeBunScript(
      dir.dir,
      "claude",
      `import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(pidPath)}, String(process.pid));
setInterval(() => {}, 1000);`,
    );
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl, commandTimeoutMs: 200 });
      const started = Date.now();
      const entry = await detector.inspectCli("claude-cli");
      expect(Date.now() - started).toBeLessThan(4000);
      expect(entry).toMatchObject({ state: "unverified", reason: null, message: null });
      const pid = Number(readFileSync(pidPath, "utf8"));
      expect(Number.isInteger(pid) && pid > 0).toBe(true);
      let alive = true;
      try {
        process.kill(pid, 0);
      } catch {
        alive = false;
      }
      expect(alive).toBe(false);
    });
  });

  test("CLI switch off reports not_allowed and starts no program", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    const markers = [join(dir.dir, "claude-ran"), join(dir.dir, "codex-ran"), join(dir.dir, "vibe-ran")];
    const markerScript = (marker: string, output = "{}") =>
      `import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(marker)}, "ran");
process.stdout.write(${JSON.stringify(`${output}\n`)});`;
    writeBunScript(dir.dir, "claude", markerScript(markers[0] ?? ""));
    writeBunScript(dir.dir, "codex", markerScript(markers[1] ?? ""));
    writeBunScript(dir.dir, "vibe", markerScript(markers[2] ?? ""));
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: false, readonly: false, ollamaBaseUrl, commandTimeoutMs: 2000 });
      const entries = await detector.detect();
      expect(entries.map((entry) => entry.id)).toEqual(["claude-cli", "codex-cli", "vibe-cli"]);
      for (const entry of entries) {
        expect(entry.state).toBe("not_allowed");
        expect(entry.reason).toBe("cli_disabled");
        expect(entry.message).toBe("Command-line providers are turned off on this server.");
        expect(entry.models).toEqual([]);
        expect(entry.suggestedModel).toBeNull();
      }
      for (const marker of markers) expect(existsSync(marker)).toBe(false);
      const claude = await detector.inspectCli("claude-cli");
      expect(claude?.state).toBe("not_allowed");
      expect(existsSync(markers[0] ?? "")).toBe(false);
    });
  });

  test("codex login and model listing states", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    const modePath = join(dir.dir, "mode.txt");
    writeBunScript(
      dir.dir,
      "codex",
      `import { readFileSync } from "node:fs";
const mode = readFileSync(${JSON.stringify(modePath)}, "utf8").trim();
const args = process.argv.slice(2);
if (args[0] === "login" && args[1] === "status") {
  if (mode === "timeout") { setInterval(() => {}, 1000); await new Promise(() => {}); } else { process.exit(mode === "signed-out" ? 1 : 0); }
}
if (args[0] === "debug" && args[1] === "models") {
  if (mode === "debug-fail") process.exit(1);
  if (mode === "debug-bad") { process.stdout.write("not json\\n"); process.exit(0); }
  process.stdout.write(JSON.stringify({ models: [
    { slug: "gpt-5", display_name: "GPT 5", visibility: "list" },
    { slug: "hidden", display_name: "Hidden", visibility: "hide" },
    { slug: "gpt-4", display_name: "GPT 4", visibility: "list" },
  ] }) + "\\n");
  process.exit(0);
}
process.exit(1);`,
    );
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl, commandTimeoutMs: 200 });
      writeFileSync(modePath, "ready");
      expect(await detector.inspectCli("codex-cli")).toMatchObject({
        id: "codex-cli",
        kind: "codex-cli",
        preset: null,
        name: "Codex",
        baseUrl: null,
        state: "ready",
        reason: null,
        message: null,
        models: [
          { id: "gpt-5", name: "GPT 5" },
          { id: "gpt-4", name: "GPT 4" },
        ],
        suggestedModel: "gpt-5",
      });

      writeFileSync(modePath, "debug-fail");
      expect(await detector.inspectCli("codex-cli")).toMatchObject({
        state: "ready",
        models: [],
        suggestedModel: null,
      });

      writeFileSync(modePath, "debug-bad");
      expect(await detector.inspectCli("codex-cli")).toMatchObject({
        state: "ready",
        models: [],
        suggestedModel: null,
      });

      writeFileSync(modePath, "signed-out");
      expect(await detector.inspectCli("codex-cli")).toMatchObject({
        state: "needs_step",
        reason: "signed_out",
        message: "Not signed in on the server.",
        models: [],
        suggestedModel: null,
      });

      writeFileSync(modePath, "timeout");
      const started = Date.now();
      expect(await detector.inspectCli("codex-cli")).toMatchObject({ state: "unverified", reason: null, message: null });
      expect(Date.now() - started).toBeLessThan(4000);
    });
  });

  test("vibe and vibe-acp are detected without ever starting them", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    const vibeMarker = join(dir.dir, "vibe-ran");
    const acpMarker = join(dir.dir, "acp-ran");
    const markerScript = (marker: string) =>
      `import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(marker)}, "ran");`;
    writeBunScript(dir.dir, "vibe", markerScript(vibeMarker));
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl });
      expect(await detector.inspectCli("vibe-cli")).toMatchObject({
        id: "vibe-cli",
        kind: "vibe-cli",
        preset: null,
        name: "Mistral Vibe",
        baseUrl: null,
        state: "unverified",
        reason: null,
        message: null,
        models: [],
        suggestedModel: null,
      });
      expect(existsSync(vibeMarker)).toBe(false);
    });

    rmSync(join(dir.dir, "vibe"), { force: true });
    writeBunScript(dir.dir, "vibe-acp", markerScript(acpMarker));
    await withPath(dir.dir, async () => {
      const allowed = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl });
      expect(await allowed.inspectCli("vibe-cli")).toMatchObject({
        state: "needs_step",
        reason: "command_missing",
        message: "Only the editor version is installed. The vibe command is missing on the server.",
        models: [],
        suggestedModel: null,
      });
      expect(existsSync(acpMarker)).toBe(false);
      const disabled = new ProviderDetector({ allowCli: false, readonly: false, ollamaBaseUrl });
      expect(await disabled.inspectCli("vibe-cli")).toMatchObject({
        state: "not_allowed",
        reason: "cli_disabled",
        message: "Command-line providers are turned off on this server.",
      });
      expect(existsSync(acpMarker)).toBe(false);
    });

    rmSync(join(dir.dir, "vibe-acp"), { force: true });
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl });
      expect(await detector.inspectCli("vibe-cli")).toBeNull();
      expect(await detector.inspectCli("claude-cli")).toBeNull();
    });
  });

  test("ollama reports ready, no models, and is left out on errors", async () => {
    const dir = temp();
    let mode: "ready" | "empty" | "error" | "hang" = "ready";
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(request) {
        if (new URL(request.url).pathname === "/v1/models") {
          if (mode === "ready") {
            return Response.json({ data: [{ id: "llama3", display_name: "Llama 3" }, { id: "text-embedding-3" }] });
          }
          if (mode === "empty") return Response.json({ data: [] });
          if (mode === "error") return new Response("bad", { status: 500 });
          if (mode === "hang") {
            await new Promise<void>((resolve) => {
              request.signal.addEventListener("abort", () => resolve());
            });
          }
        }
        return new Response("not found", { status: 404 });
      },
    });
    servers.push(server);
    const ollamaBaseUrl = `http://127.0.0.1:${server.port}/v1`;
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: false, readonly: false, ollamaBaseUrl });
      const ready = await detector.detect();
      expect(ready).toEqual([
        {
          id: "ollama",
          kind: "chat-completions",
          preset: "ollama",
          name: "Ollama",
          baseUrl: ollamaBaseUrl,
          state: "ready",
          reason: null,
          message: null,
          models: [{ id: "llama3", name: "Llama 3" }],
          suggestedModel: "llama3",
        },
      ]);

      mode = "empty";
      const empty = await new ProviderDetector({ allowCli: false, readonly: false, ollamaBaseUrl }).detect();
      expect(empty).toEqual([
        {
          id: "ollama",
          kind: "chat-completions",
          preset: "ollama",
          name: "Ollama",
          baseUrl: ollamaBaseUrl,
          state: "needs_step",
          reason: "no_models",
          message: "Ollama has no models yet.",
          models: [],
          suggestedModel: null,
        },
      ]);

      mode = "error";
      expect(await new ProviderDetector({ allowCli: false, readonly: false, ollamaBaseUrl }).detect()).toEqual([]);

      mode = "hang";
      const started = Date.now();
      expect(await new ProviderDetector({ allowCli: false, readonly: false, ollamaBaseUrl }).detect()).toEqual([]);
      expect(Date.now() - started).toBeLessThan(3000);
    });

    const closed = await closedBaseUrl();
    await withPath(dir.dir, async () => {
      expect(await new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl: closed }).detect()).toEqual([]);
    });
  });

  test("detect shares one run, caches 15 seconds and stays empty in read-only mode", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    const countPath = join(dir.dir, "count.txt");
    const markerPath = join(dir.dir, "started.txt");
    writeBunScript(
      dir.dir,
      "claude",
      `import { appendFileSync, writeFileSync } from "node:fs";
appendFileSync(${JSON.stringify(countPath)}, "x\\n");
writeFileSync(${JSON.stringify(markerPath)}, "x");
process.stdout.write(JSON.stringify({ loggedIn: true }) + "\\n");`,
    );
    await withPath(dir.dir, async () => {
      const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl, commandTimeoutMs: 2000 });
      const first = await Promise.all([detector.detect(), detector.detect(), detector.detect()]);
      expect(first[0]?.map((entry) => entry.id)).toEqual(["claude-cli"]);
      expect(readFileSync(countPath, "utf8").trim().split("\n")).toHaveLength(1);
      await detector.detect();
      expect(readFileSync(countPath, "utf8").trim().split("\n")).toHaveLength(1);

      const readonlyDetector = new ProviderDetector({
        allowCli: true,
        readonly: true,
        ollamaBaseUrl,
        commandTimeoutMs: 2000,
      });
      expect(await readonlyDetector.detect()).toEqual([]);
      expect(readFileSync(countPath, "utf8").trim().split("\n")).toHaveLength(1);
      rmSync(countPath);
      rmSync(markerPath);
      expect(await readonlyDetector.detect()).toEqual([]);
      expect(existsSync(countPath)).toBe(false);
      expect(existsSync(markerPath)).toBe(false);
    });
  });

  test("claude runs with its config home environment and empty stdin", async () => {
    const dir = temp();
    const ollamaBaseUrl = await closedBaseUrl();
    const outPath = join(dir.dir, "out.json");
    const configHome = join(dir.dir, "claude-home");
    writeBunScript(
      dir.dir,
      "claude",
      `import { readFileSync, writeFileSync } from "node:fs";
let stdin = "";
try { stdin = readFileSync(0, "utf8"); } catch {}
writeFileSync(${JSON.stringify(outPath)}, JSON.stringify({
  configDir: process.env.CLAUDE_CONFIG_DIR ?? null,
  stdin,
  taps: Object.keys(process.env).filter((name) => name.startsWith("TAPS_")),
}));
process.stdout.write(JSON.stringify({ loggedIn: true }) + "\\n");`,
    );
    const old = process.env["CLAUDE_CONFIG_DIR"];
    const oldTaps = process.env["TAPS_TEST_SECRET"];
    process.env["CLAUDE_CONFIG_DIR"] = configHome;
    process.env["TAPS_TEST_SECRET"] = "secret";
    try {
      await withPath(dir.dir, async () => {
        const detector = new ProviderDetector({ allowCli: true, readonly: false, ollamaBaseUrl, commandTimeoutMs: 2000 });
        expect((await detector.inspectCli("claude-cli"))?.state).toBe("ready");
      });
      const out = JSON.parse(readFileSync(outPath, "utf8")) as { configDir: string; stdin: string; taps: string[] };
      expect(out.configDir).toBe(configHome);
      expect(out.stdin).toBe("");
      expect(out.taps).toEqual([]);
    } finally {
      if (old === undefined) delete process.env["CLAUDE_CONFIG_DIR"];
      else process.env["CLAUDE_CONFIG_DIR"] = old;
      if (oldTaps === undefined) delete process.env["TAPS_TEST_SECRET"];
      else process.env["TAPS_TEST_SECRET"] = oldTaps;
    }
  });
});
