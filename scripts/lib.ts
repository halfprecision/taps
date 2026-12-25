import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

export interface Finding {
  readonly file: string;
  readonly line: number;
  readonly rule: string;
}

export function git(args: readonly string[]): string {
  return execFileSync("git", [...args], { encoding: "utf8", maxBuffer: 256 * 1024 * 1024 });
}

/** Files tracked by git, minus binary files and lockfiles. */
export function trackedTextFiles(): string[] {
  return git(["ls-files", "-z"])
    .split("\0")
    .filter((file) => file !== "" && !file.endsWith("bun.lock") && !file.endsWith(".png") && !file.endsWith(".jpg"));
}

export function readTextFile(file: string): string | null {
  try {
    const buffer = readFileSync(file);
    if (buffer.includes(0)) return null;
    return buffer.toString("utf8");
  } catch {
    return null;
  }
}

export function lineOf(text: string, index: number): number {
  let line = 1;
  for (let i = 0; i < index; i++) if (text.charCodeAt(i) === 10) line++;
  return line;
}

export function fromCodes(codes: readonly number[]): string {
  return String.fromCodePoint(...codes);
}

export function report(name: string, findings: readonly Finding[]): number {
  if (findings.length === 0) {
    console.log(`${name}: clean`);
    return 0;
  }
  for (const finding of findings) {
    console.error(`${finding.file}:${finding.line}: ${finding.rule}`);
  }
  console.error(`${name}: ${findings.length} problem(s) found`);
  return 1;
}

/** Commit range to inspect: BASE_SHA..HEAD_SHA when set (pull requests), otherwise HEAD only. */
export function commitRange(): string[] {
  const base = process.env["BASE_SHA"];
  const head = process.env["HEAD_SHA"] || "HEAD";
  if (base && !/^0+$/.test(base)) return [`${base}..${head}`];
  return ["-1", head];
}
