import type { MessageBlock } from "./blocks.ts";

export type TurnStatus = "running" | "completed" | "failed" | "aborted";
export type MessageRole = "user" | "assistant";
export type MessageVisibility = "visible" | "internal";
export type MessageStatus = "streaming" | "complete" | "failed" | "aborted";

export interface Bot {
  readonly id: string;
  readonly name: string;
  readonly instructions: string;
  readonly provider: string;
  readonly model: string;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export interface Chat {
  readonly id: string;
  readonly botId: string;
  readonly title: string;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export interface Turn {
  readonly id: string;
  readonly chatId: string;
  readonly status: TurnStatus;
  readonly provider: string;
  readonly model: string;
  readonly errorCode: string | null;
  readonly errorMessage: string | null;
  readonly startedAt: string;
  readonly finishedAt: string | null;
}

export interface Message {
  readonly id: string;
  readonly chatId: string;
  readonly turnId: string;
  readonly seq: number;
  readonly role: MessageRole;
  readonly visibility: MessageVisibility;
  readonly status: MessageStatus;
  readonly blocks: readonly MessageBlock[];
  readonly createdAt: string;
  readonly completedAt: string | null;
}

export interface TurnErrorInfo {
  readonly code: string;
  readonly message: string;
}

export interface MessageTurnInfo {
  readonly id: string;
  readonly status: TurnStatus;
  readonly error: TurnErrorInfo | null;
}

/** The API shape of a message: no visibility, and user messages carry their turn. */
export interface ApiMessage {
  readonly id: string;
  readonly chatId: string;
  readonly turnId: string;
  readonly seq: number;
  readonly role: MessageRole;
  readonly status: MessageStatus;
  readonly blocks: readonly MessageBlock[];
  readonly createdAt: string;
  readonly completedAt: string | null;
  readonly turn?: MessageTurnInfo;
}

export function toApiMessage(message: Message, turn?: MessageTurnInfo): ApiMessage {
  const base = {
    id: message.id,
    chatId: message.chatId,
    turnId: message.turnId,
    seq: message.seq,
    role: message.role,
    status: message.status,
    blocks: message.blocks,
    createdAt: message.createdAt,
    completedAt: message.completedAt,
  };
  return turn === undefined ? base : { ...base, turn };
}

export function newId(): string {
  return Bun.randomUUIDv7();
}

/** ISO 8601 UTC with milliseconds, the timestamp format used in every table. */
export function nowIso(): string {
  return new Date().toISOString();
}
