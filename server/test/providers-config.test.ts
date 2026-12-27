import { describe, expect, test } from "bun:test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { ConfigError, DEFAULT_SANDBOX_CONFIG, loadConfig } from "../src/config/config.ts";
import { createTempDir } from "./support/fake-cli.ts";

function loadFile(value: unknown, env: Record<string, string> = {}, path = "/placeholder/providers.json") {
  return loadConfig({ TAPS_PROVIDERS_FILE: path, ...env }, () => JSON.stringify(value));
}

function expectConfigError(fn: () => unknown): ConfigError {
  try {
    fn();
  } catch (error) {
    expect(error).toBeInstanceOf(ConfigError);
    return error as ConfigError;
  }
  throw new Error("expected ConfigError");
}

describe("providers file config", () => {
  test("is off when the variable is unset or blank", () => {
    expect(loadConfig({})).toEqual({
      host: "127.0.0.1",
      port: 8787,
      databasePath: "./data/taps.sqlite",
      logLevel: "info",
      web: { searchProvider: "auto", timeoutSeconds: 15 },
      sandbox: DEFAULT_SANDBOX_CONFIG,
    });
    expect("providers" in loadConfig({ TAPS_PROVIDERS_FILE: "   " }, () => "not json")).toBe(false);
  });

  test("reads a valid file of every kind with defaults applied", () => {
    const config = loadFile(
      {
        providers: [
          {
            id: "example-api",
            kind: "chat-completions",
            name: "  Example API  ",
            baseUrl: " https://api.example.com/v1 ",
            apiKeyEnv: "EXAMPLE_API_KEY",
          },
          { id: "codex", kind: "codex-cli" },
          {
            id: "claude",
            kind: "claude-cli",
            command: "/usr/local/bin/claude",
            extraArgs: ["--effort", "low"],
            timeoutSeconds: 300,
          },
          { id: "vibe", kind: "vibe-cli", passEnv: ["MISTRAL_API_KEY"] },
        ],
      },
      { EXAMPLE_API_KEY: " key-value ", MISTRAL_API_KEY: "vibe-key" },
    );
    expect(config.providers).toEqual([
      {
        kind: "chat-completions",
        id: "example-api",
        name: "Example API",
        baseUrl: "https://api.example.com/v1",
        apiKey: "key-value",
      },
      {
        kind: "codex-cli",
        id: "codex",
        name: "Codex",
        command: "codex",
        extraArgs: [],
        passEnv: [],
        timeoutSeconds: 300,
      },
      {
        kind: "claude-cli",
        id: "claude",
        name: "Claude",
        command: "/usr/local/bin/claude",
        extraArgs: ["--effort", "low"],
        passEnv: [],
        timeoutSeconds: 300,
      },
      {
        kind: "vibe-cli",
        id: "vibe",
        name: "Mistral Vibe",
        command: "vibe",
        extraArgs: [],
        passEnv: ["MISTRAL_API_KEY"],
        timeoutSeconds: 300,
      },
    ]);
  });

  test("chat-completions defaults name to the id and omits the key when apiKeyEnv is absent", () => {
    const config = loadFile({
      providers: [{ id: "plain", kind: "chat-completions", baseUrl: "http://127.0.0.1:9000/v1" }],
    });
    expect(config.providers).toEqual([
      { kind: "chat-completions", id: "plain", name: "plain", baseUrl: "http://127.0.0.1:9000/v1" },
    ]);
    expect("apiKey" in (config.providers?.[0] ?? {})).toBe(false);
  });

  test("reads the file from disk by default", () => {
    const temp = createTempDir();
    try {
      const path = join(temp.dir, "providers.json");
      writeFileSync(path, JSON.stringify({ providers: [{ id: "codex", kind: "codex-cli" }] }));
      const config = loadConfig({ TAPS_PROVIDERS_FILE: path });
      expect(config.providers?.[0]).toMatchObject({ id: "codex", kind: "codex-cli", command: "codex" });
    } finally {
      temp.cleanup();
    }
  });

  test("backwards compatibility: env only, both, and duplicate chat-completions id", () => {
    const envOnly = loadConfig({ TAPS_CHAT_API_URL: "https://api.example.com/v1", TAPS_CHAT_API_KEY: "k" });
    expect(envOnly.chatApi).toEqual({ baseUrl: "https://api.example.com/v1", apiKey: "k" });
    expect("providers" in envOnly).toBe(false);

    const both = loadFile(
      { providers: [{ id: "other", kind: "chat-completions", baseUrl: "https://other.example.com/v1" }] },
      { TAPS_CHAT_API_URL: "https://api.example.com/v1" },
    );
    expect(both.chatApi).toEqual({ baseUrl: "https://api.example.com/v1" });
    expect(both.providers?.[0]?.id).toBe("other");

    const duplicate = expectConfigError(() =>
      loadFile(
        { providers: [{ id: "chat-completions", kind: "chat-completions", baseUrl: "https://other.example.com/v1" }] },
        { TAPS_CHAT_API_URL: "https://api.example.com/v1" },
      ),
    );
    expect(duplicate.message).toContain("providers[0].id");
    const allowedWithoutEnv = loadFile({
      providers: [{ id: "chat-completions", kind: "chat-completions", baseUrl: "https://other.example.com/v1" }],
    });
    expect(allowedWithoutEnv.providers?.[0]?.id).toBe("chat-completions");
  });

  test("root and file errors name no planted value or path", () => {
    const planted = "PLANTED_VALUE_123";
    const path = `/secret/${planted}/providers.json`;
    const cases: Array<{ name: string; run: () => unknown }> = [
      {
        name: "unreadable",
        run: () =>
          loadConfig({ TAPS_PROVIDERS_FILE: path }, () => {
            throw new Error(planted);
          }),
      },
      {
        name: "invalid JSON",
        run: () => loadConfig({ TAPS_PROVIDERS_FILE: path }, () => `{${planted}`),
      },
      { name: "root not object", run: () => loadFile([planted], {}, path) },
      { name: "missing providers", run: () => loadFile({ other: planted }, {}, path) },
      { name: "extra root field", run: () => loadFile({ providers: [], [planted]: 1 }, {}, path) },
      { name: "providers not array", run: () => loadFile({ providers: planted }, {}, path) },
      {
        name: "too many providers",
        run: () =>
          loadFile(
            { providers: Array.from({ length: 33 }, () => ({ id: "x", kind: "codex-cli" })) },
            {},
            path,
          ),
      },
      { name: "entry not object", run: () => loadFile({ providers: [planted] }, {}, path) },
    ];
    for (const item of cases) {
      const error = expectConfigError(item.run);
      expect(error.message, item.name).not.toContain(planted);
      expect(error.message, item.name).not.toContain(path);
    }
  });

  test("every field rule and a planted value never leaks into a message", () => {
    const planted = "PLANTED_SECRET_987";
    const path = `/private/${planted}/providers.json`;
    const cases: Array<{ name: string; file: unknown; env?: Record<string, string>; field: string }> = [
      {
        name: "unknown field",
        file: { providers: [{ id: "x", kind: "codex-cli", [planted]: planted }] },
        field: "providers[0]",
      },
      {
        name: "apiKey field",
        file: { providers: [{ id: "x", kind: "chat-completions", baseUrl: "https://a.example.com", apiKey: planted }] },
        field: "providers[0].apiKey",
      },
      { name: "missing id", file: { providers: [{ kind: "codex-cli" }] }, field: "providers[0].id" },
      { name: "bad id format", file: { providers: [{ id: `${planted} UPPER`, kind: "codex-cli" }] }, field: "providers[0].id" },
      {
        name: "duplicate id",
        file: { providers: [{ id: "dup", kind: "codex-cli" }, { id: "dup", kind: "codex-cli" }] },
        field: "providers[1].id",
      },
      {
        name: "reserved id",
        file: { providers: [{ id: "chat-completions", kind: "chat-completions", baseUrl: "https://a.example.com" }] },
        env: { TAPS_CHAT_API_URL: "https://env.example.com" },
        field: "providers[0].id",
      },
      { name: "bad kind", file: { providers: [{ id: "x", kind: planted }] }, field: "providers[0].kind" },
      {
        name: "bad name",
        file: { providers: [{ id: "x", kind: "codex-cli", name: `  ${planted.repeat(20)}  ` }] },
        field: "providers[0].name",
      },
      { name: "blank name", file: { providers: [{ id: "x", kind: "codex-cli", name: "  " }] }, field: "providers[0].name" },
      {
        name: "missing baseUrl",
        file: { providers: [{ id: "x", kind: "chat-completions" }] },
        field: "providers[0].baseUrl",
      },
      {
        name: "invalid baseUrl",
        file: { providers: [{ id: "x", kind: "chat-completions", baseUrl: `ftp://${planted}.example.com` }] },
        field: "providers[0].baseUrl",
      },
      {
        name: "baseUrl userinfo",
        file: {
          providers: [{ id: "x", kind: "chat-completions", baseUrl: `https://user:${planted}@example.com/v1` }],
        },
        field: "providers[0].baseUrl",
      },
      {
        name: "baseUrl query",
        file: {
          providers: [{ id: "x", kind: "chat-completions", baseUrl: `https://example.com/v1?key=${planted}` }],
        },
        field: "providers[0].baseUrl",
      },
      {
        name: "baseUrl fragment",
        file: {
          providers: [{ id: "x", kind: "chat-completions", baseUrl: `https://example.com/v1#${planted}` }],
        },
        field: "providers[0].baseUrl",
      },
      {
        name: "bad apiKeyEnv name",
        file: {
          providers: [
            { id: "x", kind: "chat-completions", baseUrl: "https://example.com", apiKeyEnv: `1${planted}` },
          ],
        },
        field: "providers[0].apiKeyEnv",
      },
      {
        name: "unset apiKeyEnv",
        file: {
          providers: [{ id: "x", kind: "chat-completions", baseUrl: "https://example.com", apiKeyEnv: "MISSING_KEY" }],
        },
        env: { OTHER: planted },
        field: "providers[0].apiKeyEnv",
      },
      {
        name: "blank apiKeyEnv value",
        file: {
          providers: [{ id: "x", kind: "chat-completions", baseUrl: "https://example.com", apiKeyEnv: "BLANK_KEY" }],
        },
        env: { BLANK_KEY: "   " },
        field: "providers[0].apiKeyEnv",
      },
      {
        name: "extra field for chat kind",
        file: {
          providers: [{ id: "x", kind: "chat-completions", baseUrl: "https://example.com", extraArgs: [planted] }],
        },
        field: "providers[0]",
      },
      {
        name: "relative command",
        file: { providers: [{ id: "x", kind: "codex-cli", command: `./${planted}` }] },
        field: "providers[0].command",
      },
      {
        name: "blank command",
        file: { providers: [{ id: "x", kind: "codex-cli", command: "   " }] },
        field: "providers[0].command",
      },
      {
        name: "command with NUL",
        file: { providers: [{ id: "x", kind: "codex-cli", command: `/bin/${planted}\u0000` }] },
        field: "providers[0].command",
      },
      {
        name: "extraArgs not array",
        file: { providers: [{ id: "x", kind: "codex-cli", extraArgs: planted }] },
        field: "providers[0].extraArgs",
      },
      {
        name: "too many extraArgs",
        file: { providers: [{ id: "x", kind: "codex-cli", extraArgs: Array.from({ length: 33 }, () => "a") }] },
        field: "providers[0].extraArgs",
      },
      {
        name: "empty extraArg",
        file: { providers: [{ id: "x", kind: "codex-cli", extraArgs: [""] }] },
        field: "providers[0].extraArgs[0]",
      },
      {
        name: "extraArg with NUL",
        file: { providers: [{ id: "x", kind: "codex-cli", extraArgs: [`a\u0000${planted}`] }] },
        field: "providers[0].extraArgs[0]",
      },
      {
        name: "passEnv not array",
        file: { providers: [{ id: "x", kind: "vibe-cli", passEnv: planted }] },
        field: "providers[0].passEnv",
      },
      {
        name: "too many passEnv",
        file: { providers: [{ id: "x", kind: "vibe-cli", passEnv: Array.from({ length: 33 }, () => "A") }] },
        field: "providers[0].passEnv",
      },
      {
        name: "bad passEnv name",
        file: { providers: [{ id: "x", kind: "vibe-cli", passEnv: [`9${planted}`] }] },
        field: "providers[0].passEnv[0]",
      },
      {
        name: "TAPS passEnv",
        file: { providers: [{ id: "x", kind: "vibe-cli", passEnv: ["TAPS_CHAT_API_KEY"] }] },
        field: "providers[0].passEnv[0]",
      },
      {
        name: "timeout too small",
        file: { providers: [{ id: "x", kind: "codex-cli", timeoutSeconds: 0 }] },
        field: "providers[0].timeoutSeconds",
      },
      {
        name: "timeout too large",
        file: { providers: [{ id: "x", kind: "codex-cli", timeoutSeconds: 3601 }] },
        field: "providers[0].timeoutSeconds",
      },
      {
        name: "timeout not integer",
        file: { providers: [{ id: "x", kind: "codex-cli", timeoutSeconds: 1.5 }] },
        field: "providers[0].timeoutSeconds",
      },
      {
        name: "timeout wrong type",
        file: { providers: [{ id: "x", kind: "codex-cli", timeoutSeconds: `30${planted}` }] },
        field: "providers[0].timeoutSeconds",
      },
      {
        name: "unknown field for command kind",
        file: { providers: [{ id: "x", kind: "codex-cli", baseUrl: planted }] },
        field: "providers[0]",
      },
    ];
    for (const item of cases) {
      const error = expectConfigError(() =>
        loadConfig(
          { TAPS_PROVIDERS_FILE: path, ...item.env },
          () => JSON.stringify(item.file),
        ),
      );
      expect(error.message, item.name).toContain(item.field);
      expect(error.message, item.name).not.toContain(planted);
      expect(error.message, item.name).not.toContain(path);
    }
  });

  test("every weakening flag is refused exactly, with =value and as a prefix", () => {
    const cases: Array<{ kind: string; flags: readonly string[]; prefixes: readonly string[] }> = [
      {
        kind: "codex-cli",
        flags: [
          "--dangerously-bypass-approvals-and-sandbox",
          "--dangerously-bypass-hook-trust",
          "--yolo",
          "--approve-for-me",
          "--sandbox",
          "--add-dir",
          "--enable",
          "--cd",
          "--trust",
          "--worktree",
        ],
        prefixes: ["-s", "-C"],
      },
      {
        kind: "claude-cli",
        flags: [
          "--dangerously-skip-permissions",
          "--allow-dangerously-skip-permissions",
          "--permission-mode",
          "--tools",
          "--allowedTools",
          "--allowed-tools",
          "--mcp-config",
          "--add-dir",
          "--plugin-dir",
          "--plugin-url",
          "--settings",
          "--chrome",
          "--worktree",
        ],
        prefixes: ["-w"],
      },
      {
        kind: "vibe-cli",
        flags: [
          "--auto-approve",
          "--yolo",
          "--smart-approve",
          "--approval-policy",
          "--agent",
          "--enabled-tools",
          "--add-dir",
          "--trust",
          "--worktree",
          "--workdir",
        ],
        prefixes: [],
      },
    ];
    for (const group of cases) {
      const args = [...group.flags, ...group.flags.map((flag) => `${flag}=value`), ...group.prefixes.map((p) => `${p}foo`)];
      for (const arg of args) {
        const error = expectConfigError(() =>
          loadFile({ providers: [{ id: "x", kind: group.kind, extraArgs: ["--ok", arg] }] }),
        );
        expect(error.message).toContain("providers[0].extraArgs[1]");
        expect(error.message).not.toContain(arg);
      }
      const ok = loadFile({ providers: [{ id: "x", kind: group.kind, extraArgs: ["--ok", "--effort", "low"] }] });
      expect(ok.providers?.[0]).toMatchObject({ extraArgs: ["--ok", "--effort", "low"] });
    }
  });

  test("boundary values are accepted", () => {
    const providers = [
      { id: "a".repeat(64), kind: "codex-cli", name: "x".repeat(100), timeoutSeconds: 1 },
      {
        id: "b",
        kind: "claude-cli",
        command: "/opt/tools/claude",
        extraArgs: Array.from({ length: 32 }, (_, i) => `--arg${i}`),
        passEnv: Array.from({ length: 32 }, (_, i) => `VAR_${i}`),
        timeoutSeconds: 3600,
      },
      { id: "vibe", kind: "vibe-cli", extraArgs: [] },
    ];
    const config = loadFile({ providers });
    expect(config.providers).toHaveLength(3);
  });
});
