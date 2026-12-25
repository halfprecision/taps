import { type Finding, fromCodes, git, lineOf, readTextFile, report, trackedTextFiles } from "./lib.ts";

// Personal identifiers are stored as code points so this file does not spell them out.
const PERSONAL_WORDS: readonly (readonly number[])[] = [
  [77, 97, 114, 107, 117, 115],
  [78, 252, 114, 110, 98, 101, 114, 103],
  [78, 117, 114, 110, 98, 101, 114, 103],
  [78, 117, 101, 114, 110, 98, 101, 114, 103],
];

interface Rule {
  readonly name: string;
  readonly pattern: RegExp;
}

const RULES: readonly Rule[] = [
  { name: "tailnet hostname (.ts.net)", pattern: /\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.ts\.net\b/gi },
  { name: "private job folder path", pattern: /\/root\/opus-jobs\b/g },
  { name: "private host name", pattern: new RegExp("\\b(?:" + ["mini", "bf", "unyx"].map((p, i) => p + ["pc", "10", "-1"][i]).join("|") + ")\\b", "gi") },
  {
    name: "personal identifier",
    pattern: new RegExp("\\b(?:" + PERSONAL_WORDS.map((codes) => fromCodes(codes)).join("|") + ")\\b", "giu"),
  },
  { name: "personal mailbox address", pattern: /\b[\w.+-]+@(?:gmail|googlemail|icloud|me|outlook|gmx|web)\.[a-z.]+\b/gi },
];

const TAILSCALE_IP = /\b100\.(\d{1,3})\.\d{1,3}\.\d{1,3}\b/g;

export function scanText(file: string, text: string): Finding[] {
  const findings: Finding[] = [];
  for (const rule of RULES) {
    rule.pattern.lastIndex = 0;
    for (const match of text.matchAll(rule.pattern)) {
      findings.push({ file, line: lineOf(text, match.index), rule: rule.name });
    }
  }
  TAILSCALE_IP.lastIndex = 0;
  for (const match of text.matchAll(TAILSCALE_IP)) {
    const second = Number(match[1]);
    if (second >= 64 && second <= 127) {
      findings.push({ file, line: lineOf(text, match.index), rule: "Tailscale CGNAT address" });
    }
  }
  return findings;
}

function main(): number {
  const findings: Finding[] = [];
  for (const file of trackedTextFiles()) {
    const text = readTextFile(file);
    if (text !== null) findings.push(...scanText(file, text));
  }
  // Commit messages and author identities are public too.
  const base = process.env["BASE_SHA"];
  const head = process.env["HEAD_SHA"] || "HEAD";
  const range = base && !/^0+$/.test(base) ? [`${base}..${head}`] : [head];
  const log = git(["log", "--format=%H%n%an <%ae>%n%cn <%ce>%n%B", ...range]);
  findings.push(...scanText("(commit metadata)", log));
  return report("leak-check", findings);
}

if (import.meta.main) process.exit(main());
