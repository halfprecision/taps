import type { JsonObject, JsonValue } from "./blocks.ts";

export const APPROVAL_MODES = ["changes", "always", "never"] as const;
export type ApprovalMode = (typeof APPROVAL_MODES)[number];

export function isApprovalMode(value: unknown): value is ApprovalMode {
  return typeof value === "string" && (APPROVAL_MODES as readonly string[]).includes(value);
}

export const APPROVAL_STATUSES = ["pending", "approved", "denied", "expired", "canceled"] as const;
export type ApprovalStatus = (typeof APPROVAL_STATUSES)[number];

export const APPROVAL_EXECUTIONS = [
  "none",
  "ready",
  "running",
  "succeeded",
  "failed",
  "unknown",
  "skipped",
] as const;
export type ApprovalExecution = (typeof APPROVAL_EXECUTIONS)[number];

export type ApprovalKind = "action" | "choice";
export type ApprovalRisk = "normal" | "permanent";
export type ApprovalOrigin = "chat" | "task";

export interface ApprovalFact {
  readonly label: string;
  readonly value: string;
}

export interface ApprovalOption {
  readonly id: string;
  readonly label: string;
  readonly detail: string;
}

export const APPROVAL_FACT_LIMIT = 60;
export const APPROVAL_VALUE_LIMIT = 2000;
export const APPROVAL_TITLE_LIMIT = 120;
export const APPROVAL_DETAIL_LIMIT = 160;
export const APPROVAL_TTL_MS = 24 * 60 * 60 * 1000;

export interface Approval {
  readonly id: string;
  readonly botId: string;
  readonly chatId: string | null;
  readonly taskId: string | null;
  readonly turnId: string | null;
  readonly origin: ApprovalOrigin;
  readonly kind: ApprovalKind;
  readonly title: string;
  readonly detail: string;
  readonly facts: readonly ApprovalFact[];
  readonly factsCut: boolean;
  readonly options: readonly ApprovalOption[];
  readonly recommendedOptionId: string | null;
  readonly selectedOptionId: string | null;
  readonly actionLabel: string;
  readonly risk: ApprovalRisk;
  readonly connectorId: string | null;
  readonly connectorName: string | null;
  readonly toolName: string | null;
  readonly arguments: JsonObject | null;
  readonly connectionHash: string | null;
  readonly callId: string;
  readonly callName: string;
  readonly callArguments: string;
  readonly status: ApprovalStatus;
  readonly execution: ApprovalExecution;
  readonly createdAt: string;
  readonly expiresAt: string;
  readonly answeredAt: string | null;
  readonly executedAt: string | null;
}

/** The API shape. Call fields and the connection hash stay internal. */
export interface ApprovalView {
  readonly id: string;
  readonly botId: string;
  readonly chatId: string | null;
  readonly taskId: string | null;
  readonly kind: ApprovalKind;
  readonly title: string;
  readonly detail: string;
  readonly facts: readonly ApprovalFact[];
  readonly factsCut: boolean;
  readonly connectorId: string | null;
  readonly connectorName: string | null;
  readonly toolName: string | null;
  readonly actionLabel: string;
  readonly risk: ApprovalRisk;
  readonly options: readonly ApprovalOption[];
  readonly recommendedOptionId: string | null;
  readonly selectedOptionId: string | null;
  readonly status: ApprovalStatus;
  readonly execution: ApprovalExecution;
  readonly createdAt: string;
  readonly expiresAt: string;
  readonly answeredAt: string | null;
}

export function toApprovalView(approval: Approval): ApprovalView {
  return {
    id: approval.id,
    botId: approval.botId,
    chatId: approval.chatId,
    taskId: approval.taskId,
    kind: approval.kind,
    title: approval.title,
    detail: approval.detail,
    facts: approval.facts,
    factsCut: approval.factsCut,
    connectorId: approval.connectorId,
    connectorName: approval.connectorName,
    toolName: approval.toolName,
    actionLabel: approval.actionLabel,
    risk: approval.risk,
    options: approval.options,
    recommendedOptionId: approval.recommendedOptionId,
    selectedOptionId: approval.selectedOptionId,
    status: approval.status,
    execution: approval.execution,
    createdAt: approval.createdAt,
    expiresAt: approval.expiresAt,
    answeredAt: approval.answeredAt,
  };
}

/** Serializes JSON with object keys sorted, so equal values produce equal text. */
export function canonicalJson(value: JsonValue): string {
  if (value === null || typeof value === "string" || typeof value === "number" || typeof value === "boolean") {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  const keys = Object.keys(value).sort();
  return `{${keys.map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key] ?? null)}`).join(",")}}`;
}

/** The card and record-line title without the trailing question mark. */
export function plainTitle(title: string): string {
  return title.trim().replace(/\?+$/, "").trimEnd();
}
