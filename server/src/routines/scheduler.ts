import type { Database } from "bun:sqlite";
import { ApiError } from "../api/errors.ts";
import type { Task } from "../domain/tasks.ts";
import type { Routine } from "../domain/routines.ts";
import * as routineStore from "../store/routines.ts";
import * as taskStore from "../store/tasks.ts";
import { computeNextRunAt } from "./schedule.ts";

export const DEFAULT_SCHEDULER_TICK_MS = 15_000;
export const DEFAULT_SCHEDULER_GRACE_MS = 300_000;

export interface RoutineTaskSink {
  notifyCreated(task: Task): void;
}

export interface RoutineSchedulerOptions {
  readonly db: Database;
  readonly tasks: RoutineTaskSink;
  readonly now?: (() => string | Date) | undefined;
  readonly tickMs?: number | undefined;
  readonly graceMs?: number | undefined;
}

export class RoutineScheduler {
  private readonly db: Database;
  private readonly tasks: RoutineTaskSink;
  private readonly clock: () => string | Date;
  private readonly tickMs: number;
  private readonly graceMs: number;
  private timer: ReturnType<typeof setInterval> | null = null;
  private shuttingDown = false;

  constructor(options: RoutineSchedulerOptions) {
    this.db = options.db;
    this.tasks = options.tasks;
    this.clock = options.now ?? (() => new Date().toISOString());
    this.tickMs = options.tickMs ?? DEFAULT_SCHEDULER_TICK_MS;
    this.graceMs = options.graceMs ?? DEFAULT_SCHEDULER_GRACE_MS;
  }

  nowIso(): string {
    const value = this.clock();
    return typeof value === "string" ? value : value.toISOString();
  }

  start(): void {
    if (this.shuttingDown || this.timer !== null) return;
    this.recoverMissed();
    if (this.shuttingDown) return;
    const timer = setInterval(() => {
      this.tick();
    }, this.tickMs);
    timer.unref?.();
    this.timer = timer;
  }

  stop(): void {
    this.shuttingDown = true;
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  private recoverMissed(): void {
    const now = this.nowIso();
    for (const due of routineStore.listDueRoutines(this.db, now)) {
      try {
        this.runImmediate(() => {
          const routine = routineStore.getRoutine(this.db, due.id);
          if (routine === null || !routine.enabled) return;
          if (routine.nextRunAt === null || routine.nextRunAt > now) return;
          const scheduledFor = routine.nextRunAt;
          const nextRunAt = computeNextRunAt(routine.schedule, routine.timeZone, now, scheduledFor);
          routineStore.insertRoutineRun(this.db, {
            routineId: routine.id,
            taskId: null,
            trigger: "scheduled",
            status: "skipped",
            scheduledFor,
            skipReason: "server_offline",
            startedAt: scheduledFor,
            completedAt: now,
          });
          routineStore.updateRoutine(this.db, routine.id, { nextRunAt });
        });
      } catch (error) {
        console.error("routine recovery failed", error);
      }
    }
  }

  private runImmediate<T>(work: () => T): T {
    const transaction = this.db.transaction(work);
    return transaction.immediate();
  }

  tick(): void {
    if (this.shuttingDown) return;
    const now = this.nowIso();
    for (const due of routineStore.listDueRoutines(this.db, now)) {
      try {
        const task = this.runImmediate((): Task | null => {
          const routine = routineStore.getRoutine(this.db, due.id);
          if (routine === null || !routine.enabled) return null;
          if (routine.nextRunAt === null || routine.nextRunAt > now) return null;
          const scheduledFor = routine.nextRunAt;
          const nextRunAt = computeNextRunAt(routine.schedule, routine.timeZone, now, scheduledFor);
          if (Date.parse(now) - Date.parse(scheduledFor) > this.graceMs) {
            routineStore.insertRoutineRun(this.db, {
              routineId: routine.id,
              taskId: null,
              trigger: "scheduled",
              status: "skipped",
              scheduledFor,
              skipReason: "server_offline",
              startedAt: scheduledFor,
              completedAt: now,
            });
            routineStore.updateRoutine(this.db, routine.id, { nextRunAt });
            return null;
          }
          if (taskStore.hasActiveRoutineTask(this.db, routine.id)) {
            routineStore.insertRoutineRun(this.db, {
              routineId: routine.id,
              taskId: null,
              trigger: "scheduled",
              status: "skipped",
              scheduledFor,
              skipReason: "still_running",
              startedAt: now,
              completedAt: now,
            });
            routineStore.updateRoutine(this.db, routine.id, { nextRunAt });
            return null;
          }
          const run = routineStore.insertRoutineRun(this.db, {
            routineId: routine.id,
            taskId: null,
            trigger: "scheduled",
            status: "queued",
            scheduledFor,
            skipReason: null,
            startedAt: now,
            completedAt: null,
          });
          if (run === null) {
            routineStore.updateRoutine(this.db, routine.id, { nextRunAt });
            return null;
          }
          const created = taskStore.insertTask(this.db, {
            botId: routine.botId,
            chatId: null,
            routineId: routine.id,
            title: routine.title,
            prompt: routine.prompt,
          });
          this.db.run("UPDATE routine_runs SET task_id = ? WHERE id = ?", [created.id, run.id]);
          routineStore.updateRoutine(this.db, routine.id, { nextRunAt });
          return created;
        });
        if (task !== null) this.tasks.notifyCreated(task);
      } catch (error) {
        console.error("routine tick failed", error);
      }
    }
  }

  runNow(id: string): Task | null {
    if (this.shuttingDown) {
      throw new ApiError(503, "shutting_down", "The server is shutting down.");
    }
    const now = this.nowIso();
    const task = this.runImmediate((): Task | null => {
      const routine: Routine | null = routineStore.getRoutine(this.db, id);
      if (routine === null) return null;
      const created = taskStore.insertTask(this.db, {
        botId: routine.botId,
        chatId: null,
        routineId: routine.id,
        title: routine.title,
        prompt: routine.prompt,
      });
      routineStore.insertRoutineRun(this.db, {
        routineId: routine.id,
        taskId: created.id,
        trigger: "manual",
        status: "queued",
        scheduledFor: null,
        skipReason: null,
        startedAt: now,
        completedAt: null,
      });
      return created;
    });
    if (task !== null) this.tasks.notifyCreated(task);
    return task;
  }
}
