import type { JsonObject, JsonValue } from "../domain/blocks.ts";
import { isRecord } from "../domain/blocks.ts";
import {
  APPROVAL_DETAIL_LIMIT,
  APPROVAL_FACT_LIMIT,
  APPROVAL_TITLE_LIMIT,
  APPROVAL_VALUE_LIMIT,
  type ApprovalFact,
  type ApprovalRisk,
} from "../domain/approvals.ts";
import { wellFormedSlice } from "../mcp/errors.ts";
import { FINAL_VERBS, PUBLISH_WORDS, approvalRisk, splitWords, type ToolClass } from "./classify.ts";

const ACTION_VERBS: ReadonlySet<string> = new Set([
  "add",
  "archive",
  "cancel",
  "change",
  "close",
  "create",
  "delete",
  "deploy",
  "draft",
  "edit",
  "invite",
  "lower",
  "mark",
  "merge",
  "move",
  "open",
  "pause",
  "pay",
  "play",
  "post",
  "publish",
  "raise",
  "remove",
  "rename",
  "reply",
  "save",
  "schedule",
  "send",
  "set",
  "share",
  "start",
  "stop",
  "submit",
  "turn",
  "update",
  "write",
  ...FINAL_VERBS,
  ...PUBLISH_WORDS,
]);

export interface ActionPresentationInput {
  readonly connectorId: string;
  readonly connectorName: string;
  readonly toolName: string;
  readonly toolTitle: string | null;
  readonly toolClass: ToolClass;
  readonly args: JsonObject;
}

export interface Presentation {
  readonly title: string;
  readonly detail: string;
  readonly facts: readonly ApprovalFact[];
  readonly factsCut: boolean;
  readonly actionLabel: string;
  readonly risk: ApprovalRisk;
}

function capitalize(text: string): string {
  if (text === "") return text;
  return text.charAt(0).toUpperCase() + text.slice(1);
}

function labelFromWords(words: readonly string[]): string {
  if (words.length === 0) return "";
  return `${capitalize(words[0] ?? "")}${words.length > 1 ? ` ${words.slice(1).join(" ")}` : ""}`;
}

function humanToolName(input: ActionPresentationInput): string {
  const connectorWords = new Set([...splitWords(input.connectorId), ...splitWords(input.connectorName)]);
  const rawTitle = input.toolTitle?.trim() ?? "";
  if (rawTitle !== "") {
    const words = rawTitle.split(/\s+/);
    if (words.length > 1 && connectorWords.has((words[0] ?? "").toLowerCase())) {
      words.shift();
    }
    const joined = words.join(" ");
    return capitalize(joined);
  }
  const words = splitWords(input.toolName);
  if (words.length > 1 && connectorWords.has(words[0] ?? "")) words.shift();
  const joined = words.join(" ");
  return joined === "" ? capitalize(input.toolName.trim()) : capitalize(joined);
}

function cardTitle(human: string): string {
  const trimmed = human.trim();
  const base = trimmed.endsWith("?") ? trimmed.slice(0, -1).trimEnd() : trimmed;
  if (base.length + 1 <= APPROVAL_TITLE_LIMIT) return `${base}?`;
  return `${wellFormedSlice(base, APPROVAL_TITLE_LIMIT - 1).trimEnd()}?`;
}

function actionLabelFor(human: string, args: JsonObject): string {
  const first = splitWords(human)[0] ?? "";
  if (!ACTION_VERBS.has(first)) return "Do it";
  const label = capitalize(first);
  if (!FINAL_VERBS.has(first)) return label;
  const arrays = Object.values(args).filter((value) => Array.isArray(value));
  if (arrays.length === 1) {
    const only = arrays[0];
    if (Array.isArray(only) && only.length >= 2) return `${label} ${only.length}`;
  }
  return label;
}

function formatScalar(value: string | number | boolean | null): string {
  if (value === null) return "None";
  if (typeof value === "boolean") return value ? "Yes" : "No";
  if (typeof value === "number") return String(value);
  return value.toWellFormed();
}

function compactJson(value: JsonValue): string {
  return JSON.stringify(value).toWellFormed();
}

function isScalar(value: unknown): value is string | number | boolean | null {
  return value === null || typeof value === "string" || typeof value === "number" || typeof value === "boolean";
}

interface RawFact {
  readonly label: string;
  readonly value: string;
}

function plainLabel(words: readonly string[]): string {
  return labelFromWords(words.map((word) => word.toLowerCase()));
}

function prefixPair(key: string): { readonly base: string; readonly candidates: readonly string[] } | null {
  const match = /^(old|previous|current)(_?)(.+)$/.exec(key);
  if (match === null) return null;
  const separator = match[2] ?? "";
  const base = match[3] ?? "";
  if (base === "") return null;
  const newCandidate = separator === "_" ? `new_${base}` : `new${capitalize(base)}`;
  const plainCandidate = separator === "_" ? base : `${base.charAt(0).toLowerCase()}${base.slice(1)}`;
  return { base, candidates: [newCandidate, plainCandidate] };
}

interface ResolvedPair {
  readonly oldKey: string;
  readonly newKey: string;
  readonly labelWords: readonly string[];
}

function resolvePairs(keys: readonly string[]): {
  readonly at: Map<number, ResolvedPair>;
  readonly skipped: Set<number>;
} {
  const at = new Map<number, ResolvedPair>();
  const skipped = new Set<number>();
  const used = new Set<number>();
  const from = keys.indexOf("from");
  const to = keys.indexOf("to");
  if (from !== -1 && to !== -1 && from !== to) {
    used.add(from);
    used.add(to);
    const first = Math.min(from, to);
    skipped.add(Math.max(from, to));
    at.set(first, { oldKey: "from", newKey: "to", labelWords: ["from", "to"] });
  }
  for (let index = 0; index < keys.length; index += 1) {
    if (used.has(index)) continue;
    const key = keys[index] ?? "";
    const pair = prefixPair(key);
    if (pair === null) continue;
    let partner = -1;
    let partnerKey = "";
    for (const candidate of pair.candidates) {
      const found = keys.indexOf(candidate);
      if (found !== -1 && found !== index && !used.has(found)) {
        partner = found;
        partnerKey = candidate;
        break;
      }
    }
    if (partner === -1) continue;
    used.add(index);
    used.add(partner);
    const first = Math.min(index, partner);
    const pairLabel = splitWords(pair.base);
    at.set(first, {
      oldKey: key,
      newKey: partnerKey,
      labelWords: pairLabel.length === 0 ? splitWords(key) : pairLabel,
    });
    skipped.add(first === index ? partner : index);
  }
  return { at, skipped };
}

function emitScalarFact(out: RawFact[], labelWords: readonly string[], value: string): void {
  out.push({ label: plainLabel(labelWords), value });
}

function emitValue(out: RawFact[], labelWords: readonly string[], value: JsonValue, level: number): void {
  if (isScalar(value)) {
    emitScalarFact(out, labelWords, formatScalar(value));
    return;
  }
  if (Array.isArray(value)) {
    if (value.length === 0) {
      emitScalarFact(out, labelWords, "None");
      return;
    }
    if (value.every((item) => isScalar(item))) {
      for (let index = 0; index < value.length; index += 1) {
        const item = value[index];
        if (!isScalar(item)) continue;
        out.push({
          label: index === 0 ? plainLabel(labelWords) : "",
          value: formatScalar(item),
        });
      }
      return;
    }
    emitScalarFact(out, labelWords, compactJson(value));
    return;
  }
  const keys = Object.keys(value);
  if (keys.length === 0) {
    emitScalarFact(out, labelWords, "None");
    return;
  }
  if (level + 1 > 3) {
    emitScalarFact(out, labelWords, compactJson(value));
    return;
  }
  collectObject(out, value, labelWords, level + 1);
}

function collectObject(out: RawFact[], object: JsonObject, prefixWords: readonly string[], level: number): void {
  const keys = Object.keys(object);
  const pairs = resolvePairs(keys);
  for (let index = 0; index < keys.length; index += 1) {
    if (pairs.skipped.has(index)) continue;
    const key = keys[index] ?? "";
    const value = object[key] ?? null;
    const pair = pairs.at.get(index);
    if (pair !== undefined) {
      const oldValue = object[pair.oldKey] ?? null;
      const newValue = object[pair.newKey] ?? null;
      const pathWords = [...prefixWords, ...pair.labelWords];
      const oldText = isScalar(oldValue) ? formatScalar(oldValue) : compactJson(oldValue);
      const newText = isScalar(newValue) ? formatScalar(newValue) : compactJson(newValue);
      emitScalarFact(out, pathWords, `${oldText} → ${newText}`);
      continue;
    }
    const pathWords = [...prefixWords, ...splitWords(key)];
    if (isRecord(value)) {
      const child = value as JsonObject;
      const childKeys = Object.keys(child);
      if (childKeys.length === 0) {
        emitScalarFact(out, pathWords, "None");
      } else if (level < 2) {
        collectObject(out, child, pathWords, level + 1);
      } else {
        emitScalarFact(out, pathWords, compactJson(child));
      }
      continue;
    }
    emitValue(out, pathWords, value, level);
  }
}

function cutFactLabel(label: string): { readonly label: string; readonly cut: boolean } {
  const normalized = label.toWellFormed();
  if (normalized.length <= 200) return { label: normalized, cut: false };
  return { label: wellFormedSlice(normalized, 200), cut: true };
}

function factsFromArgs(args: JsonObject): { readonly facts: ApprovalFact[]; readonly factsCut: boolean } {
  const raw: RawFact[] = [];
  collectObject(raw, args, [], 0);
  const facts: ApprovalFact[] = [];
  let factsCut = false;
  for (const fact of raw) {
    if (facts.length >= APPROVAL_FACT_LIMIT) {
      factsCut = true;
      break;
    }
    const label = cutFactLabel(fact.label);
    if (label.cut) factsCut = true;
    let value = fact.value.toWellFormed();
    if (value.length > APPROVAL_VALUE_LIMIT) {
      value = wellFormedSlice(value, APPROVAL_VALUE_LIMIT);
      factsCut = true;
    }
    facts.push({ label: label.label, value });
  }
  return { facts, factsCut };
}

function detailFor(risk: ApprovalRisk, facts: readonly ApprovalFact[], connectorName: string): string {
  if (risk === "permanent") return wellFormedSlice("Can't be undone", APPROVAL_DETAIL_LIMIT);
  if (facts.length === 0) return wellFormedSlice(connectorName, APPROVAL_DETAIL_LIMIT);
  const parts = facts.slice(0, 2).map((fact) => {
    const collapsed = fact.value.replace(/[ \t]*[\r\n]+[ \t]*/g, " ").trim();
    return collapsed.length > 60 ? `${wellFormedSlice(collapsed, 59)}…` : collapsed;
  });
  // One tap approves this card, so it must say when it does not show everything.
  if (facts.length > 2) parts.push(`+${facts.length - 2} more`);
  return wellFormedSlice(parts.join(" · "), APPROVAL_DETAIL_LIMIT);
}

/** Builds the card text from the real tool and its real arguments. */
export function presentAction(input: ActionPresentationInput): Presentation {
  const human = humanToolName(input);
  const title = cardTitle(human);
  const factsResult = factsFromArgs(input.args);
  const risk = approvalRisk(input.toolClass, factsResult.factsCut);
  return {
    title,
    detail: detailFor(risk, factsResult.facts, input.connectorName),
    facts: factsResult.facts,
    factsCut: factsResult.factsCut,
    actionLabel: actionLabelFor(human, input.args),
    risk,
  };
}
