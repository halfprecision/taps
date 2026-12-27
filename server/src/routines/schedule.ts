import type { ParseResult } from "../domain/memory.ts";
import type { RoutineSchedule } from "../domain/routines.ts";

const MINIMUM_GAP_MINUTES = 15;
const MINIMUM_GAP_REASON = "Schedule cannot run more often than every 15 minutes.";
const MAX_SEARCH_DAYS = 8 * 366;
const DAY_MS = 86_400_000;
const MINUTE_MS = 60_000;

export interface ParsedCron {
  readonly expression: string;
  readonly minutes: readonly number[];
  readonly hours: readonly number[];
  readonly daysOfMonth: readonly number[];
  readonly months: readonly number[];
  readonly daysOfWeek: readonly number[];
  readonly dayOfMonthWildcard: boolean;
  readonly dayOfWeekWildcard: boolean;
}

interface FieldSpec {
  readonly name: string;
  readonly min: number;
  readonly max: number;
  readonly names?: Readonly<Record<string, number>>;
  readonly weekday?: boolean;
}

const MONTH_NAMES: Readonly<Record<string, number>> = {
  JAN: 1,
  FEB: 2,
  MAR: 3,
  APR: 4,
  MAY: 5,
  JUN: 6,
  JUL: 7,
  AUG: 8,
  SEP: 9,
  OCT: 10,
  NOV: 11,
  DEC: 12,
};

const WEEKDAY_NAMES: Readonly<Record<string, number>> = {
  SUN: 0,
  MON: 1,
  TUE: 2,
  WED: 3,
  THU: 4,
  FRI: 5,
  SAT: 6,
};

const MINUTE_FIELD: FieldSpec = { name: "minute", min: 0, max: 59 };
const HOUR_FIELD: FieldSpec = { name: "hour", min: 0, max: 23 };
const DAY_FIELD: FieldSpec = { name: "day of month", min: 1, max: 31 };
const MONTH_FIELD: FieldSpec = { name: "month", min: 1, max: 12, names: MONTH_NAMES };
const WEEKDAY_FIELD: FieldSpec = { name: "day of week", min: 0, max: 7, names: WEEKDAY_NAMES, weekday: true };

function parseValue(token: string, spec: FieldSpec): number | null {
  if (/^\d+$/.test(token)) {
    const value = Number(token);
    if (!Number.isSafeInteger(value) || value < spec.min || value > spec.max) return null;
    return value;
  }
  if (spec.names !== undefined) {
    const named = spec.names[token.toUpperCase()];
    if (named !== undefined && named >= spec.min && named <= spec.max) return named;
  }
  return null;
}

function parseField(raw: string, spec: FieldSpec): ParseResult<number[]> {
  if (raw === "") return { ok: false, reason: `The ${spec.name} field is empty.` };
  const values = new Set<number>();
  for (const part of raw.split(",")) {
    if (part === "") {
      return { ok: false, reason: `The ${spec.name} field has an empty list item.` };
    }
    const slashParts = part.split("/");
    if (slashParts.length > 2) {
      return { ok: false, reason: `The ${spec.name} field has invalid syntax.` };
    }
    const base = slashParts[0] ?? "";
    let step = 1;
    if (slashParts.length === 2) {
      const stepText = slashParts[1] ?? "";
      if (!/^\d+$/.test(stepText)) {
        return { ok: false, reason: `The ${spec.name} field has an invalid step.` };
      }
      step = Number(stepText);
      if (!Number.isSafeInteger(step) || step < 1) {
        return { ok: false, reason: `The ${spec.name} field step must be at least 1.` };
      }
    }
    let start: number;
    let end: number;
    if (base === "*") {
      start = spec.min;
      end = spec.max;
    } else if (base.includes("-")) {
      const range = base.split("-");
      if (range.length !== 2 || range[0] === "" || range[1] === "") {
        return { ok: false, reason: `The ${spec.name} field has an invalid range.` };
      }
      const first = parseValue(range[0] ?? "", spec);
      const last = parseValue(range[1] ?? "", spec);
      if (first === null || last === null) {
        return { ok: false, reason: `The ${spec.name} field is out of range.` };
      }
      if (first > last) {
        return { ok: false, reason: `The ${spec.name} field range starts after it ends.` };
      }
      start = first;
      end = last;
    } else {
      if (slashParts.length === 2) {
        return { ok: false, reason: `The ${spec.name} field has invalid syntax.` };
      }
      const single = parseValue(base, spec);
      if (single === null) {
        return { ok: false, reason: `The ${spec.name} field is out of range.` };
      }
      start = single;
      end = single;
    }
    for (let value = start; value <= end; value += step) {
      values.add(spec.weekday === true && value === 7 ? 0 : value);
    }
  }
  return { ok: true, value: [...values].sort((a, b) => a - b) };
}

function hasConsecutiveMinutes(minutes: readonly number[]): boolean {
  for (let index = 1; index < minutes.length; index += 1) {
    const current = minutes[index];
    const previous = minutes[index - 1];
    if (current === undefined || previous === undefined) continue;
    if (current - previous < MINIMUM_GAP_MINUTES) return true;
  }
  return false;
}

function dayOfWeek(year: number, month: number, day: number): number {
  return new Date(Date.UTC(year, month - 1, day)).getUTCDay();
}

function matchesDay(
  cron: Pick<ParsedCron, "daysOfMonth" | "months" | "daysOfWeek" | "dayOfMonthWildcard" | "dayOfWeekWildcard">,
  year: number,
  month: number,
  day: number,
): boolean {
  if (!cron.months.includes(month)) return false;
  const dayOfMonthMatches = cron.daysOfMonth.includes(day);
  const dayOfWeekMatches = cron.daysOfWeek.includes(dayOfWeek(year, month, day));
  if (!cron.dayOfMonthWildcard && !cron.dayOfWeekWildcard) {
    return dayOfMonthMatches || dayOfWeekMatches;
  }
  return dayOfMonthMatches && dayOfWeekMatches;
}

function allowsConsecutiveCalendarDays(
  cron: Pick<ParsedCron, "daysOfMonth" | "months" | "daysOfWeek" | "dayOfMonthWildcard" | "dayOfWeekWildcard">,
): boolean {
  if (cron.dayOfMonthWildcard && cron.dayOfWeekWildcard) {
    return true;
  }
  const start = Date.UTC(2024, 0, 1);
  let previousMatched = false;
  for (let offset = 0; offset < MAX_SEARCH_DAYS; offset += 1) {
    const date = new Date(start + offset * DAY_MS);
    const matched = matchesDay(
      cron,
      date.getUTCFullYear(),
      date.getUTCMonth() + 1,
      date.getUTCDate(),
    );
    if (matched && previousMatched) return true;
    previousMatched = matched;
  }
  return false;
}

function exceedsMinimumGap(cron: Omit<ParsedCron, "expression">): boolean {
  if (hasConsecutiveMinutes(cron.minutes)) return true;
  const minutes = cron.minutes;
  const first = minutes[0];
  const last = minutes[minutes.length - 1];
  if (first === undefined || last === undefined) return false;
  const hourSet = new Set(cron.hours);
  let adjacentHours = false;
  for (let hour = 0; hour < 23; hour += 1) {
    if (hourSet.has(hour) && hourSet.has(hour + 1)) {
      adjacentHours = true;
      break;
    }
  }
  if (!adjacentHours) {
    const wrapsDay = hourSet.has(23) && hourSet.has(0) && allowsConsecutiveCalendarDays(cron);
    if (!wrapsDay) return false;
  }
  const wrapGap = 60 - last + first;
  return wrapGap < MINIMUM_GAP_MINUTES;
}

export function parseCronExpression(expression: string): ParseResult<ParsedCron> {
  if (typeof expression !== "string") {
    return { ok: false, reason: "The cron expression must be a string." };
  }
  const normalized = expression.trim().replace(/\s+/g, " ");
  if (normalized === "") {
    return { ok: false, reason: "The cron expression is empty." };
  }
  const fields = normalized.split(" ");
  if (fields.length !== 5) {
    return { ok: false, reason: "The cron expression must have 5 fields." };
  }
  const rawMinute = fields[0] ?? "";
  const rawHour = fields[1] ?? "";
  const rawDay = fields[2] ?? "";
  const rawMonth = fields[3] ?? "";
  const rawWeekday = fields[4] ?? "";
  const minutes = parseField(rawMinute, MINUTE_FIELD);
  if (!minutes.ok) return minutes;
  const hours = parseField(rawHour, HOUR_FIELD);
  if (!hours.ok) return hours;
  const daysOfMonth = parseField(rawDay, DAY_FIELD);
  if (!daysOfMonth.ok) return daysOfMonth;
  const months = parseField(rawMonth, MONTH_FIELD);
  if (!months.ok) return months;
  const daysOfWeek = parseField(rawWeekday, WEEKDAY_FIELD);
  if (!daysOfWeek.ok) return daysOfWeek;

  const cron: Omit<ParsedCron, "expression"> = {
    minutes: minutes.value,
    hours: hours.value,
    daysOfMonth: daysOfMonth.value,
    months: months.value,
    daysOfWeek: daysOfWeek.value,
    dayOfMonthWildcard: rawDay === "*",
    dayOfWeekWildcard: rawWeekday === "*",
  };
  if (exceedsMinimumGap(cron)) {
    return { ok: false, reason: MINIMUM_GAP_REASON };
  }
  return { ok: true, value: { expression: normalized, ...cron } };
}

interface LocalParts {
  readonly year: number;
  readonly month: number;
  readonly day: number;
  readonly hour: number;
  readonly minute: number;
  readonly second: number;
}

const formatters = new Map<string, Intl.DateTimeFormat>();

function formatterFor(timeZone: string): Intl.DateTimeFormat {
  const cached = formatters.get(timeZone);
  if (cached !== undefined) return cached;
  const formatter = new Intl.DateTimeFormat("en-US", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hourCycle: "h23",
  });
  formatters.set(timeZone, formatter);
  return formatter;
}

function localPartsAt(utcMs: number, timeZone: string): LocalParts {
  const parts = formatterFor(timeZone).formatToParts(new Date(utcMs));
  let year = 0;
  let month = 0;
  let day = 0;
  let hour = 0;
  let minute = 0;
  let second = 0;
  for (const part of parts) {
    switch (part.type) {
      case "year":
        year = Number(part.value);
        break;
      case "month":
        month = Number(part.value);
        break;
      case "day":
        day = Number(part.value);
        break;
      case "hour":
        hour = Number(part.value);
        break;
      case "minute":
        minute = Number(part.value);
        break;
      case "second":
        second = Number(part.value);
        break;
      default:
        break;
    }
  }
  if (hour === 24) hour = 0;
  return { year, month, day, hour, minute, second };
}

function localWallKey(parts: LocalParts): number {
  return Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second);
}

function offsetAt(utcMs: number, timeZone: string): number {
  return localWallKey(localPartsAt(utcMs, timeZone)) - utcMs;
}

function matchesTarget(parts: LocalParts, year: number, month: number, day: number, hour: number, minute: number): boolean {
  return (
    parts.year === year &&
    parts.month === month &&
    parts.day === day &&
    parts.hour === hour &&
    parts.minute === minute
  );
}

export function resolveLocalWallTimeToUtcMs(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  timeZone: string,
): number {
  const targetWall = Date.UTC(year, month - 1, day, hour, minute, 0);
  const offsets = new Set<number>();
  const sampleHours = [-36, -24, -12, -2, -1, 0, 1, 2, 12, 24, 36];
  for (const delta of sampleHours) {
    offsets.add(offsetAt(targetWall + delta * 3_600_000, timeZone));
  }
  const candidates = new Set<number>();
  for (const offset of offsets) {
    const candidate = targetWall - offset;
    if (matchesTarget(localPartsAt(candidate, timeZone), year, month, day, hour, minute)) {
      candidates.add(candidate);
    }
  }
  if (candidates.size > 0) {
    let earliest = Number.POSITIVE_INFINITY;
    for (const candidate of candidates) {
      if (candidate < earliest) earliest = candidate;
    }
    return earliest;
  }
  // The wall time falls inside a spring-forward gap: find the first valid
  // instant at or after the jump, to the exact minute.
  let low = Math.floor((targetWall - 48 * 3_600_000) / MINUTE_MS);
  let high = Math.ceil((targetWall + 48 * 3_600_000) / MINUTE_MS);
  while (low < high) {
    const middle = Math.floor((low + high) / 2);
    const wall = localWallKey(localPartsAt(middle * MINUTE_MS, timeZone));
    if (wall >= targetWall) high = middle;
    else low = middle + 1;
  }
  return low * MINUTE_MS;
}

export function nextCronRunAfter(parsedCron: ParsedCron, timeZone: string, afterUtcMs: number): string | null {
  const startParts = localPartsAt(afterUtcMs, timeZone);
  const startDay = Date.UTC(startParts.year, startParts.month - 1, startParts.day);
  for (let dayOffset = 0; dayOffset <= MAX_SEARCH_DAYS; dayOffset += 1) {
    const date = new Date(startDay + dayOffset * DAY_MS);
    const year = date.getUTCFullYear();
    const month = date.getUTCMonth() + 1;
    const day = date.getUTCDate();
    if (!matchesDay(parsedCron, year, month, day)) continue;
    for (const hour of parsedCron.hours) {
      for (const minute of parsedCron.minutes) {
        const resolved = resolveLocalWallTimeToUtcMs(year, month, day, hour, minute, timeZone);
        if (resolved > afterUtcMs) {
          return new Date(resolved).toISOString();
        }
      }
    }
  }
  return null;
}

export function computeNextRunAt(
  schedule: RoutineSchedule,
  timeZone: string,
  afterIso: string,
  anchorIso?: string,
): string | null {
  if (schedule.type === "cron") {
    const parsed = parseCronExpression(schedule.expression);
    if (!parsed.ok) return null;
    return nextCronRunAfter(parsed.value, timeZone, Date.parse(afterIso));
  }
  const afterMs = Date.parse(afterIso);
  const step = schedule.everyMinutes * MINUTE_MS;
  if (anchorIso !== undefined) {
    const anchorMs = Date.parse(anchorIso);
    if (anchorMs > afterMs) return anchorIso;
    const steps = Math.floor((afterMs - anchorMs) / step) + 1;
    return new Date(anchorMs + steps * step).toISOString();
  }
  return new Date(afterMs + step).toISOString();
}
