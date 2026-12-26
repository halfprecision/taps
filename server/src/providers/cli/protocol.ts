import { randomUUID } from "node:crypto";
import { isRecord, type JsonObject, type JsonValue } from "../../domain/blocks.ts";
import type { ProviderEvent, ProviderRequest, ToolDefinition } from "../types.ts";

const PROTOCOL_SECTION = [
  "You are answering inside a chat assistant, not working on code.",
  "You have no tools of your own: do not try to run commands, read or edit files, or browse.",
  "The only functions available to you are the ones listed below.",
  'To call functions, reply with exactly one JSON object of the form {"calls":[{"name":"<function name>","arguments":"<arguments as a JSON object encoded as a string>"}]} and nothing else, with no code fence.',
  "`arguments` is a JSON object encoded as a string.",
  "Several calls run in order.",
  "The results of the functions come back to you in the next conversation.",
].join("\n");

/** The system text sent to a command-line provider. */
export function buildSystem(request: ProviderRequest): string {
  if (request.tools.length === 0) return request.system;
  const toolLines = request.tools.map((tool) =>
    JSON.stringify({ name: tool.name, description: tool.description, parameters: tool.parameters }),
  );
  const section = `${PROTOCOL_SECTION}\n\n${toolLines.join("\n")}`;
  return request.system === "" ? section : `${request.system}\n\n${section}`;
}

/** The prompt sent on stdin: the conversation as JSON lines, then the instruction line. */
export function buildPrompt(request: ProviderRequest): string {
  const lines: string[] = ["Conversation so far, oldest first, one JSON object per line:"];
  for (const message of request.messages) {
    if (message.role === "user") {
      lines.push(JSON.stringify({ role: "user", text: message.text }));
    } else if (message.role === "assistant") {
      lines.push(
        JSON.stringify({
          role: "assistant",
          text: message.text,
          calls: message.toolCalls.map((call) => ({
            id: call.id,
            name: call.name,
            arguments: call.arguments,
          })),
        }),
      );
    } else {
      lines.push(JSON.stringify({ role: "tool", callId: message.callId, output: message.output }));
    }
  }
  const last =
    request.tools.length === 0
      ? "Continue the conversation."
      : "Continue the conversation. Reply with the JSON object only.";
  return `${lines.join("\n")}\n\n${last}`;
}

/** Strict JSON schema for the JSON reply object, with `name` limited to the tool names. */
export function replySchema(tools: readonly ToolDefinition[]): JsonObject {
  const names: JsonValue[] = tools.map((tool) => tool.name);
  const callSchema: JsonValue = {
    type: "object",
    properties: {
      name: { type: "string", enum: names },
      arguments: { type: "string" },
    },
    required: ["name", "arguments"],
    additionalProperties: false,
  };
  return {
    type: "object",
    properties: {
      calls: { type: "array", items: callSchema },
    },
    required: ["calls"],
    additionalProperties: false,
  };
}

function stripFence(text: string): string {
  let value = text.trim();
  if (value.startsWith("```") && value.endsWith("```") && value.length >= 6) {
    let inner = value.slice(3, -3);
    if (/^json(?:\s|$)/i.test(inner)) inner = inner.slice(4);
    value = inner.trim();
  }
  return value;
}

/** Turns the finished reply text into provider events. */
export function replyEvents(text: string): ProviderEvent[] {
  if (text.trim() === "") return [{ type: "finish", reason: "stop" }];
  const stripped = stripFence(text);
  let parsed: unknown;
  if (stripped !== "") {
    try {
      parsed = JSON.parse(stripped);
    } catch {
      parsed = null;
    }
  }
  if (isRecord(parsed) && Array.isArray(parsed["calls"])) {
    const rawCalls = parsed["calls"];
    const calls: Array<{ readonly name: string; readonly args: string }> = [];
    let valid = true;
    for (const raw of rawCalls) {
      if (!isRecord(raw)) {
        valid = false;
        break;
      }
      const name = raw["name"];
      const args = raw["arguments"];
      if (typeof name !== "string") {
        valid = false;
        break;
      }
      if (typeof args === "string") {
        calls.push({ name, args });
      } else if (isRecord(args)) {
        calls.push({ name, args: JSON.stringify(args) });
      } else {
        valid = false;
        break;
      }
    }
    if (valid) {
      const events: ProviderEvent[] = [];
      calls.forEach((call, index) => {
        events.push({
          type: "tool_call_start",
          index,
          id: `call_${randomUUID()}`,
          name: call.name,
        });
        if (call.args !== "") {
          events.push({ type: "tool_call_delta", index, argumentsDelta: call.args });
        }
        events.push({ type: "tool_call_end", index });
      });
      events.push({ type: "finish", reason: calls.length > 0 ? "tool_calls" : "stop" });
      return events;
    }
  }
  return [
    { type: "text_delta", text },
    { type: "finish", reason: "stop" },
  ];
}
