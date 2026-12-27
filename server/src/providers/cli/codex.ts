import { isRecord } from "../../domain/blocks.ts";
import type { CliAdapter, CliOutputParser, ParserUpdate } from "./driver.ts";
import { classifyFailure, failureOf } from "./driver.ts";

const FORBIDDEN_ITEM_TYPES: ReadonlySet<string> = new Set([
  "command_execution",
  "file_change",
  "mcp_tool_call",
  "collab_tool_call",
  "web_search",
]);

const FEATURE_DISABLES: readonly string[] = [
  "view_image",
  "apps",
  "plugins",
  "hooks",
  "multi_agent",
  "image_generation",
  "goals",
  "sleep_tool",
  "browser_use",
  "computer_use",
  "in_app_browser",
  "tool_suggest",
  "memories",
  "shell_snapshot",
  "daemon_auto_start",
];

function createCodexParser(): CliOutputParser {
  return {
    parse(value: Record<string, unknown>): ParserUpdate {
      const type = value["type"];
      if (type === "item.started" || type === "item.updated" || type === "item.completed") {
        const item = value["item"];
        if (!isRecord(item)) return {};
        const itemType = item["type"];
        if (typeof itemType !== "string") return {};
        if (FORBIDDEN_ITEM_TYPES.has(itemType)) return { forbidden: true };
        if (type === "item.completed" && itemType === "agent_message") {
          const text = item["text"];
          if (typeof text === "string" && item["phase"] !== "commentary") return { reply: text };
        }
        return {};
      }
      if (type === "turn.completed") return { success: true };
      if (type === "turn.failed") {
        const error = value["error"];
        const message = isRecord(error) && typeof error["message"] === "string" ? error["message"] : "";
        return { failure: failureOf(classifyFailure(message)) };
      }
      if (type === "error") {
        const message = value["message"];
        if (typeof message === "string") return { errorText: message };
      }
      return {};
    },
  };
}

export const codexAdapter: CliAdapter = {
  kind: "codex-cli",
  defaultName: "Codex",
  defaultCommand: "codex",
  configHomeEnv: "CODEX_HOME",
  fixedEnv: {},
  imageInput: "files",
  capabilities: { toolCalls: "structured", streaming: false },
  requiresSuccessEvent: true,
  schemaFile: true,
  buildArgs(context): string[] {
    const args = [
      "exec",
      ...context.extraArgs,
      "--json",
      "--ephemeral",
      "--ignore-user-config",
      "--ignore-rules",
      "--skip-git-repo-check",
      "--sandbox",
      "read-only",
      "--color",
      "never",
      "--cd",
      context.scratch.workDir,
      // --disable refuses unknown names, so a renamed shell feature fails closed;
      // -c features.x=false tolerates a feature that does not exist.
      "--disable",
      "shell_tool",
      "--disable",
      "unified_exec",
      "-c",
      'approval_policy="never"',
      "-c",
      'web_search="disabled"',
      "-c",
      "project_doc_max_bytes=0",
    ];
    if (context.hasSystem) {
      args.push("-c", `model_instructions_file=${JSON.stringify(context.systemPath)}`);
    }
    for (const feature of FEATURE_DISABLES) {
      args.push("-c", `features.${feature}=false`);
    }
    if (context.hasTools && context.schemaPath !== "") {
      args.push("--output-schema", context.schemaPath);
    }
    for (const path of context.imagePaths) {
      args.push("--image", path);
    }
    // One argument, so a model value cannot be read as a separate flag.
    args.push(`--model=${context.model}`, "-");
    return args;
  },
  createParser: createCodexParser,
};
