import type { ApprovalView } from "../domain/approvals.ts";
import type { TaskEventRecord, TaskListItem } from "../domain/tasks.ts";

export type TaskStreamEvent =
  | {
      readonly type: "task.created" | "task.updated" | "task.completed" | "task.failed" | "task.canceled";
      readonly task: TaskListItem;
    }
  | {
      readonly type: "task.progress";
      readonly taskId: string;
      readonly botId: string;
      readonly chatId: string | null;
      readonly event: TaskEventRecord;
    }
  | {
      readonly type: "task.deleted";
      readonly taskId: string;
      readonly botId: string;
      readonly chatId: string | null;
    }
  | { readonly type: "approval.created"; readonly approval: ApprovalView }
  | { readonly type: "approval.updated"; readonly approval: ApprovalView };

export interface TaskEventFilter {
  readonly taskId?: string | undefined;
  readonly botId?: string | undefined;
  readonly chatId?: string | null | undefined;
}

export interface TaskEventListener {
  readonly onEvent: (event: TaskStreamEvent) => void;
  readonly onClose: () => void;
}

interface Subscription {
  readonly filter: TaskEventFilter;
  readonly listener: TaskEventListener;
}

function fieldsOf(event: TaskStreamEvent): {
  readonly taskId: string | null;
  readonly botId: string;
  readonly chatId: string | null;
} {
  if (event.type === "task.progress" || event.type === "task.deleted") {
    return { taskId: event.taskId, botId: event.botId, chatId: event.chatId };
  }
  if (event.type === "approval.created" || event.type === "approval.updated") {
    return { taskId: event.approval.taskId, botId: event.approval.botId, chatId: event.approval.chatId };
  }
  return { taskId: event.task.id, botId: event.task.botId, chatId: event.task.chatId };
}

function matches(filter: TaskEventFilter, event: TaskStreamEvent): boolean {
  const fields = fieldsOf(event);
  if (filter.taskId !== undefined && filter.taskId !== fields.taskId) return false;
  if (filter.botId !== undefined && filter.botId !== fields.botId) return false;
  if (filter.chatId !== undefined && filter.chatId !== fields.chatId) return false;
  return true;
}

/** In-memory fan-out of task events to open streams. */
export class TaskEvents {
  private readonly subscriptions = new Set<Subscription>();
  private closed = false;

  subscribe(filter: TaskEventFilter, listener: TaskEventListener): () => void {
    if (this.closed) {
      try {
        listener.onClose();
      } catch {
        // A broken listener must not break the caller.
      }
      return () => {};
    }
    const subscription: Subscription = { filter, listener };
    this.subscriptions.add(subscription);
    return () => {
      this.subscriptions.delete(subscription);
    };
  }

  emit(event: TaskStreamEvent): void {
    for (const subscription of Array.from(this.subscriptions)) {
      if (!this.subscriptions.has(subscription)) continue;
      if (!matches(subscription.filter, event)) continue;
      try {
        subscription.listener.onEvent(event);
      } catch {
        // One broken listener must not affect the others or the caller.
      }
    }
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    const subscriptions = [...this.subscriptions];
    this.subscriptions.clear();
    for (const subscription of subscriptions) {
      try {
        subscription.listener.onClose();
      } catch {
        // Keep closing the remaining listeners.
      }
    }
  }
}
