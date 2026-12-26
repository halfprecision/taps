import { randomUUID } from "node:crypto";
import { parseSendMessage, SEND_MESSAGE_TOOL_NAME } from "../../turns/send-message.ts";
import type { ProviderEvent } from "../types.ts";

function isWhitespace(c: string): boolean {
  return c === " " || c === "\t" || c === "\n" || c === "\r";
}

function hexValue(c: string): number {
  const code = c.charCodeAt(0);
  if (code >= 48 && code <= 57) return code - 48;
  if (code >= 65 && code <= 70) return code - 55;
  if (code >= 97 && code <= 102) return code - 87;
  return -1;
}

const SIMPLE_ESCAPES: ReadonlyMap<string, string> = new Map([
  ['"', '"'],
  ["\\", "\\"],
  ["/", "/"],
  ["b", "\b"],
  ["f", "\f"],
  ["n", "\n"],
  ["r", "\r"],
  ["t", "\t"],
]);

function isHighSurrogate(char: string): boolean {
  const code = char.charCodeAt(0);
  return char.length === 1 && code >= 0xd800 && code <= 0xdbff;
}

function isLowSurrogate(char: string): boolean {
  const code = char.charCodeAt(0);
  return char.length === 1 && code >= 0xdc00 && code <= 0xdfff;
}

const HEAD_TAIL = 'text"';

type HeadState = "start" | "keyStart" | "key" | "colonStart" | "valueStart";
type GatePhase = "head" | "body" | "closed";
type GateMode = "normal" | "escape" | "unicode";

/** Turns the growing arguments of one drafted send_message call into safe early events. */
class DraftGate {
  readonly index: number;
  private phase: GatePhase = "head";
  private headState: HeadState = "start";
  private headKeyIndex = 0;
  private seen = 0;
  private head = "";
  private out = "";
  private mode: GateMode = "normal";
  private unicodeDigits = "";
  private unicodeValue = 0;
  private pendingHighRaw: string | null = null;
  private started = false;
  private id = "";
  private sentText = "";

  constructor(index: number) {
    this.index = index;
  }

  get wasStarted(): boolean {
    return this.started;
  }

  get idValue(): string {
    return this.id;
  }

  get sent(): string {
    return this.sentText;
  }

  feed(c: string): void {
    if (this.phase === "closed") return;
    if (this.phase === "head") {
      this.feedHead(c);
      return;
    }
    this.feedBody(c);
  }

  private feedHead(c: string): void {
    this.seen += 1;
    let alive = true;
    switch (this.headState) {
      case "start":
        if (isWhitespace(c)) this.head += c;
        else if (c === "{") {
          this.head += c;
          this.headState = "keyStart";
        } else alive = false;
        break;
      case "keyStart":
        if (isWhitespace(c)) this.head += c;
        else if (c === '"') {
          this.head += c;
          this.headState = "key";
          this.headKeyIndex = 0;
        } else alive = false;
        break;
      case "key": {
        const expected = HEAD_TAIL[this.headKeyIndex];
        if (expected !== undefined && c === expected) {
          this.head += c;
          this.headKeyIndex += 1;
          if (this.headKeyIndex === HEAD_TAIL.length) this.headState = "colonStart";
        } else alive = false;
        break;
      }
      case "colonStart":
        if (isWhitespace(c)) this.head += c;
        else if (c === ":") {
          this.head += c;
          this.headState = "valueStart";
        } else alive = false;
        break;
      case "valueStart":
        if (isWhitespace(c)) this.head += c;
        else if (c === '"') {
          this.head += c;
          this.phase = "body";
        } else alive = false;
        break;
    }
    if (!alive) {
      this.phase = "closed";
      return;
    }
    if (this.phase === "head" && this.seen >= 256) this.phase = "closed";
  }

  private feedBody(c: string): void {
    if (this.mode === "normal") {
      if (c === '"') {
        this.flushPendingHigh();
        this.phase = "closed";
        return;
      }
      if (c === "\\") {
        this.mode = "escape";
        return;
      }
      if (c.charCodeAt(0) < 0x20) {
        this.phase = "closed";
        return;
      }
      this.emitUnit(c, c);
      return;
    }
    if (this.mode === "escape") {
      if (c === "u") {
        this.mode = "unicode";
        this.unicodeDigits = "";
        this.unicodeValue = 0;
        return;
      }
      const decoded = SIMPLE_ESCAPES.get(c);
      if (decoded === undefined) {
        this.phase = "closed";
        return;
      }
      this.mode = "normal";
      this.emitUnit(`\\${c}`, decoded);
      return;
    }
    const digit = hexValue(c);
    if (digit === -1) {
      this.phase = "closed";
      return;
    }
    this.unicodeDigits += c;
    this.unicodeValue = this.unicodeValue * 16 + digit;
    if (this.unicodeDigits.length === 4) {
      this.mode = "normal";
      const decoded = String.fromCharCode(this.unicodeValue);
      this.emitUnit(`\\u${this.unicodeDigits}`, decoded);
    }
  }

  private emitUnit(raw: string, decoded: string): void {
    if (this.pendingHighRaw !== null) {
      if (isLowSurrogate(decoded)) {
        const combined = this.pendingHighRaw + raw;
        this.pendingHighRaw = null;
        this.out += combined;
        return;
      }
      this.out += this.pendingHighRaw;
      this.pendingHighRaw = null;
    }
    if (isHighSurrogate(decoded)) {
      this.pendingHighRaw = raw;
      return;
    }
    this.out += raw;
  }

  private flushPendingHigh(): void {
    if (this.pendingHighRaw === null) return;
    this.out += this.pendingHighRaw;
    this.pendingHighRaw = null;
  }

  drain(events: ProviderEvent[]): void {
    if (this.out === "") return;
    const chunk = this.out;
    this.out = "";
    if (!this.started) {
      this.started = true;
      this.id = `call_${randomUUID()}`;
      events.push({ type: "tool_call_start", index: this.index, id: this.id, name: SEND_MESSAGE_TOOL_NAME });
      this.sentText = this.head + chunk;
      events.push({ type: "tool_call_delta", index: this.index, argumentsDelta: this.sentText });
      return;
    }
    this.sentText += chunk;
    events.push({ type: "tool_call_delta", index: this.index, argumentsDelta: chunk });
  }
}

type OuterState =
  | "rootStart"
  | "rootKey"
  | "rootColon"
  | "rootArray"
  | "arrayValueOrEnd"
  | "arrayValue"
  | "arrayCommaOrEnd"
  | "callKeyOrEnd"
  | "callKey"
  | "callColon"
  | "callValue"
  | "callCommaOrEnd"
  | "rootEnd"
  | "done"
  | "dead";

type StringRole = "rootKey" | "callKey" | "name" | "arguments";
type StringMode = "normal" | "escape" | "unicode";

/** Scans the raw reply JSON character by character and feeds drafted send_message arguments to a gate. */
class ReplyScanner {
  state: OuterState = "rootStart";
  dead = false;
  readonly gates: DraftGate[] = [];
  private stringRole: StringRole | null = null;
  private stringMode: StringMode = "normal";
  private stringBuffer = "";
  private unicodeDigits = 0;
  private unicodeValue = 0;
  private callIndex = 0;
  private nextCallIndex = 0;
  private nameSeen = false;
  private argumentsSeen = false;
  private callName = "";
  private hasName = false;
  private activeGate: DraftGate | null = null;

  feed(c: string): void {
    if (this.dead || this.state === "dead" || this.state === "done") return;
    if (this.stringRole !== null) {
      this.feedString(c);
      return;
    }
    switch (this.state) {
      case "rootStart":
        if (isWhitespace(c)) return;
        if (c === "{") this.state = "rootKey";
        else this.die();
        return;
      case "rootKey":
        if (isWhitespace(c)) return;
        if (c === '"') this.startString("rootKey");
        else this.die();
        return;
      case "rootColon":
        if (isWhitespace(c)) return;
        if (c === ":") this.state = "rootArray";
        else this.die();
        return;
      case "rootArray":
        if (isWhitespace(c)) return;
        if (c === "[") this.state = "arrayValueOrEnd";
        else this.die();
        return;
      case "arrayValueOrEnd":
        if (isWhitespace(c)) return;
        if (c === "]") this.state = "rootEnd";
        else if (c === "{") this.startCall();
        else this.die();
        return;
      case "arrayValue":
        if (isWhitespace(c)) return;
        if (c === "{") this.startCall();
        else this.die();
        return;
      case "arrayCommaOrEnd":
        if (isWhitespace(c)) return;
        if (c === ",") this.state = "arrayValue";
        else if (c === "]") this.state = "rootEnd";
        else this.die();
        return;
      case "callKeyOrEnd":
        if (isWhitespace(c)) return;
        if (c === "}") this.closeCall();
        else if (c === '"') this.startString("callKey");
        else this.die();
        return;
      case "callKey":
        if (isWhitespace(c)) return;
        if (c === '"') this.startString("callKey");
        else this.die();
        return;
      case "callColon":
        if (isWhitespace(c)) return;
        if (c === ":") this.state = "callValue";
        else this.die();
        return;
      case "callValue":
        if (isWhitespace(c)) return;
        if (c === '"') {
          if (this.pendingKey === "name") this.startString("name");
          else {
            this.startString("arguments");
            if (this.hasName && this.callName === SEND_MESSAGE_TOOL_NAME) {
              const gate = new DraftGate(this.callIndex);
              this.gates.push(gate);
              this.activeGate = gate;
            }
          }
        } else this.die();
        return;
      case "callCommaOrEnd":
        if (isWhitespace(c)) return;
        if (c === ",") this.state = "callKey";
        else if (c === "}") this.closeCall();
        else this.die();
        return;
      case "rootEnd":
        if (isWhitespace(c)) return;
        if (c === "}") this.state = "done";
        else this.die();
        return;
      default:
        this.die();
    }
  }

  private pendingKey: "name" | "arguments" | null = null;

  private startCall(): void {
    this.callIndex = this.nextCallIndex;
    this.nextCallIndex += 1;
    this.nameSeen = false;
    this.argumentsSeen = false;
    this.callName = "";
    this.hasName = false;
    this.activeGate = null;
    this.pendingKey = null;
    this.state = "callKeyOrEnd";
  }

  private closeCall(): void {
    this.activeGate = null;
    this.state = "arrayCommaOrEnd";
  }

  private startString(role: StringRole): void {
    this.stringRole = role;
    this.stringMode = "normal";
    this.stringBuffer = "";
    this.unicodeDigits = 0;
    this.unicodeValue = 0;
  }

  private feedString(c: string): void {
    if (this.stringMode === "normal") {
      if (c === '"') {
        this.endString();
        return;
      }
      if (c === "\\") {
        this.stringMode = "escape";
        return;
      }
      if (c.charCodeAt(0) < 0x20) {
        this.die();
        return;
      }
      this.appendDecoded(c);
      return;
    }
    if (this.stringMode === "escape") {
      if (c === "u") {
        this.stringMode = "unicode";
        this.unicodeDigits = 0;
        this.unicodeValue = 0;
        return;
      }
      const decoded = SIMPLE_ESCAPES.get(c);
      if (decoded === undefined) {
        this.die();
        return;
      }
      this.stringMode = "normal";
      this.appendDecoded(decoded);
      return;
    }
    const digit = hexValue(c);
    if (digit === -1) {
      this.die();
      return;
    }
    this.unicodeValue = this.unicodeValue * 16 + digit;
    this.unicodeDigits += 1;
    if (this.unicodeDigits === 4) {
      this.stringMode = "normal";
      this.appendDecoded(String.fromCharCode(this.unicodeValue));
    }
  }

  private appendDecoded(unit: string): void {
    if (this.stringRole === "arguments") {
      this.activeGate?.feed(unit);
      return;
    }
    this.stringBuffer += unit;
  }

  private endString(): void {
    const role = this.stringRole;
    const value = this.stringBuffer;
    this.stringRole = null;
    if (role === "rootKey") {
      if (value !== "calls") {
        this.die();
        return;
      }
      this.state = "rootColon";
      return;
    }
    if (role === "callKey") {
      if (value === "name") {
        if (this.nameSeen) {
          this.die();
          return;
        }
        this.nameSeen = true;
        this.pendingKey = "name";
      } else if (value === "arguments") {
        if (this.argumentsSeen) {
          this.die();
          return;
        }
        this.argumentsSeen = true;
        this.pendingKey = "arguments";
      } else {
        this.die();
        return;
      }
      this.state = "callColon";
      return;
    }
    if (role === "name") {
      this.callName = value;
      this.hasName = true;
      this.pendingKey = null;
      this.state = "callCommaOrEnd";
      return;
    }
    if (role === "arguments") {
      this.activeGate = null;
      this.pendingKey = null;
      this.state = "callCommaOrEnd";
      return;
    }
    this.state = "callCommaOrEnd";
  }

  private die(): void {
    this.dead = true;
    this.state = "dead";
    this.stringRole = null;
    this.activeGate = null;
  }
}

interface EarlyAction {
  readonly kind: "complete" | "repair" | "withdraw";
  readonly text: string;
}

interface FinalCall {
  readonly index: number;
  readonly id: string;
  readonly name: string;
  args: string;
  readonly events: ProviderEvent[];
}

function withIndex(event: ProviderEvent, index: number): ProviderEvent {
  switch (event.type) {
    case "tool_call_start":
      return { type: "tool_call_start", index, id: event.id, name: event.name };
    case "tool_call_delta":
      return { type: "tool_call_delta", index, argumentsDelta: event.argumentsDelta };
    case "tool_call_end":
      return { type: "tool_call_end", index };
    default:
      return event;
  }
}

/**
 * Streams drafted send_message calls early from partial reply JSON and completes
 * them with the authoritative final events.
 */
export class ReplyDraft {
  private scanner = new ReplyScanner();
  private emitted = false;
  private frozen = false;

  restart(): void {
    if (this.frozen) return;
    if (this.emitted) {
      this.frozen = true;
      return;
    }
    this.scanner = new ReplyScanner();
  }

  push(fragment: string): ProviderEvent[] {
    if (this.frozen) return [];
    try {
      for (let i = 0; i < fragment.length; i += 1) {
        const c = fragment[i];
        if (c === undefined) continue;
        this.scanner.feed(c);
      }
      const events: ProviderEvent[] = [];
      for (const gate of this.scanner.gates) gate.drain(events);
      if (events.length > 0) this.emitted = true;
      return events;
    } catch {
      return [];
    }
  }

  finish(final: readonly ProviderEvent[]): ProviderEvent[] {
    const early = this.scanner.gates.filter((gate) => gate.wasStarted);
    if (early.length === 0) return final.slice();

    const callsByIndex = new Map<number, FinalCall>();
    const callOrder: number[] = [];
    const rest: ProviderEvent[] = [];
    let finishEvent: ProviderEvent | null = null;
    for (const event of final) {
      if (event.type === "tool_call_start") {
        const call: FinalCall = {
          index: event.index,
          id: event.id,
          name: event.name,
          args: "",
          events: [event],
        };
        callsByIndex.set(event.index, call);
        callOrder.push(event.index);
        continue;
      }
      if (event.type === "tool_call_delta") {
        const call = callsByIndex.get(event.index);
        if (call !== undefined) {
          call.args += event.argumentsDelta;
          call.events.push(event);
        }
        continue;
      }
      if (event.type === "tool_call_end") {
        const call = callsByIndex.get(event.index);
        if (call !== undefined) call.events.push(event);
        continue;
      }
      if (event.type === "finish") {
        finishEvent = event;
        continue;
      }
      rest.push(event);
    }

    const actions = new Map<number, EarlyAction>();
    const withdrawnEnds: ProviderEvent[] = [];
    let maxIndex = -1;
    for (const call of callsByIndex.values()) maxIndex = Math.max(maxIndex, call.index);
    let withdrawn = false;

    for (const gate of early) {
      maxIndex = Math.max(maxIndex, gate.index);
      const finalCall = callsByIndex.get(gate.index);
      if (
        finalCall !== undefined &&
        finalCall.name === SEND_MESSAGE_TOOL_NAME &&
        finalCall.args.startsWith(gate.sent)
      ) {
        actions.set(gate.index, { kind: "complete", text: finalCall.args.slice(gate.sent.length) });
        continue;
      }
      if (finalCall !== undefined && finalCall.name === SEND_MESSAGE_TOOL_NAME) {
        const parsed = parseSendMessage(finalCall.args);
        if (parsed.ok) {
          // Duplicate keys are valid JSON and the last one wins, so appending a
          // second "text" key repairs the streamed partial into the authoritative text.
          actions.set(gate.index, { kind: "repair", text: parsed.text });
          continue;
        }
      }
      actions.set(gate.index, { kind: "withdraw", text: "" });
      withdrawn = true;
      withdrawnEnds.push({ type: "tool_call_end", index: gate.index });
    }

    const events: ProviderEvent[] = [...withdrawnEnds];
    let nextFresh = maxIndex + 1;
    for (const index of callOrder) {
      const call = callsByIndex.get(index);
      if (call === undefined) continue;
      const action = actions.get(index);
      if (action === undefined) {
        events.push(...call.events);
        continue;
      }
      if (action.kind === "complete") {
        if (action.text !== "") {
          events.push({ type: "tool_call_delta", index, argumentsDelta: action.text });
        }
        events.push({ type: "tool_call_end", index });
        continue;
      }
      if (action.kind === "repair") {
        events.push({
          type: "tool_call_delta",
          index,
          argumentsDelta: `","text":${JSON.stringify(action.text)}}`,
        });
        events.push({ type: "tool_call_end", index });
        continue;
      }
      const fresh = nextFresh;
      nextFresh += 1;
      for (const callEvent of call.events) events.push(withIndex(callEvent, fresh));
    }
    for (const event of rest) events.push(event);
    if (finishEvent !== null && finishEvent.type === "finish") {
      events.push(
        withdrawn && finishEvent.reason !== "tool_calls"
          ? { type: "finish", reason: "tool_calls" }
          : finishEvent,
      );
    }
    return events;
  }
}
