import type { Database } from "bun:sqlite";

export const MEMORY_PROMPT_BUDGET = 8000;

const MAX_ROWS_PER_PART = 100;
const BODY_CUT_LENGTH = 1000;
const BODY_CUT_SUFFIX = " … [cut, recall it to read the rest]";

const NOTE_WITHOUT_LISTS =
  "Long-term memory is kept across chats. Search it with the recall_memory tool and change it with the update_memory tool.";
const NOTE_WITH_LISTS = `${NOTE_WITHOUT_LISTS} The lists below may be incomplete.`;

interface PromptRow {
  readonly id: string;
  readonly path: string;
  readonly title: string;
  readonly body: string;
}

interface PromptPart {
  readonly heading: string;
  readonly basePath: string;
  readonly cap: number;
  readonly showBodies: boolean;
}

const PARTS: readonly PromptPart[] = [
  { heading: "Rules to follow (rules):", basePath: "rules", cap: 3000, showBodies: true },
  { heading: "About the user (profile):", basePath: "profile", cap: 3000, showBodies: true },
  { heading: "Active workstreams (workstreams):", basePath: "workstreams", cap: 1500, showBodies: false },
];

function singleLine(text: string): string {
  return text.toWellFormed().replace(/\s+/g, " ").trim();
}

function cutBody(text: string): string {
  const normalized = text.toWellFormed();
  if (normalized.length <= BODY_CUT_LENGTH) return normalized;
  let end = BODY_CUT_LENGTH;
  const last = normalized.charCodeAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end -= 1;
  return `${normalized.slice(0, end)}${BODY_CUT_SUFFIX}`;
}

function indentBody(text: string): string {
  const lines = cutBody(text).split(/\r\n|\r|\n|\u2028|\u2029/);
  return lines.map((line, index) => (index === 0 ? line : `  ${line}`)).join("\n");
}

function renderEntry(row: PromptRow, part: PromptPart): string {
  if (!part.showBodies) {
    return `- [${row.id}] ${singleLine(row.path)}: ${singleLine(row.title)}`;
  }
  return `- [${row.id}] ${singleLine(row.title)}: ${indentBody(row.body)}`;
}

function countRows(db: Database, botId: string, basePath: string): number {
  const row = db
    .query<{ n: number }, [string, string, string, string]>(
      `SELECT COUNT(*) AS n FROM memory_nodes
       WHERE (bot_id = ? OR bot_id IS NULL)
         AND (path = ? OR (path >= ? AND path < ?))`,
    )
    .get(botId, basePath, `${basePath}/`, `${basePath}0`);
  return row?.n ?? 0;
}

function loadRows(db: Database, botId: string, basePath: string): PromptRow[] {
  return db
    .query<PromptRow, [string, string, string, string, number]>(
      `SELECT id, path, title, body FROM memory_nodes
       WHERE (bot_id = ? OR bot_id IS NULL)
         AND (path = ? OR (path >= ? AND path < ?))
       ORDER BY updated_at DESC, num DESC
       LIMIT ?`,
    )
    .all(botId, basePath, `${basePath}/`, `${basePath}0`, MAX_ROWS_PER_PART);
}

function buildSection(db: Database, botId: string, part: PromptPart): string | null {
  const total = countRows(db, botId, part.basePath);
  if (total === 0) return null;
  const rows = loadRows(db, botId, part.basePath);
  let shown: string[] = [];
  const format = (entries: readonly string[]): string => {
    const omitted = total - entries.length;
    const lines = [part.heading, ...entries];
    if (omitted > 0) {
      lines.push(
        `(${omitted} more not shown; use recall_memory with path "${part.basePath}" or "${part.basePath}/")`,
      );
    }
    return lines.join("\n");
  };
  for (const row of rows) {
    const candidate = [...shown, renderEntry(row, part)];
    if (format(candidate).length <= part.cap) {
      shown = candidate;
    } else {
      break;
    }
  }
  return format(shown);
}

/**
 * Bounded memory section appended to the system prompt of every provider call.
 * The three parts are separate so one list cannot starve the others, and the
 * sizes add up below MEMORY_PROMPT_BUDGET.
 */
export function memoryPrompt(db: Database, botId: string): string {
  const sections: string[] = [];
  for (const part of PARTS) {
    const section = buildSection(db, botId, part);
    if (section !== null) sections.push(section);
  }
  if (sections.length === 0) return NOTE_WITHOUT_LISTS;
  return `${NOTE_WITH_LISTS}\n\n${sections.join("\n\n")}`;
}
