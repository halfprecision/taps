import type { Database } from "bun:sqlite";
import { containsSecret } from "../domain/memory-safety.ts";
import { searchMemoryNodes, type MemoryNode } from "../store/memory.ts";

const STOPWORDS: ReadonlySet<string> = new Set([
  "the",
  "and",
  "for",
  "that",
  "with",
  "this",
  "what",
  "how",
  "are",
  "you",
  "can",
  "please",
  "from",
  "have",
  "has",
  "was",
  "were",
  "not",
  "but",
  "about",
  "your",
  "they",
  "them",
  "will",
  "would",
  "could",
  "should",
  "there",
  "their",
  "been",
  "into",
  "just",
  "like",
  "some",
  "more",
  "also",
  "very",
  "when",
  "where",
  "which",
  "who",
  "why",
  "did",
  "does",
  "doing",
  "done",
]);

const SEGMENTER = new Intl.Segmenter(undefined, { granularity: "word" });
const DIGIT_OR_CJK = /[\p{N}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u;

export function extractRecallKeywords(query: string): string[] {
  const keywords: string[] = [];
  const seen = new Set<string>();
  for (const part of SEGMENTER.segment(query)) {
    if (!part.isWordLike) continue;
    const token = part.segment.toLowerCase();
    if (token.length < 2 && !DIGIT_OR_CJK.test(token)) continue;
    if (STOPWORDS.has(token)) continue;
    if (seen.has(token)) continue;
    seen.add(token);
    keywords.push(token);
    if (keywords.length >= 16) break;
  }
  return keywords;
}

export interface RecallOptions {
  readonly botId: string;
  readonly query: string;
  readonly now: string;
  readonly excludeIds?: ReadonlySet<string> | undefined;
  readonly limit?: number | undefined;
}

/** Fast local pre-reply recall; no provider calls are made. */
export function recallForPrompt(db: Database, options: RecallOptions): MemoryNode[] {
  const keywords = extractRecallKeywords(options.query);
  if (keywords.length === 0) return [];
  const limit = options.limit ?? 8;
  const fetchLimit = Math.max(100, limit * 5);
  const query = keywords.join(" ");
  const baseFilter = {
    botId: options.botId,
    status: "active" as const,
    excludeExpiredAt: options.now,
  };
  const seen = new Set<string>();
  const filtered: MemoryNode[] = [];
  const collect = (found: readonly MemoryNode[]): void => {
    for (const node of found) {
      if (seen.has(node.id)) continue;
      if (options.excludeIds?.has(node.id) === true) continue;
      if (containsSecret(node.title, node.body)) continue;
      seen.add(node.id);
      filtered.push(node);
    }
  };
  if (keywords.length <= 4) {
    collect(searchMemoryNodes(db, query, { ...baseFilter, match: "all", limit: fetchLimit }));
  }
  if (filtered.length < limit) {
    collect(searchMemoryNodes(db, query, { ...baseFilter, match: "any", limit: fetchLimit }));
  }
  return filtered.slice(0, limit);
}
