import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export interface TempDir {
  readonly dir: string;
  cleanup(): void;
}

export function createTempDir(): TempDir {
  const dir = mkdtempSync(join(tmpdir(), "taps-test-"));
  return {
    dir,
    cleanup(): void {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {
        // Best effort.
      }
    },
  };
}

export function writeBunScript(dir: string, name: string, body: string): string {
  const path = join(dir, name);
  const source = `#!${process.execPath}\n${body}`;
  writeFileSync(path, source, { mode: 0o755 });
  chmodSync(path, 0o755);
  return path;
}

export function writeBashScript(dir: string, name: string, body: string): string {
  const path = join(dir, name);
  writeFileSync(path, `#!/usr/bin/env bash\n${body}`, { mode: 0o755 });
  chmodSync(path, 0o755);
  return path;
}

export interface CapturedCall {
  readonly args: string[];
  readonly stdin: string;
  readonly cwd: string;
  readonly cwdFiles: string[];
  readonly env: Record<string, string>;
  readonly system: string | null;
  readonly systemMode: number | null;
  readonly schema: string | null;
  readonly schemaMode: number | null;
  readonly scratchDir: string;
}

const CAPTURE_PRELUDE = `
import { readFileSync, writeFileSync, readdirSync, statSync } from "node:fs";
import { dirname } from "node:path";
const capturePath = __CAPTURE__;
const args = process.argv.slice(2);
let stdin = "";
try { stdin = readFileSync(0, "utf8"); } catch {}
const valueAfter = (flag) => { const i = args.indexOf(flag); return i >= 0 ? args[i + 1] ?? null : null; };
let systemPath = valueAfter("--system-prompt-file");
if (systemPath === null) {
  const raw = args.find((a) => a.startsWith("model_instructions_file="));
  if (raw !== undefined) {
    try { systemPath = JSON.parse(raw.slice(raw.indexOf("=") + 1)); } catch {}
  }
}
let schema = valueAfter("--json-schema");
if (schema === null) {
  const schemaPath = valueAfter("--output-schema");
  if (schemaPath !== null && schemaPath !== undefined) schema = readFileSync(schemaPath, "utf8");
}
const cwd = process.cwd();
writeFileSync(capturePath, JSON.stringify({
  args,
  stdin,
  cwd,
  cwdFiles: readdirSync(cwd),
  env: process.env,
  system: systemPath === null || systemPath === undefined ? null : readFileSync(systemPath, "utf8"),
  systemMode: systemPath === null || systemPath === undefined ? null : statSync(systemPath).mode & 0o777,
  schema,
  schemaMode: (() => {
    const schemaPath = valueAfter("--output-schema");
    return schemaPath === null || schemaPath === undefined ? null : statSync(schemaPath).mode & 0o777;
  })(),
  scratchDir: dirname(cwd),
}));
`;

export function fakeBunScript(dir: string, name: string, capturePath: string, body: string): string {
  const prelude = CAPTURE_PRELUDE.replace("__CAPTURE__", JSON.stringify(capturePath));
  return writeBunScript(dir, name, `${prelude}\n${body}`);
}

export function readCapture(path: string): CapturedCall {
  return JSON.parse(readFileSync(path, "utf8")) as CapturedCall;
}

export function captureExists(path: string): boolean {
  return existsSync(path);
}

/** Prints the given lines, each followed by a newline, asynchronously enough to flush. */
export function printLines(lines: readonly string[]): string {
  return lines.map((line) => `process.stdout.write(${JSON.stringify(`${line}\n`)});`).join("\n");
}

/** Script code that blocks until the given file exists, polling every 10 ms and failing after about 10 s. */
export function waitForFileCode(path: string): string {
  return `{
  const { existsSync: __waitExists } = require("node:fs");
  const __waitPath = ${JSON.stringify(path)};
  const __waitDeadline = Date.now() + 10000;
  while (!__waitExists(__waitPath)) {
    if (Date.now() > __waitDeadline) process.exit(1);
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
  }
}`;
}
