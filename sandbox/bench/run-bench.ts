import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { estimateTokenCount } from "./atspi-normalizer.ts";
import { runLiveBenchmark, type LiveBenchmarkOptions } from "./live-driver.ts";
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
  readonly artifactsDir: string | undefined;
}

function parseArgs(argv: readonly string[]): CliOptions {
  let mode: RunMode = "dry-run";
  let json = false;
  let artifactsDir: string | undefined;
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
    } else if (arg === "--artifacts-dir") {
      const value = argv[index + 1];
      if (value === undefined) throw new Error("--artifacts-dir requires a path");
      index += 1;
      artifactsDir = value;
    } else if (arg !== undefined && arg.startsWith("--artifacts-dir=")) {
      artifactsDir = arg.slice("--artifacts-dir=".length);
    } else if (arg === "--help" || arg === "-h") {
      console.log(
        "Usage: bun run bench/run-bench.ts [--mode dry-run|live] [--json] [--artifacts-dir <path>]",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg ?? ""}`);
    }
  }
  if (artifactsDir === undefined || artifactsDir.trim() === "") {
    const envDir = process.env["TAPS_BENCH_ARTIFACTS_DIR"]?.trim();
    artifactsDir = envDir === undefined || envDir === "" ? undefined : envDir;
  }
  return { mode, json, artifactsDir };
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

async function runDryRun(options: CliOptions): Promise<void> {
  const { server, baseUrl } = startFixtureServer();
  let results: TaskResult[] = [];
  const notes: string[] = [];
  try {
    const htmlByFixture = await validateFixtures(baseUrl);
    results = buildDryRunResults(htmlByFixture);
    notes.push(
      "dry-run validates all fixtures on loopback and uses deterministic synthetic metrics; no live browser capture was performed.",
    );
  } finally {
    await server.stop(true);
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

async function runLive(options: CliOptions): Promise<void> {
  const liveOptions: LiveBenchmarkOptions = {
    fixtureDir,
    ...(options.artifactsDir !== undefined ? { artifactsDir: options.artifactsDir } : {}),
  };
  const outcome = await runLiveBenchmark(liveOptions);
  const report: BenchmarkReport = {
    generatedAt: new Date().toISOString(),
    summaries: summarizeResults(outcome.results),
    results: outcome.results,
    notes: [
      "live mode is driven by a scripted hybrid AT-SPI2 + xdotool + screenshot driver, not a model; outputTokens is 0 for every fixture.",
    ],
  };
  const markdown = renderMarkdownReport(report);
  if (options.artifactsDir !== undefined) {
    mkdirSync(options.artifactsDir, { recursive: true });
    writeFileSync(
      join(options.artifactsDir, "benchmark-report.json"),
      `${JSON.stringify(report, null, 2)}\n`,
      "utf8",
    );
    writeFileSync(join(options.artifactsDir, "benchmark-report.md"), markdown, "utf8");
  }
  if (options.json) {
    console.log(JSON.stringify(report, null, 2));
  } else {
    console.log(markdown);
    console.log("BENCHMARK_JSON_BEGIN");
    console.log(JSON.stringify(report, null, 2));
    console.log("BENCHMARK_JSON_END");
  }
  if (!outcome.allPassed) {
    process.exitCode = 1;
  }
}

async function main(): Promise<void> {
  const options = parseArgs(process.argv.slice(2));
  if (options.mode === "dry-run") {
    await runDryRun(options);
  } else {
    await runLive(options);
  }
}

main().catch((error: unknown) => {
  console.error(`run-bench: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
});
