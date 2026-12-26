import type { FinishReason, ProviderDriver, ProviderEvent, ProviderRequest } from "../../src/providers/types.ts";

/**
 * One scripted provider call. `events` are yielded in order, then `error` is
 * thrown if set. `gate` holds the call back until the promise resolves —
 * before the events, or after them when `gateAfter` is set;
 * `ignoreSignal` keeps waiting even when the signal aborts.
 */
export interface MockCall {
  readonly events?: readonly ProviderEvent[];
  readonly error?: unknown;
  readonly gate?: Promise<void>;
  readonly gateAfter?: boolean;
  readonly ignoreSignal?: boolean;
  readonly onStart?: () => void;
  readonly onEnd?: () => void;
}

function raceGate(gate: Promise<void>, signal: AbortSignal): Promise<void> {
  if (signal.aborted) return Promise.resolve();
  return new Promise((resolve) => {
    const onAbort = (): void => resolve();
    signal.addEventListener("abort", onAbort, { once: true });
    void gate.then(() => {
      signal.removeEventListener("abort", onAbort);
      resolve();
    });
  });
}

/** A scripted driver: one MockCall per stream() call, the last one repeats. Records every request. */
export class MockDriver implements ProviderDriver {
  readonly id: string;
  readonly requests: ProviderRequest[] = [];
  private readonly calls: readonly MockCall[];

  constructor(calls: readonly MockCall[], id = "mock") {
    this.calls = calls;
    this.id = id;
  }

  stream(request: ProviderRequest, signal: AbortSignal): AsyncIterable<ProviderEvent> {
    const index = this.requests.length;
    this.requests.push(request);
    const call = this.calls[Math.min(index, this.calls.length - 1)] ?? {};
    call.onStart?.();
    return this.run(call, signal);
  }

  private async *run(call: MockCall, signal: AbortSignal): AsyncIterable<ProviderEvent> {
    try {
      const waitGate = async (): Promise<void> => {
        if (call.gate === undefined) return;
        if (call.ignoreSignal === true) {
          await call.gate;
        } else {
          await raceGate(call.gate, signal);
          if (signal.aborted) throw signal.reason;
        }
      };
      if (call.gateAfter !== true) await waitGate();
      for (const event of call.events ?? []) {
        if (signal.aborted) throw signal.reason;
        yield event;
      }
      if (call.gateAfter === true) await waitGate();
      if (call.error !== undefined) throw call.error;
    } finally {
      call.onEnd?.();
    }
  }
}

/** A finish with optional private text and no tool calls. */
export function textThenFinish(text: string, reason: FinishReason = "stop"): ProviderEvent[] {
  const events: ProviderEvent[] = [];
  if (text !== "") events.push({ type: "text_delta", text });
  events.push({ type: "finish", reason });
  return events;
}

/** One complete send_message call followed by finish. */
export function sendMessageCall(text: string, callIndex = 0, callId?: string): ProviderEvent[] {
  const id = callId ?? `call_${callIndex}`;
  return [
    { type: "tool_call_start", index: callIndex, id, name: "send_message" },
    { type: "tool_call_delta", index: callIndex, argumentsDelta: JSON.stringify({ text }) },
    { type: "tool_call_end", index: callIndex },
    { type: "finish", reason: "tool_calls" },
  ];
}

/** One send_message call whose arguments arrive in fixed-size fragments. */
export function sendMessageCallFragmented(text: string, fragmentSize: number, callIndex = 0): ProviderEvent[] {
  const args = JSON.stringify({ text });
  const events: ProviderEvent[] = [
    { type: "tool_call_start", index: callIndex, id: `call_${callIndex}`, name: "send_message" },
  ];
  for (let i = 0; i < args.length; i += fragmentSize) {
    events.push({ type: "tool_call_delta", index: callIndex, argumentsDelta: args.slice(i, i + fragmentSize) });
  }
  events.push({ type: "tool_call_end", index: callIndex });
  events.push({ type: "finish", reason: "tool_calls" });
  return events;
}

/** One call to any tool with object arguments (or a raw JSON string), followed by finish. */
export function toolCall(name: string, args: unknown, callIndex = 0, callId?: string): ProviderEvent[] {
  const id = callId ?? `call_${callIndex}`;
  const raw = typeof args === "string" ? args : JSON.stringify(args);
  return [
    { type: "tool_call_start", index: callIndex, id, name },
    { type: "tool_call_delta", index: callIndex, argumentsDelta: raw },
    { type: "tool_call_end", index: callIndex },
    { type: "finish", reason: "tool_calls" },
  ];
}

/** One call to an unknown tool, followed by finish. */
export function unknownToolCall(name: string, args: string, callIndex = 0): ProviderEvent[] {
  return [
    { type: "tool_call_start", index: callIndex, id: `call_${callIndex}`, name },
    { type: "tool_call_delta", index: callIndex, argumentsDelta: args },
    { type: "tool_call_end", index: callIndex },
    { type: "finish", reason: "tool_calls" },
  ];
}
