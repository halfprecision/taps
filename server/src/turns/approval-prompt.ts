import type { Database } from "bun:sqlite";
import { plainTitle } from "../domain/approvals.ts";
import { listApprovals } from "../store/approvals.ts";

/**
 * A short system-prompt section listing the chat's newest approvals, so the
 * model does not ask the same question twice or claim an action was done.
 * Returns an empty string when the chat has no approvals.
 */
export function approvalPrompt(db: Database, chatId: string): string {
  const approvals = listApprovals(db, { chatId, limit: 10 });
  if (approvals.length === 0) return "";
  const items = approvals.map((approval) => {
    const selected =
      approval.kind === "choice" && approval.selectedOptionId !== null
        ? (approval.options.find((option) => option.id === approval.selectedOptionId)?.label ?? null)
        : null;
    return {
      title: plainTitle(approval.title),
      status: approval.status,
      choice: selected,
      execution: approval.execution,
    };
  });
  return (
    "\n\nApprovals in this chat, newest first (JSON). Do not ask the same question again, and do not say an " +
    `action was done unless its execution succeeded:\n${JSON.stringify(items)}`
  );
}
