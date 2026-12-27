import type { Database } from "bun:sqlite";
import type { ParseResult } from "../domain/memory.ts";
import {
  MAX_ROUTINES_PER_BOT,
  parseRoutinePrompt,
  parseRoutineSchedule,
  parseRoutineTitle,
  parseTimeZone,
  type RoutineSchedule,
} from "../domain/routines.ts";
import type { RoutineScheduler } from "../routines/scheduler.ts";
import { computeNextRunAt } from "../routines/schedule.ts";
import * as bots from "../store/bots.ts";
import * as routineStore from "../store/routines.ts";
import { ApiError, notFound } from "./errors.ts";
import {
  expectObject,
  invalidRequest,
  readJsonBody,
  readLimit,
  readQueryParam,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

const ROUTINE_CREATE_FIELDS = ["botId", "title", "prompt", "schedule", "timeZone", "enabled"] as const;
const ROUTINE_UPDATE_FIELDS = ["title", "prompt", "schedule", "timeZone", "enabled"] as const;

function parseOrInvalid<T>(result: ParseResult<T>): T {
  if (!result.ok) throw invalidRequest(result.reason);
  return result.value;
}

function requireField(body: Record<string, unknown>, field: string): unknown {
  const value = body[field];
  if (value === undefined) throw invalidRequest(`Field "${field}" is required.`);
  return value;
}

function readOptionalBoolean(body: Record<string, unknown>, field: string): boolean | undefined {
  const raw = body[field];
  if (raw === undefined) return undefined;
  if (typeof raw !== "boolean") throw invalidRequest(`Field "${field}" must be a boolean.`);
  return raw;
}

function sameSchedule(a: RoutineSchedule, b: RoutineSchedule): boolean {
  if (a.type !== b.type) return false;
  if (a.type === "cron") return b.type === "cron" && a.expression === b.expression;
  return b.type === "interval" && a.everyMinutes === b.everyMinutes;
}

export class RoutineRoutes {
  private readonly db: Database;
  private readonly scheduler: RoutineScheduler;
  private readonly clock: () => string;

  constructor(db: Database, scheduler: RoutineScheduler, now?: () => string) {
    this.db = db;
    this.scheduler = scheduler;
    this.clock = now ?? (() => new Date().toISOString());
  }

  list(url: URL): Response {
    const botId = readQueryParam(url.searchParams, "botId");
    const limit = readLimit(url.searchParams);
    const routines = routineStore.listRoutines(this.db, { botId, limit });
    return Response.json({ routines });
  }

  async create(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ROUTINE_CREATE_FIELDS);
    const botId = readRequiredString(body, "botId", 1, 200);
    const title = parseOrInvalid(parseRoutineTitle(requireField(body, "title")));
    const prompt = parseOrInvalid(parseRoutinePrompt(requireField(body, "prompt")));
    const enabledInput = readOptionalBoolean(body, "enabled");
    const timeZone = parseOrInvalid(parseTimeZone(requireField(body, "timeZone")));
    const schedule = parseOrInvalid(parseRoutineSchedule(requireField(body, "schedule"), timeZone));
    if (bots.getBot(this.db, botId) === null) throw notFound();
    if (routineStore.countRoutinesForBot(this.db, botId) >= MAX_ROUTINES_PER_BOT) {
      throw new ApiError(
        409,
        "too_many_routines",
        `A bot can have at most ${MAX_ROUTINES_PER_BOT} routines.`,
      );
    }
    const enabled = enabledInput ?? true;
    const nextRunAt = enabled ? computeNextRunAt(schedule, timeZone, this.clock()) : null;
    const routine = routineStore.insertRoutine(this.db, {
      botId,
      title,
      prompt,
      schedule,
      timeZone,
      enabled,
      nextRunAt,
    });
    return Response.json({ routine }, { status: 201 });
  }

  get(id: string): Response {
    const routine = routineStore.getRoutine(this.db, id);
    if (routine === null) throw notFound();
    return Response.json({ routine });
  }

  async update(request: Request, id: string): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, ROUTINE_UPDATE_FIELDS);
    if (ROUTINE_UPDATE_FIELDS.every((field) => body[field] === undefined)) {
      throw invalidRequest("Provide at least one field to update.");
    }
    const existing = routineStore.getRoutine(this.db, id);
    if (existing === null) throw notFound();
    const title = body["title"] === undefined ? undefined : parseOrInvalid(parseRoutineTitle(body["title"]));
    const prompt = body["prompt"] === undefined ? undefined : parseOrInvalid(parseRoutinePrompt(body["prompt"]));
    const enabled = readOptionalBoolean(body, "enabled");
    const timeZone =
      body["timeZone"] === undefined ? undefined : parseOrInvalid(parseTimeZone(body["timeZone"]));
    const nextTimeZone = timeZone ?? existing.timeZone;
    const schedule =
      body["schedule"] === undefined
        ? undefined
        : parseOrInvalid(parseRoutineSchedule(body["schedule"], nextTimeZone));
    const nextSchedule = schedule ?? existing.schedule;
    const scheduleChanged = !sameSchedule(existing.schedule, nextSchedule);
    const timeZoneChanged = nextTimeZone !== existing.timeZone;
    const nextEnabled = enabled ?? existing.enabled;
    let nextRunAt: string | null;
    if (!nextEnabled) {
      nextRunAt = null;
    } else if (scheduleChanged || timeZoneChanged || !existing.enabled || existing.nextRunAt === null) {
      nextRunAt = computeNextRunAt(nextSchedule, nextTimeZone, this.clock());
    } else {
      nextRunAt = existing.nextRunAt;
    }
    const patch: routineStore.UpdateRoutinePatch = {
      ...(title === undefined ? {} : { title }),
      ...(prompt === undefined ? {} : { prompt }),
      ...(schedule === undefined ? {} : { schedule }),
      ...(timeZone === undefined ? {} : { timeZone }),
      ...(enabled === undefined ? {} : { enabled }),
      nextRunAt,
    };
    const routine = routineStore.updateRoutine(this.db, id, patch);
    if (routine === null) throw notFound();
    return Response.json({ routine });
  }

  remove(id: string): Response {
    if (!routineStore.deleteRoutine(this.db, id)) throw notFound();
    return new Response(null, { status: 204 });
  }

  runNow(id: string): Response {
    const task = this.scheduler.runNow(id);
    if (task === null) throw notFound();
    return Response.json({ task }, { status: 201 });
  }

  listRuns(url: URL, id: string): Response {
    if (routineStore.getRoutine(this.db, id) === null) throw notFound();
    const limit = readLimit(url.searchParams);
    const runs = routineStore.listRoutineRuns(this.db, id, limit);
    return Response.json({ runs });
  }
}
