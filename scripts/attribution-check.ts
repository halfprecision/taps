import { type Finding, commitRange, git, lineOf, readTextFile, report, trackedTextFiles } from "./lib.ts";

const VENDORS = [
  "clau" + "de",
  "anthro" + "pic",
  "deep" + "seek",
  "gr" + "ok",
  "co" + "dex",
  "cur" + "sor",
  "chat" + "gpt",
  "open" + "ai",
  "co" + "pilot",
  "mis" + "tral",
  "gem" + "ini",
  "open" + "code",
  "devin",
  "aider",
].join("|");

const TRAILER = new RegExp("^\\s*co-authored-by:.*(?:" + VENDORS + "|\\[bot\\]|\\bbot\\b)", "i");
const BOT_TRAILER = /^\s*co-authored-by:.*\b(?:bot|assistant)\b/i;
const BANNERS: readonly RegExp[] = [
  new RegExp("generated (?:by|with) \\[?[^\\n]{0,40}?(?:" + VENDORS + "|\\bai\\b|\\bbot\\b)", "i"),
  new RegExp("(?:" + VENDORS + ")[^\\n]{0,20}generated", "i"),
  new RegExp("\\b(?:" + VENDORS + ")[- ](?:code|session|agent):\\s*http", "i"),
];

export function scanMessage(file: string, text: string): Finding[] {
  const findings: Finding[] = [];
  text.split("\n").forEach((line, index) => {
    if (TRAILER.test(line) || BOT_TRAILER.test(line)) {
      findings.push({ file, line: index + 1, rule: "AI co-author trailer" });
      return;
    }
    if (BANNERS.some((banner) => banner.test(line))) {
      findings.push({ file, line: index + 1, rule: "AI generation banner" });
    }
  });
  return findings;
}

function main(): number {
  const findings: Finding[] = [];

  const commits = git(["rev-list", ...commitRange()]).split("\n").filter((sha) => sha !== "");
  for (const sha of commits) {
    const message = git(["log", "-1", "--format=%B", sha]);
    findings.push(...scanMessage(`commit ${sha.slice(0, 7)}`, message));
    const identity = git(["log", "-1", "--format=%an%n%cn%n%ae%n%ce", sha]);
    if (/\[bot\]/i.test(identity)) {
      findings.push({ file: `commit ${sha.slice(0, 7)}`, line: 1, rule: "bot author or committer" });
    }
  }

  const title = process.env["PR_TITLE"] ?? "";
  const body = process.env["PR_BODY"] ?? "";
  findings.push(...scanMessage("(pull request title)", title));
  findings.push(...scanMessage("(pull request body)", body));

  for (const file of trackedTextFiles()) {
    const text = readTextFile(file);
    if (text === null) continue;
    for (const finding of scanMessage(file, text)) findings.push(finding);
  }

  return report("attribution-check", findings);
}

if (import.meta.main) process.exit(main());
