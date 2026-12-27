import type { Database } from "bun:sqlite";
import {
  archiveMemoryNode,
  listMemoryNodes,
  type MemoryNode,
} from "../store/memory.ts";
import { normalizeFactKey } from "../domain/memory-safety.ts";

export interface MemoryCleanupOptions {
  readonly db: Database;
  readonly now?: (() => string | Date) | undefined;
  readonly intervalMs?: number | undefined;
}

export interface CleanupRunResult {
  readonly expiredArchived: number;
  readonly duplicatesArchived: number;
}

const DEFAULT_INTERVAL_MS = 60 * 60 * 1000;

function comparePriority(a: MemoryNode, b: MemoryNode, nums: ReadonlyMap<string, number>): number {
  if (a.confidence !== b.confidence) return a.confidence === "confirmed" ? -1 : 1;
  const aAuto = a.origin === "auto";
  const bAuto = b.origin === "auto";
  if (aAuto !== bAuto) return aAuto ? 1 : -1;
  const aQuote = a.sourceQuote !== null;
  const bQuote = b.sourceQuote !== null;
  if (aQuote !== bQuote) return aQuote ? -1 : 1;
  if (a.updatedAt !== b.updatedAt) return a.updatedAt > b.updatedAt ? -1 : 1;
  return (nums.get(b.id) ?? 0) - (nums.get(a.id) ?? 0);
}

export class MemoryCleanupService {
  private readonly db: Database;
  private readonly now: () => string | Date;
  private readonly intervalMs: number;
  private timer: ReturnType<typeof setInterval> | null = null;
  private started = false;

  constructor(options: MemoryCleanupOptions) {
    this.db = options.db;
    this.now = options.now ?? (() => new Date());
    this.intervalMs = options.intervalMs ?? DEFAULT_INTERVAL_MS;
  }

  private nowString(): string {
    const value = this.now();
    return value instanceof Date ? value.toISOString() : value;
  }

  start(): void {
    if (this.started) return;
    this.started = true;
    this.timer = setInterval(() => {
      try {
        this.runOnce();
      } catch (error) {
        console.error("memory cleanup failed", error);
      }
    }, this.intervalMs);
    this.timer.unref?.();
  }

  stop(): void {
    this.started = false;
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  runOnce(overrideNow?: string): CleanupRunResult {
    const at = overrideNow ?? this.nowString();
    const apply = this.db.transaction((): CleanupRunResult => {
      const expired = this.db
        .query<{ id: string }, [string]>(
          "SELECT id FROM memory_nodes WHERE status = 'active' AND expires_at IS NOT NULL AND expires_at <= ?",
        )
        .all(at);
      for (const row of expired) {
        archiveMemoryNode(this.db, row.id, "expired", { now: at });
      }

      const active = listMemoryNodes(this.db, { status: "active", limit: 1_000_000 });
      const nums = new Map<string, number>();
      for (const row of this.db.query<{ id: string; num: number }, []>("SELECT id, num FROM memory_nodes").all()) {
        nums.set(row.id, row.num);
      }
      const groups = new Map<string, MemoryNode[]>();
      for (const node of active) {
        const key = normalizeFactKey(node.body);
        if (key.length === 0) continue;
        const groupKey = `${node.botId ?? "__shared__"}\u0000${key}`;
        const group = groups.get(groupKey);
        if (group === undefined) groups.set(groupKey, [node]);
        else group.push(node);
      }
      const archivedIds = new Set<string>();
      let duplicatesArchived = 0;
      for (const group of groups.values()) {
        if (group.length < 2) continue;
        const sorted = [...group].sort((a, b) => comparePriority(a, b, nums));
        const keep = sorted[0];
        if (keep === undefined) continue;
        for (const node of sorted.slice(1)) {
          archiveMemoryNode(this.db, node.id, "duplicate", { now: at, supersededBy: keep.id });
          archivedIds.add(node.id);
          duplicatesArchived += 1;
        }
      }

      const remaining = active.filter((node) => !archivedIds.has(node.id));
      const sharedConfirmed = remaining.filter(
        (node) => node.botId === null && node.confidence === "confirmed",
      );
      for (const node of remaining) {
        if (node.botId === null || node.confidence !== "inferred") continue;
        const key = normalizeFactKey(node.body);
        if (key.length === 0) continue;
        const sharedKeep = sharedConfirmed.find((item) => normalizeFactKey(item.body) === key);
        if (sharedKeep === undefined) continue;
        archiveMemoryNode(this.db, node.id, "duplicate", { now: at, supersededBy: sharedKeep.id });
        archivedIds.add(node.id);
        duplicatesArchived += 1;
      }
      return { expiredArchived: expired.length, duplicatesArchived };
    });
    return apply.immediate();
  }
}
