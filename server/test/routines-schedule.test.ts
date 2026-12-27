import { describe, expect, test } from "bun:test";
import { parseRoutineSchedule, parseTimeZone } from "../src/domain/routines.ts";
import {
  computeNextRunAt,
  nextCronRunAfter,
  parseCronExpression,
  resolveLocalWallTimeToUtcMs,
} from "../src/routines/schedule.ts";

function parsed(expression: string) {
  const result = parseCronExpression(expression);
  if (!result.ok) throw new Error(`expected valid cron: ${result.reason}`);
  return result.value;
}

describe("cron parsing", () => {
  test("supports wildcards, steps, ranges, lists and names", () => {
    const everyQuarter = parsed("*/15 * * * *");
    expect(everyQuarter.minutes).toEqual([0, 15, 30, 45]);
    expect(everyQuarter.hours).toEqual([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23]);

    const named = parsed("0 9-17/2 * JAN-MAR MON-FRI");
    expect(named.hours).toEqual([9, 11, 13, 15, 17]);
    expect(named.months).toEqual([1, 2, 3]);
    expect(named.daysOfWeek).toEqual([1, 2, 3, 4, 5]);

    const list = parsed("0,30 8,20 1,15 * *");
    expect(list.minutes).toEqual([0, 30]);
    expect(list.hours).toEqual([8, 20]);
    expect(list.daysOfMonth).toEqual([1, 15]);

    expect(parsed("0 0 * FEB SUN").months).toEqual([2]);
    expect(parsed("0 0 * FEB SUN").daysOfWeek).toEqual([0]);
  });

  test("maps Sunday 0 and 7 to the same day", () => {
    expect(parsed("0 0 * * 0").daysOfWeek).toEqual([0]);
    expect(parsed("0 0 * * 7").daysOfWeek).toEqual([0]);
    expect(parsed("0 0 * * 5-7").daysOfWeek).toEqual([0, 5, 6]);
    expect(parsed("0 0 * * 0-7").daysOfWeek).toEqual([0, 1, 2, 3, 4, 5, 6]);
  });

  test("uses Vixie OR semantics when both day fields are restricted", () => {
    const cron = parsed("0 12 1 * 0");
    const afterFirst = nextCronRunAfter(cron, "UTC", Date.parse("2026-06-30T12:30:00.000Z"));
    expect(afterFirst).toBe("2026-07-01T12:00:00.000Z");
    const afterSunday = nextCronRunAfter(cron, "UTC", Date.parse("2026-07-01T12:30:00.000Z"));
    expect(afterSunday).toBe("2026-07-05T12:00:00.000Z");

    const onlyFirst = parsed("0 12 1 * *");
    expect(nextCronRunAfter(onlyFirst, "UTC", Date.parse("2026-07-01T12:30:00.000Z"))).toBe(
      "2026-08-01T12:00:00.000Z",
    );
  });

  test("rejects malformed and out-of-range expressions", () => {
    const invalid = [
      "",
      "* * * *",
      "* * * * * *",
      "60 * * * *",
      "* 24 * * *",
      "* * 0 * *",
      "* * 32 * *",
      "* * * 13 *",
      "* * * * 8",
      "5-1 * * * *",
      "*/0 * * * *",
      "1,,2 * * * *",
      ",1 * * * *",
      "1, * * * *",
      "1/5 * * * *",
      "* * * FOO *",
      "@daily",
    ];
    for (const expression of invalid) {
      expect(parseCronExpression(expression).ok, expression).toBe(false);
    }
  });

  test("rejects impossible dates with no upcoming match", () => {
    expect(parseRoutineSchedule({ type: "cron", expression: "0 0 31 2 *" }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "cron", expression: "0 0 30 2 *" }, "UTC").ok).toBe(false);
    expect(parseCronExpression("0 0 31 2 *").ok).toBe(true);
    expect(nextCronRunAfter(parsed("0 0 31 2 *"), "UTC", Date.parse("2026-01-01T00:00:00.000Z"))).toBeNull();
  });
});

describe("schedule validation and minimum gap", () => {
  test("enforces the 15-minute interval floor", () => {
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: 14 }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: 15 }, "UTC")).toEqual({
      ok: true,
      value: { type: "interval", everyMinutes: 15 },
    });
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: 43_200 }, "UTC").ok).toBe(true);
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: 43_201 }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: 15.5 }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: "15" }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "interval", everyMinutes: 15, extra: true }, "UTC").ok).toBe(false);
  });

  test("enforces the 15-minute cron floor including hour and midnight wrap-around", () => {
    const tooBusy = parseRoutineSchedule({ type: "cron", expression: "0,50 * * * *" }, "UTC");
    expect(tooBusy).toEqual({ ok: false, reason: "Schedule cannot run more often than every 15 minutes." });
    expect(parseCronExpression("10,20 * * * *")).toEqual({
      ok: false,
      reason: "Schedule cannot run more often than every 15 minutes.",
    });
    expect(parseCronExpression("0,55 9,10 * * *")).toEqual({
      ok: false,
      reason: "Schedule cannot run more often than every 15 minutes.",
    });
    expect(parseCronExpression("0,50 23,0 * * *")).toEqual({
      ok: false,
      reason: "Schedule cannot run more often than every 15 minutes.",
    });
    expect(parseCronExpression("0,30 * * * *").ok).toBe(true);
    expect(parseCronExpression("0,20,40 * * * *").ok).toBe(true);
    expect(parseCronExpression("0,50 23,0 1 * *").ok).toBe(true);
    expect(parseCronExpression("0 9,10 * * *").ok).toBe(true);
  });

  test("validates the schedule object and normalizes cron whitespace", () => {
    expect(parseRoutineSchedule({ type: "cron", expression: "  0   9  *  *  *  " }, "UTC")).toEqual({
      ok: true,
      value: { type: "cron", expression: "0 9 * * *" },
    });
    expect(parseRoutineSchedule({ type: "cron", expression: "0 9 * * *", extra: 1 }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "once" }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule(null, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule([], "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "cron", expression: 5 }, "UTC").ok).toBe(false);
    expect(parseRoutineSchedule({ type: "cron", expression: "0 9 * * *" }, "UTC").ok).toBe(true);
  });

  test("validates time zones", () => {
    expect(parseTimeZone(" UTC ")).toEqual({ ok: true, value: "UTC" });
    expect(parseTimeZone("Europe/Oslo")).toEqual({ ok: true, value: "Europe/Oslo" });
    expect(parseTimeZone("America/New_York")).toEqual({ ok: true, value: "America/New_York" });
    expect(parseTimeZone("")).toEqual({ ok: false, reason: expect.stringContaining("timeZone") });
    expect(parseTimeZone("Europe/Oslo ")).toEqual({ ok: true, value: "Europe/Oslo" });
    expect(parseTimeZone("not a zone").ok).toBe(false);
    expect(parseTimeZone("+01:00").ok).toBe(false);
    expect(parseTimeZone("-05:00").ok).toBe(false);
    expect(parseTimeZone("Mars/Olympus").ok).toBe(false);
    expect(parseTimeZone("x".repeat(101)).ok).toBe(false);
    expect(parseTimeZone(5).ok).toBe(false);
  });
});

describe("wall-clock resolution across DST", () => {
  test("spring-forward non-existent wall time runs once at the transition", () => {
    expect(resolveLocalWallTimeToUtcMs(2026, 3, 29, 2, 30, "Europe/Oslo")).toBe(
      Date.parse("2026-03-29T01:00:00.000Z"),
    );
    const cron = parsed("30 2 * * *");
    const first = nextCronRunAfter(cron, "Europe/Oslo", Date.parse("2026-03-28T01:30:00.000Z"));
    expect(first).toBe("2026-03-29T01:00:00.000Z");
    const second = nextCronRunAfter(cron, "Europe/Oslo", Date.parse(first ?? ""));
    expect(second).toBe("2026-03-30T00:30:00.000Z");
    expect(computeNextRunAt({ type: "cron", expression: "30 2 * * *" }, "Europe/Oslo", "2026-03-28T01:30:00.000Z")).toBe(
      "2026-03-29T01:00:00.000Z",
    );
  });

  test("fall-back ambiguous wall time runs once at its first occurrence", () => {
    expect(resolveLocalWallTimeToUtcMs(2026, 10, 25, 2, 30, "Europe/Oslo")).toBe(
      Date.parse("2026-10-25T00:30:00.000Z"),
    );
    const cron = parsed("30 2 * * *");
    let cursor = "2026-10-23T12:00:00.000Z";
    const occurrences: string[] = [];
    for (let index = 0; index < 4; index += 1) {
      const next = nextCronRunAfter(cron, "Europe/Oslo", Date.parse(cursor));
      if (next === null) throw new Error("expected a next run");
      occurrences.push(next);
      cursor = next;
    }
    expect(occurrences).toEqual([
      "2026-10-24T00:30:00.000Z",
      "2026-10-25T00:30:00.000Z",
      "2026-10-26T01:30:00.000Z",
      "2026-10-27T01:30:00.000Z",
    ]);
    expect(resolveLocalWallTimeToUtcMs(2026, 6, 15, 12, 0, "UTC")).toBe(Date.parse("2026-06-15T12:00:00.000Z"));
  });
});

describe("interval phase advancement", () => {
  test("advances without catch-up and stays strictly after the current time", () => {
    const schedule = { type: "interval", everyMinutes: 30 } as const;
    expect(computeNextRunAt(schedule, "UTC", "2026-01-01T00:00:00.000Z")).toBe("2026-01-01T00:30:00.000Z");
    expect(
      computeNextRunAt(schedule, "UTC", "2026-01-01T02:10:00.000Z", "2026-01-01T00:00:00.000Z"),
    ).toBe("2026-01-01T02:30:00.000Z");
    expect(
      computeNextRunAt(schedule, "UTC", "2026-01-01T02:30:00.000Z", "2026-01-01T00:00:00.000Z"),
    ).toBe("2026-01-01T03:00:00.000Z");
    expect(
      computeNextRunAt(schedule, "UTC", "2025-12-31T23:00:00.000Z", "2026-01-01T00:00:00.000Z"),
    ).toBe("2026-01-01T00:00:00.000Z");
  });
});
