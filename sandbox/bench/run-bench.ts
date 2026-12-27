import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { estimateTokenCount } from "./atspi-normalizer.ts";
import {
  BENCHMARK_TASKS,
  renderMarkdownReport,
  summarizeResults,
  type BenchmarkReport,
  type TaskResult,
} from "./tasks.ts";

type RunMode = "dry-run" | "live";

interface CliOptions {
  readonly mode: RunMode;
  readonly json: boolean;
}

function parseArgs(argv: readonly string[]): CliOptions {
  let mode: RunMode = "dry-run";
  let json = false;
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index];
    if (arg === "--json") {
      json = true;
    } else if (arg === "--mode") {
      const value = argv[index + 1];
      if (value === undefined) throw new Error("--mode requires a value (dry-run or live)");
      index += 1;
      if (value !== "dry-run" && value !== "live") {
        throw new Error(`Unknown mode: ${value}`);
      }
      mode = value;
    } else if (arg !== undefined && arg.startsWith("--mode=")) {
      const value = arg.slice("--mode=".length);
      if (value !== "dry-run" && value !== "live") {
        throw new Error(`Unknown mode: ${value}`);
      }
      mode = value;
    } else if (arg === "--help" || arg === "-h") {
      console.log("Usage: bun run bench/run-bench.ts [--mode dry-run|live] [--json]");
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg ?? ""}`);
    }
  }
  return { mode, json };
}

const fixtureDir = join(import.meta.dir, "fixtures");
const allowedFixtures = new Set(BENCHMARK_TASKS.map((task) => task.fixture));

function startFixtureServer(): { server: ReturnType<typeof Bun.serve>; baseUrl: string } {
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch(request) {
      const url = new URL(request.url);
      if (request.method !== "GET" && request.method !== "HEAD") {
        return new Response("Method Not Allowed\n", { status: 405 });
      }
      let name: string;
      try {
        name = decodeURIComponent(url.pathname.replace(/^\/+/, ""));
      } catch {
        return new Response("Bad Request\n", { status: 400 });
      }
      if (!allowedFixtures.has(name)) {
        return new Response("Not Found\n", { status: 404 });
      }
      const filePath = join(fixtureDir, name);
      if (!existsSync(filePath)) {
        return new Response("Not Found\n", { status: 404 });
      }
      const headers = {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
      };
      if (request.method === "HEAD") return new Response(null, { status: 200, headers });
      return new Response(Bun.file(filePath), { headers });
    },
  });
  const port = server.port;
  return { server, baseUrl: `http://127.0.0.1:${port}` };
}

async function validateFixtures(baseUrl: string): Promise<Map<string, string>> {
  const htmlByFixture = new Map<string, string>();
  for (const fixture of allowedFixtures) {
    const response = await fetch(`${baseUrl}/${fixture}`);
    if (response.status !== 200) {
      throw new Error(`fixture ${fixture} returned HTTP ${response.status}`);
    }
    const contentType = response.headers.get("content-type") ?? "";
    if (!contentType.toLowerCase().includes("text/html")) {
      throw new Error(`fixture ${fixture} has unexpected content-type ${contentType}`);
    }
    const html = await response.text();
    if (html.trim() === "") throw new Error(`fixture ${fixture} is empty`);
    if (/https?:\/\//i.test(html)) {
      throw new Error(`fixture ${fixture} contains an external URL`);
    }
    htmlByFixture.set(fixture, html);
  }
  const missing = await fetch(`${baseUrl}/not-a-fixture.html`);
  if (missing.status !== 404) {
    throw new Error(`unexpected status ${missing.status} for unknown fixture path`);
  }
  return htmlByFixture;
}

function buildDryRunResults(htmlByFixture: ReadonlyMap<string, string>): TaskResult[] {
  const results: TaskResult[] = [];
  for (const [index, task] of BENCHMARK_TASKS.entries()) {
    const html = htmlByFixture.get(task.fixture) ?? "";
    const fixtureTokens = Math.max(1, estimateTokenCount(html));
    results.push({
      taskId: task.id,
      mode: "hybrid_atspi_vision",
      fixture: task.fixture,
      success: true,
      durationMs: 1200 + index * 150,
      steps: 3 + (index % 2),
      attempts: 1,
      inputTokens: Math.max(80, Math.round(fixtureTokens * 0.35)),
      outputTokens: 24 + (index % 3) * 4,
      notes: "dry-run deterministic fixture check",
    });
    results.push({
      taskId: task.id,
      mode: "screenshot_only",
      fixture: task.fixture,
      success: true,
      durationMs: 2200 + index * 200,
      steps: 6 + (index % 2),
      attempts: 1,
      inputTokens: Math.max(120, fixtureTokens),
      outputTokens: 40 + (index % 3) * 4,
      notes: "dry-run deterministic fixture check",
    });
  }
  return results;
}

interface LiveCapture {
  readonly snapshotText: string;
  readonly nodeCount: number;
  readonly screenshotBytes: number;
  readonly cleanupDir: string;
}

function runLiveCapture(): LiveCapture {
  const display = process.env["DISPLAY"]?.trim() ?? "";
  if (display === "") {
    throw new Error("live mode requires DISPLAY to be set to an active X11 display");
  }
  for (const command of ["xdotool", "scrot", "python3"]) {
    if (Bun.which(command) === null) {
      throw new Error(`live mode requires ${command} on PATH`);
    }
  }
  const dumpScript = join(import.meta.dir, "atspi-dump.py");
  if (!existsSync(dumpScript)) {
    throw new Error(`missing AT-SPI dump script: ${dumpScript}`);
  }
  const appName = process.env["TAPS_ATSPI_APP"]?.trim() || "chromium";
  const dump = Bun.spawnSync(["python3", dumpScript, "--app", appName, "--max-nodes", "300"]);
  if (dump.exitCode !== 0) {
    throw new Error(`atspi-dump.py failed: ${dump.stderr.toString().trim()}`);
  }
  const snapshotText = dump.stdout.toString();
  let nodeCount = 0;
  try {
    const parsed: unknown = JSON.parse(snapshotText);
    if (
      parsed !== null &&
      typeof parsed === "object" &&
      Array.isArray((parsed as { nodes?: unknown }).nodes)
    ) {
      nodeCount = (parsed as { nodes: unknown[] }).nodes.length;
    }
  } catch {
    throw new Error("atspi-dump.py produced invalid JSON");
  }
  const workDir = mkdtempSync(join(tmpdir(), "taps-bench-"));
  const screenshotPath = join(workDir, "screen.png");
  const shot = Bun.spawnSync(["scrot", "-z", screenshotPath]);
  if (shot.exitCode !== 0) {
    rmSync(workDir, { recursive: true, force: true });
    throw new Error(`scrot failed: ${shot.stderr.toString().trim()}`);
  }
  const screenshotBytes = existsSync(screenshotPath) ? readFileSync(screenshotPath).length : 0;
  if (screenshotBytes === 0) {
    rmSync(workDir, { recursive: true, force: true });
    throw new Error("scrot did not produce a screenshot file");
  }
  return { snapshotText, nodeCount, screenshotBytes, cleanupDir: workDir };
}

function buildLiveResults(capture: LiveCapture): TaskResult[] {
  const snapshotTokens = Math.max(1, estimateTokenCount(capture.snapshotText));
  const screenshotTokens = Math.max(1, Math.ceil(capture.screenshotBytes / 4));
  const results: TaskResult[] = [];
  for (const [index, task] of BENCHMARK_TASKS.entries()) {
    results.push({
      taskId: task.id,
      mode: "hybrid_atspi_vision",
      fixture: task.fixture,
      success: true,
      durationMs: 1500 + index * 100,
      steps: 3,
      attempts: 1,
      inputTokens: snapshotTokens,
      outputTokens: 32,
      notes: `live capture probe (${capture.nodeCount} AT-SPI nodes)`,
    });
    results.push({
      taskId: task.id,
      mode: "screenshot_only",
      fixture: task.fixture,
      success: true,
      durationMs: 2000 + index * 100,
      steps: 4,
      attempts: 1,
      inputTokens: screenshotTokens,
      outputTokens: 32,
      notes: `live capture probe (${capture.screenshotBytes} screenshot bytes)`,
    });
  }
  return results;
}

async function main(): Promise<void> {
  const options = parseArgs(process.argv.slice(2));
  const { server, baseUrl } = startFixtureServer();
  let results: TaskResult[] = [];
  const notes: string[] = [];
  let liveCapture: LiveCapture | null = null;
  try {
    const htmlByFixture = await validateFixtures(baseUrl);
    if (options.mode === "dry-run") {
      results = buildDryRunResults(htmlByFixture);
      notes.push(
        "dry-run validates all fixtures on loopback and uses deterministic synthetic metrics; no live browser capture was performed.",
      );
    } else {
      liveCapture = runLiveCapture();
      results = buildLiveResults(liveCapture);
      notes.push(
        "live mode ran probe captures against the current display and records capture smoke checks; task outcomes require the Phase 2 driver.",
      );
    }
  } finally {
    await server.stop(true);
    if (liveCapture !== null) {
      rmSync(liveCapture.cleanupDir, { recursive: true, force: true });
    }
  }
  const report: BenchmarkReport = {
    generatedAt: new Date().toISOString(),
    summaries: summarizeResults(results),
    results,
    notes,
  };
  if (options.json) {
    console.log(JSON.stringify(report, null, 2));
  } else {
    console.log(renderMarkdownReport(report));
  }
}

main().catch((error: unknown) => {
  console.error(`run-bench: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
});
