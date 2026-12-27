import type { Config, ProviderConfig } from "../config/config.ts";
import { ChatCompletionsDriver } from "./chat-completions.ts";
import { claudeAdapter } from "./cli/claude.ts";
import { codexAdapter } from "./cli/codex.ts";
import { CliDriver } from "./cli/driver.ts";
import { vibeAdapter } from "./cli/vibe.ts";
import { OpenAIResponsesDriver } from "./responses.ts";
import type { ProviderDriver, ProviderInfo } from "./types.ts";

export function createProviderDriver(provider: ProviderConfig): ProviderDriver & { describe(): ProviderInfo } {
  switch (provider.kind) {
    case "chat-completions": {
      const options =
        provider.apiKey === undefined
          ? { id: provider.id, name: provider.name, baseUrl: provider.baseUrl }
          : { id: provider.id, name: provider.name, baseUrl: provider.baseUrl, apiKey: provider.apiKey };
      return new ChatCompletionsDriver(options);
    }
    case "openai-responses":
      return new OpenAIResponsesDriver({
        id: provider.id,
        name: provider.name,
        baseUrl: provider.baseUrl,
        ...(provider.apiKey === undefined ? {} : { apiKey: provider.apiKey }),
        ...(provider.reasoningEffort === undefined ? {} : { reasoningEffort: provider.reasoningEffort }),
      });
    case "codex-cli":
      return new CliDriver(codexAdapter, {
        id: provider.id,
        name: provider.name,
        command: provider.command,
        extraArgs: provider.extraArgs,
        passEnv: provider.passEnv,
        timeoutSeconds: provider.timeoutSeconds,
      });
    case "claude-cli":
      return new CliDriver(claudeAdapter, {
        id: provider.id,
        name: provider.name,
        command: provider.command,
        extraArgs: provider.extraArgs,
        passEnv: provider.passEnv,
        timeoutSeconds: provider.timeoutSeconds,
      });
    case "vibe-cli":
      return new CliDriver(vibeAdapter, {
        id: provider.id,
        name: provider.name,
        command: provider.command,
        extraArgs: provider.extraArgs,
        passEnv: provider.passEnv,
        timeoutSeconds: provider.timeoutSeconds,
      });
  }
}

export function createDrivers(config: Config): ProviderDriver[] {
  const drivers: ProviderDriver[] = [];
  if (config.chatApi !== undefined) {
    const chatApi = config.chatApi;
    drivers.push(
      new ChatCompletionsDriver(
        chatApi.apiKey === undefined
          ? { baseUrl: chatApi.baseUrl }
          : { baseUrl: chatApi.baseUrl, apiKey: chatApi.apiKey },
      ),
    );
  }
  for (const provider of config.providers ?? []) {
    drivers.push(createProviderDriver(provider));
  }
  return drivers;
}
