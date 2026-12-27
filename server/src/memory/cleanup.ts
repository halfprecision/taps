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
      const archivedIds = new Set<string>();
      let duplicatesArchived = 0;
      const archiveDuplicate = (node: MemoryNode, keep: MemoryNode): void => {
        if (archivedIds.has(node.id) || node.id === keep.id) return;
        archiveMemoryNode(this.db, node.id, "duplicate", { now: at, supersededBy: keep.id });
        archivedIds.add(node.id);
        duplicatesArchived += 1;
      };

      const confirmedGroups = new Map<string, MemoryNode[]>();
      for (const node of active) {
        if (node.confidence !== "confirmed") continue;
        const titleKey = normalizeFactKey(node.title);
        const bodyKey = normalizeFactKey(node.body);
        if (titleKey.length === 0 || bodyKey.length === 0) continue;
        const groupKey = `${node.botId ?? "__shared__"}\u0000${node.path}\u0000${titleKey}\u0000${bodyKey}`;
        const group = confirmedGroups.get(groupKey);
        if (group === undefined) confirmedGroups.set(groupKey, [node]);
        else group.push(node);
      }
      for (const group of confirmedGroups.values()) {
        if (group.length < 2) continue;
        const sorted = [...group].sort((a, b) => comparePriority(a, b, nums));
        const keep = sorted[0];
        if (keep === undefined) continue;
        for (const node of sorted.slice(1)) archiveDuplicate(node, keep);
      }

      const remainingAfterExact = active.filter((node) => !archivedIds.has(node.id));
      const bodyGroups = new Map<string, MemoryNode[]>();
      for (const node of remainingAfterExact) {
        const bodyKey = normalizeFactKey(node.body);
        if (bodyKey.length === 0) continue;
        const groupKey = `${node.botId ?? "__shared__"}\u0000${node.path}\u0000${bodyKey}`;
        const group = bodyGroups.get(groupKey);
        if (group === undefined) bodyGroups.set(groupKey, [node]);
        else group.push(node);
      }
      for (const group of bodyGroups.values()) {
        const confirmed = group.filter((node) => node.confidence === "confirmed" && !archivedIds.has(node.id));
        const inferred = group.filter((node) => node.confidence === "inferred" && !archivedIds.has(node.id));
        if (confirmed.length > 0 && inferred.length > 0) {
          const sortedConfirmed = [...confirmed].sort((a, b) => comparePriority(a, b, nums));
          const bestConfirmed = sortedConfirmed[0];
          if (bestConfirmed === undefined) continue;
          for (const node of inferred) archiveDuplicate(node, bestConfirmed);
        } else if (confirmed.length === 0 && inferred.length >= 2) {
          const sortedInferred = [...inferred].sort((a, b) => comparePriority(a, b, nums));
          const keep = sortedInferred[0];
          if (keep === undefined) continue;
          for (const node of sortedInferred.slice(1)) archiveDuplicate(node, keep);
        }
      }

      const remainingAfterInferred = active.filter((node) => !archivedIds.has(node.id));
      const sharedConfirmedByKey = new Map<string, MemoryNode>();
      for (const node of remainingAfterInferred) {
        if (node.botId !== null || node.confidence !== "confirmed") continue;
        const bodyKey = normalizeFactKey(node.body);
        if (bodyKey.length === 0) continue;
        const key = `${node.path}\u0000${bodyKey}`;
        const existing = sharedConfirmedByKey.get(key);
        if (existing === undefined || comparePriority(node, existing, nums) < 0) {
          sharedConfirmedByKey.set(key, node);
        }
      }
      for (const node of remainingAfterInferred) {
        if (node.botId === null || node.confidence !== "inferred") continue;
        if (archivedIds.has(node.id)) continue;
        const bodyKey = normalizeFactKey(node.body);
        if (bodyKey.length === 0) continue;
        const sharedKeep = sharedConfirmedByKey.get(`${node.path}\u0000${bodyKey}`);
        if (sharedKeep === undefined) continue;
        archiveDuplicate(node, sharedKeep);
      }
      return { expiredArchived: expired.length, duplicatesArchived };
    });
    return apply.immediate();
  }
}
