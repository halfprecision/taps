import { APPROVAL_STATUSES, toApprovalView } from "../domain/approvals.ts";
import { notFound } from "./errors.ts";
import type { ApprovalService } from "../approvals/service.ts";
import { expectObject, invalidRequest, readJsonBody, readLimit, readQueryParam, rejectUnknownFields } from "./validate.ts";

export interface ApprovalRouteDeps {
  readonly approvals: ApprovalService;
}

const LIST_STATUSES: readonly string[] = [...APPROVAL_STATUSES, "answered"];
const ANSWER_FIELDS = ["decision", "optionId"] as const;

export function listApprovalsResponse(url: URL, deps: ApprovalRouteDeps): Response {
  const statusRaw = readQueryParam(url.searchParams, "status");
  if (statusRaw !== undefined && !LIST_STATUSES.includes(statusRaw)) {
    throw invalidRequest(`Query parameter "status" must be one of ${LIST_STATUSES.join(", ")}.`);
  }
  const status = statusRaw as (typeof APPROVAL_STATUSES)[number] | "answered" | undefined;
  const botId = readQueryParam(url.searchParams, "botId");
  const chatId = readQueryParam(url.searchParams, "chatId");
  const taskId = readQueryParam(url.searchParams, "taskId");
  const limit = readLimit(url.searchParams);
  const approvals = deps.approvals.list({ status, botId, chatId, taskId, limit });
  return Response.json({ approvals: approvals.map(toApprovalView) });
}

export function getApprovalResponse(id: string, deps: ApprovalRouteDeps): Response {
  const approval = deps.approvals.get(id);
  if (approval === null) throw notFound();
  const view = toApprovalView(approval);
  if (approval.kind === "action" && approval.arguments !== null) {
    return Response.json({ approval: { ...view, arguments: approval.arguments } });
  }
  return Response.json({ approval: view });
}

export async function answerApproval(request: Request, id: string, deps: ApprovalRouteDeps): Promise<Response> {
  const body = expectObject(await readJsonBody(request));
  rejectUnknownFields(body, ANSWER_FIELDS);
  const rawDecision = body["decision"];
  if (rawDecision === undefined) throw invalidRequest('Field "decision" is required.');
  if (rawDecision !== "approve" && rawDecision !== "deny") {
    throw invalidRequest('Field "decision" must be approve or deny.');
  }
  const rawOptionId = body["optionId"];
  let optionId: string | undefined;
  if (rawOptionId !== undefined) {
    if (typeof rawOptionId !== "string") {
      throw invalidRequest('Field "optionId" must be a string.');
    }
    const trimmed = rawOptionId.trim();
    if (trimmed.length < 1 || trimmed.length > 20) {
      throw invalidRequest('Field "optionId" must be 1 to 20 characters.');
    }
    optionId = trimmed;
  }
  const approval = deps.approvals.answer(id, {
    decision: rawDecision,
    ...(optionId === undefined ? {} : { optionId }),
  });
  return Response.json({ approval: toApprovalView(approval) });
}

export function cancelApproval(id: string, deps: ApprovalRouteDeps): Response {
  const approval = deps.approvals.cancel(id);
  return Response.json({ approval: toApprovalView(approval) });
}

