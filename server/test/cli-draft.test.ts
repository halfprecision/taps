import { describe, expect, test } from "bun:test";
import { ReplyDraft } from "../src/providers/cli/draft.ts";
import { replyEvents } from "../src/providers/cli/protocol.ts";
import { parseSendMessage } from "../src/turns/send-message.ts";
import type { ProviderEvent } from "../src/providers/types.ts";

function replyFor(argumentsText: string, name = "send_message"): string {
  return JSON.stringify({ calls: [{ name, arguments: argumentsText }] });
}

function deltas(events: readonly ProviderEvent[], index: number): string {
  let out = "";
  for (const event of events) {
    if (event.type === "tool_call_delta" && event.index === index) out += event.argumentsDelta;
  }
  return out;
}

/** Pushes a fragment, appending events to history and checking every drafted call is still a JSON prefix. */
function pushTracked(draft: ReplyDraft, fragment: string, history: ProviderEvent[]): ProviderEvent[] {
  const events = draft.push(fragment);
  history.push(...events);
  const indexes = new Set<number>();
  for (const event of history) {
    if (event.type === "tool_call_start") indexes.add(event.index);
  }
  for (const index of indexes) {
    const emitted = deltas(history, index);
    if (emitted !== "") expect(() => JSON.parse(`${emitted}"}`)).not.toThrow();
  }
  return events;
}

function assertSingleCall(events: readonly ProviderEvent[], expectedArgs: string): void {
  const starts = events.filter((event) => event.type === "tool_call_start" && event.index === 0);
  const ends = events.filter((event) => event.type === "tool_call_end" && event.index === 0);
  expect(starts).toHaveLength(1);
  expect(ends).toHaveLength(1);
  expect(starts[0]?.type === "tool_call_start" ? starts[0].id : "").toMatch(/^call_/);
  expect(deltas(events, 0)).toBe(expectedArgs);
  const finishIndex = events.findIndex((event) => event.type === "finish");
  expect(finishIndex).toBe(events.length - 1);
  expect(events[finishIndex]).toEqual({ type: "finish", reason: "tool_calls" });
  expect(events.findIndex((event) => event.type === "tool_call_end")).toBeLessThan(finishIndex);
}

describe("ReplyDraft early drafting", () => {
  const innerArgs = String.raw`{"text":"a\nb\"c\\d\/e\u00e9\uD83D\uDE00😀ü中文"}`;
  const reply = replyFor(innerArgs);

  test("whole reply, character by character and every two-way split agree with the final arguments", () => {
    const finalEvents = replyEvents(reply);
    const finalArgs = deltas(finalEvents, 0);
    expect(finalArgs).toBe(innerArgs);

    const modes: Array<(draft: ReplyDraft, history: ProviderEvent[]) => ProviderEvent[]> = [
      (draft, history) => {
        const events = pushTracked(draft, reply, history);
        return [...events, ...draft.finish(finalEvents)];
      },
      (draft, history) => {
        const events: ProviderEvent[] = [];
        for (let i = 0; i < reply.length; i += 1) {
          events.push(...pushTracked(draft, reply[i] ?? "", history));
        }
        return [...events, ...draft.finish(finalEvents)];
      },
    ];
    for (let split = 0; split <= reply.length; split += 1) {
      modes.push((draft, history) => {
        const events = [
          ...pushTracked(draft, reply.slice(0, split), history),
          ...pushTracked(draft, reply.slice(split), history),
        ];
        return [...events, ...draft.finish(finalEvents)];
      });
    }

    for (const run of modes) {
      const draft = new ReplyDraft();
      const history: ProviderEvent[] = [];
      const events = run(draft, history);
      assertSingleCall(events, finalArgs);
    }
  });

  test("pretty-printed whitespace is accepted", () => {
    const pretty = `\n  {\n    "calls" : [\n      { "name" : "send_message", "arguments" : ${JSON.stringify(innerArgs)} }\n    ]\n  }\n`;
    const draft = new ReplyDraft();
    const history: ProviderEvent[] = [];
    const early = pushTracked(draft, pretty, history);
    expect(deltas(history, 0)).toContain('"text"');
    const events = [...early, ...draft.finish(replyEvents(pretty))];
    assertSingleCall(events, innerArgs);
  });

  test("two send_message calls are drafted on their own indexes", () => {
    const args0 = '{"text":"first"}';
    const args1 = '{"text":"second"}';
    const full = JSON.stringify({
      calls: [
        { name: "send_message", arguments: args0 },
        { name: "send_message", arguments: args1 },
      ],
    });
    const finalEvents = replyEvents(full);
    const draft = new ReplyDraft();
    const history: ProviderEvent[] = [];
    const early: ProviderEvent[] = [];
    for (let i = 0; i < full.length; i += 3) {
      early.push(...pushTracked(draft, full.slice(i, i + 3), history));
    }
    const events = [...early, ...draft.finish(finalEvents)];
    expect(deltas(events, 0)).toBe(args0);
    expect(deltas(events, 1)).toBe(args1);
    for (const index of [0, 1]) {
      expect(events.filter((event) => event.type === "tool_call_start" && event.index === index)).toHaveLength(1);
      expect(events.filter((event) => event.type === "tool_call_end" && event.index === index)).toHaveLength(1);
    }
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("a memory call followed by send_message drafts only the second call", () => {
    const full = JSON.stringify({
      calls: [
        { name: "recall_memory", arguments: '{"query":"x"}' },
        { name: "send_message", arguments: '{"text":"hello"}' },
      ],
    });
    const finalEvents = replyEvents(full);
    const draft = new ReplyDraft();
    const history: ProviderEvent[] = [];
    const early = pushTracked(draft, full, history);
    expect(early.some((event) => event.type === "tool_call_start" && event.index === 0)).toBe(false);
    expect(early.some((event) => event.type === "tool_call_start" && event.index === 1)).toBe(true);
    const events = [...early, ...draft.finish(finalEvents)];
    expect(deltas(events, 0)).toBe('{"query":"x"}');
    expect(deltas(events, 1)).toBe('{"text":"hello"}');
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("arguments before name, an escaped name, object arguments, unknown keys, plain text and fences behave safely", () => {
    const escapedNameReply = '{"calls":[{"name":"send\\u005fmessage","arguments":"{\\"text\\":\\"hi\\"}"}]}';
    const cases: Array<{ full: string; createsEarly: boolean; finalArgs: string | null }> = [
      {
        full: JSON.stringify({ calls: [{ arguments: '{"text":"hi"}', name: "send_message" }] }),
        createsEarly: false,
        finalArgs: '{"text":"hi"}',
      },
      { full: escapedNameReply, createsEarly: true, finalArgs: '{"text":"hi"}' },
      {
        full: JSON.stringify({ calls: [{ name: "send_message", arguments: { text: "hi" } }] }),
        createsEarly: false,
        finalArgs: '{"text":"hi"}',
      },
      {
        full: JSON.stringify({ calls: [{ extra: "x", name: "send_message", arguments: '{"text":"hi"}' }] }),
        createsEarly: false,
        finalArgs: '{"text":"hi"}',
      },
      { full: "plain text", createsEarly: false, finalArgs: null },
      {
        full: '```json\n{"calls":[{"name":"send_message","arguments":"{\\"text\\":\\"hi\\"}"}]}\n```',
        createsEarly: false,
        finalArgs: '{"text":"hi"}',
      },
    ];
    for (const item of cases) {
      const finalEvents = replyEvents(item.full);
      const draft = new ReplyDraft();
      const history: ProviderEvent[] = [];
      const early = pushTracked(draft, item.full, history);
      const starts = early.filter((event) => event.type === "tool_call_start");
      expect(starts.length > 0, item.full).toBe(item.createsEarly);
      const events = [...early, ...draft.finish(finalEvents)];
      expect(events[events.length - 1]?.type, item.full).toBe("finish");
      if (item.finalArgs !== null) {
        expect(deltas(events, 0), item.full).toBe(item.finalArgs);
      }
      if (!item.createsEarly) {
        expect(early, item.full).toEqual([]);
      }
    }
  });

  test("bad inner escapes, raw newlines and empty text never throw or invent text", () => {
    const cases = ['{"text":"a\\xb"}', '{"text":"a\nb"}', '{"text":""}'];
    for (const args of cases) {
      const full = replyFor(args);
      const finalEvents = replyEvents(full);
      const draft = new ReplyDraft();
      const history: ProviderEvent[] = [];
      const early = pushTracked(draft, full, history);
      const events = [...early, ...draft.finish(finalEvents)];
      expect(deltas(events, 0)).toBe(args);
      expect(events.filter((event) => event.type === "tool_call_end")).toHaveLength(1);
      expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
      if (args === '{"text":""}') expect(early).toEqual([]);
      if (args !== '{"text":""}') expect(deltas(early, 0)).toBe('{"text":"a');
    }
  });

  test("a bad outer escape makes the scanner stop without an exception", () => {
    const draft = new ReplyDraft();
    const full = '{"calls":[{"name":"send_message","arguments":"{\\"text\\":\\"a\\\\x\\"}"}]}';
    expect(() => draft.push(full)).not.toThrow();
    const events = draft.finish(replyEvents(full));
    expect(events[events.length - 1]?.type).toBe("finish");
  });
});

describe("ReplyDraft finish merging", () => {
  test("repairs a diverged send_message with a duplicate text key", () => {
    const draft = new ReplyDraft();
    const first = '{"calls":[{"name":"send_message","arguments":"{\\"text\\":\\"Wrong';
    const history: ProviderEvent[] = [];
    const early = pushTracked(draft, first, history);
    expect(early.some((event) => event.type === "tool_call_delta")).toBe(true);
    const full = replyFor('{"text":"Right"}');
    const events = [...early, ...draft.finish(replyEvents(full))];
    const combined = deltas(events, 0);
    const parsed = parseSendMessage(combined);
    expect(parsed).toEqual({ ok: true, text: "Right" });
    expect(events.filter((event) => event.type === "tool_call_start")).toHaveLength(1);
    expect(events.filter((event) => event.type === "tool_call_end")).toHaveLength(1);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
  });

  test("withdraws when the final reply is plain text, has no calls, or has another tool at that position", () => {
    const prefix = '{"calls":[{"name":"send_message","arguments":"{\\"text\\":\\"Hi"}';
    const cases = [
      { finalReply: "plain answer", hasFinalCall: false },
      { finalReply: JSON.stringify({ calls: [] }), hasFinalCall: false },
      {
        finalReply: JSON.stringify({ calls: [{ name: "recall_memory", arguments: '{"query":"x"}' }] }),
        hasFinalCall: true,
      },
    ];
    for (const item of cases) {
      const draft = new ReplyDraft();
      const history: ProviderEvent[] = [];
      const early = pushTracked(draft, prefix, history);
      expect(early.some((event) => event.type === "tool_call_start")).toBe(true);
      const finalEvents = replyEvents(item.finalReply);
      const events = [...early, ...draft.finish(finalEvents)];
      const startIndexes = events
        .filter((event) => event.type === "tool_call_start")
        .map((event) => (event.type === "tool_call_start" ? event.index : -1));
      const endIndexes = events
        .filter((event) => event.type === "tool_call_end")
        .map((event) => (event.type === "tool_call_end" ? event.index : -1));
      for (const index of startIndexes) {
        expect(endIndexes.filter((value) => value === index)).toHaveLength(1);
      }
      expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
      const firstEnd = events.findIndex((event) => event.type === "tool_call_end");
      expect(firstEnd).toBeGreaterThanOrEqual(0);
      if (item.hasFinalCall) {
        const firstFreshStart = events.findIndex(
          (event, index) => index > firstEnd && event.type === "tool_call_start",
        );
        expect(firstFreshStart).toBeGreaterThan(firstEnd);
        expect(firstFreshStart).toBeLessThan(events.length - 1);
        const fresh = events[firstFreshStart];
        if (fresh?.type === "tool_call_start") expect(fresh.index).toBe(1);
      } else {
        const textIndex = events.findIndex((event) => event.type === "text_delta");
        if (textIndex !== -1) {
          expect(textIndex).toBeGreaterThan(firstEnd);
          expect(textIndex).toBeLessThan(events.length - 1);
        }
      }
    }
  });

  test("restart starts over before any output and freezes after output", () => {
    const draft = new ReplyDraft();
    expect(draft.push('{"calls":[{"name":"send_message","arguments":"{\\"text\\":\\"')).toEqual([]);
    draft.restart();
    const full = replyFor('{"text":"Fresh"}');
    const history: ProviderEvent[] = [];
    const early = pushTracked(draft, full, history);
    expect(deltas(early, 0)).toContain("Fresh");
    const events = [...early, ...draft.finish(replyEvents(full))];
    expect(deltas(events, 0)).toBe('{"text":"Fresh"}');

    const frozen = new ReplyDraft();
    const old = '{"calls":[{"name":"send_message","arguments":"{\\"text\\":\\"Old';
    const firstHistory: ProviderEvent[] = [];
    const first = pushTracked(frozen, old, firstHistory);
    expect(first.some((event) => event.type === "tool_call_start")).toBe(true);
    frozen.restart();
    expect(frozen.push(replyFor('{"text":"New"}'))).toEqual([]);
    const repaired = [...first, ...frozen.finish(replyEvents(replyFor('{"text":"New"}')))];
    expect(parseSendMessage(deltas(repaired, 0))).toEqual({ ok: true, text: "New" });
  });
});
