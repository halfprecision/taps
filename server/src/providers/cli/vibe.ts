import { isRecord } from "../../domain/blocks.ts";
import type { CliAdapter, CliOutputParser, ParserUpdate } from "./driver.ts";

function createVibeParser(): CliOutputParser {
  return {
    parse(value: Record<string, unknown>): ParserUpdate {
      const type = value["type"];
      if (type === "effect") return { forbidden: true };
      if (type === "message" && value["role"] === "assistant") {
        const content = value["content"];
        if (!Array.isArray(content)) return {};
        const texts: string[] = [];
        for (const block of content) {
          if (isRecord(block) && block["type"] === "text" && typeof block["text"] === "string") {
            texts.push(block["text"]);
          }
        }
        const reply = texts.join("\n\n");
        if (reply.trim() !== "") return { reply };
      }
      return {};
    },
  };
}

export const vibeAdapter: CliAdapter = {
  kind: "vibe-cli",
  defaultName: "Mistral Vibe",
  defaultCommand: "vibe",
  configHomeEnv: "VIBE_HOME",
  fixedEnv: {
    VIBE_ENABLE_SUBAGENTS: "false",
    VIBE_ENABLE_BACKGROUND_PROCESSES: "false",
    VIBE_ENABLE_CONNECTORS: "false",
    VIBE_SESSION_LOGGING__ENABLED: "false",
  },
  imageInput: "vibe-acp",
  // No schema option: the reply is a JSON object asked for in the prompt.
  capabilities: { toolCalls: "prompt", streaming: false },
  requiresSuccessEvent: false,
  schemaFile: false,
  buildArgs(context): string[] {
    const args = [
      ...context.extraArgs,
      "--output",
      "streaming",
      "--approval-policy",
      "ask",
      "--disabled-tools",
      "*",
    ];
    if (context.hasSystem) args.push("--system-prompt-file", context.systemPath);
    // One argument, so a model value cannot be read as a separate flag.
    args.push(`--model=${context.model}`, "-p");
    return args;
  },
  createParser: createVibeParser,
};
