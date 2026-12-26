import { describe, expect, test } from "bun:test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { ConfigError, loadConfig } from "../src/config/config.ts";
import { createTempDir } from "./support/fake-cli.ts";

function loadConnectors(
  value: unknown,
  env: Record<string, string> = {},
  path = "/placeholder/connectors.json",
) {
  return loadConfig({ TAPS_MCP_CONNECTORS_FILE: path, ...env }, () => JSON.stringify(value));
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

describe("connectors file config", () => {
  test("is off when the variable is unset or blank", () => {
    expect("connectors" in loadConfig({})).toBe(false);
    expect("connectors" in loadConfig({ TAPS_MCP_CONNECTORS_FILE: "   " }, () => "not json")).toBe(false);
  });

  test("reads a valid file of both transports with defaults and env values", () => {
    const config = loadConnectors(
      {
        connectors: [
          {
            id: "notes",
            name: "  Notes  ",
            transport: "streamable-http",
            url: " https://mcp.example.com/mcp ",
            bearerTokenEnv: "NOTES_TOKEN",
            headersEnv: { "X-Workspace": "NOTES_WORKSPACE", "X-Empty": "NOTES_EMPTY" },
          },
          {
            id: "files",
            transport: "stdio",
            command: "/usr/local/bin/files-mcp",
            args: ["--read-only", ""],
            passEnv: ["FILES_TOKEN"],
            enabled: false,
          },
          {
            id: "plain",
            name: "Plain",
            transport: "streamable-http",
            url: "http://127.0.0.1:9000/mcp",
          },
        ],
      },
      {
        NOTES_TOKEN: "  token-value  ",
        NOTES_WORKSPACE: "workspace-1",
        NOTES_EMPTY: "ok",
        FILES_TOKEN: "files-secret",
      },
    );
    expect(config.connectors).toEqual([
      {
        id: "notes",
        name: "Notes",
        enabled: true,
        transport: "streamable-http",
        url: "https://mcp.example.com/mcp",
        headers: {
          Authorization: "Bearer token-value",
          "X-Workspace": "workspace-1",
          "X-Empty": "ok",
        },
      },
      {
        id: "files",
        name: "files",
        enabled: false,
        transport: "stdio",
        command: "/usr/local/bin/files-mcp",
        args: ["--read-only", ""],
        env: {},
        passEnv: ["FILES_TOKEN"],
      },
      {
        id: "plain",
        name: "Plain",
        enabled: true,
        transport: "streamable-http",
        url: "http://127.0.0.1:9000/mcp",
        headers: {},
      },
    ]);
  });

  test("reads the file from disk and keeps the providers file separate", () => {
    const temp = createTempDir();
    try {
      const connectorsPath = join(temp.dir, "connectors.json");
      const providersPath = join(temp.dir, "providers.json");
      writeFileSync(
        connectorsPath,
        JSON.stringify({
          connectors: [{ id: "docs", transport: "streamable-http", url: "https://example.com/mcp" }],
        }),
      );
      writeFileSync(providersPath, JSON.stringify({ providers: [{ id: "codex", kind: "codex-cli" }] }));
      const config = loadConfig({
        TAPS_MCP_CONNECTORS_FILE: connectorsPath,
        TAPS_PROVIDERS_FILE: providersPath,
      });
      expect(config.connectors?.[0]).toMatchObject({ id: "docs", url: "https://example.com/mcp" });
      expect(config.providers?.[0]).toMatchObject({ id: "codex", kind: "codex-cli" });

      const wrongRoot = join(temp.dir, "providers-as-connectors.json");
      writeFileSync(wrongRoot, JSON.stringify({ providers: [] }));
      const error = expectConfigError(() => loadConfig({ TAPS_MCP_CONNECTORS_FILE: wrongRoot }));
      expect(error.message).toBe("TAPS_MCP_CONNECTORS_FILE must contain only a connectors field.");
    } finally {
      temp.cleanup();
    }
  });

  test("flag and timeout env settings", () => {
    expect(loadConfig({ TAPS_ALLOW_STDIO_MCP: "1" }).allowStdioMcp).toBe(true);
    expect(loadConfig({ TAPS_ALLOW_STDIO_MCP: "true" }).allowStdioMcp).toBe(true);
    expect("allowStdioMcp" in loadConfig({ TAPS_ALLOW_STDIO_MCP: "0" })).toBe(false);
    expect("allowStdioMcp" in loadConfig({})).toBe(false);
    expect(() => loadConfig({ TAPS_ALLOW_STDIO_MCP: "yes" })).toThrow(ConfigError);

    expect(loadConfig({ TAPS_MCP_CALL_TIMEOUT_SECONDS: " 1 " }).mcpCallTimeoutSeconds).toBe(1);
    expect(loadConfig({ TAPS_MCP_CALL_TIMEOUT_SECONDS: "600" }).mcpCallTimeoutSeconds).toBe(600);
    expect("mcpCallTimeoutSeconds" in loadConfig({ TAPS_MCP_CALL_TIMEOUT_SECONDS: "  " })).toBe(false);
    for (const bad of ["0", "601", "1.5", "abc", "-1"]) {
      const error = expectConfigError(() => loadConfig({ TAPS_MCP_CALL_TIMEOUT_SECONDS: bad }));
      expect(error.message).toContain("TAPS_MCP_CALL_TIMEOUT_SECONDS");
    }
  });

  test("root and file errors disclose no values or paths", () => {
    const planted = "PLANTED_VALUE_123";
    const path = `/secret/${planted}/connectors.json`;
    const cases: Array<{ name: string; run: () => unknown }> = [
      {
        name: "unreadable",
        run: () =>
          loadConfig({ TAPS_MCP_CONNECTORS_FILE: path }, () => {
            throw new Error(planted);
          }),
      },
      { name: "invalid JSON", run: () => loadConfig({ TAPS_MCP_CONNECTORS_FILE: path }, () => `{${planted}`) },
      { name: "not object", run: () => loadConnectors([planted], {}, path) },
      { name: "missing connectors", run: () => loadConnectors({ other: planted }, {}, path) },
      { name: "extra root field", run: () => loadConnectors({ connectors: [], [planted]: 1 }, {}, path) },
      { name: "connectors not array", run: () => loadConnectors({ connectors: planted }, {}, path) },
      {
        name: "too many connectors",
        run: () =>
          loadConnectors(
            {
              connectors: Array.from({ length: 33 }, () => ({
                id: "x",
                transport: "streamable-http",
                url: "https://example.com/mcp",
              })),
            },
            {},
            path,
          ),
      },
      { name: "entry not object", run: () => loadConnectors({ connectors: [planted] }, {}, path) },
    ];
    for (const item of cases) {
      const error = expectConfigError(item.run);
      expect(error.message, item.name).not.toContain(planted);
      expect(error.message, item.name).not.toContain(path);
    }
  });

  test("every field rule is enforced without leaking values", () => {
    const planted = "PLANTED_SECRET_987";
    const path = `/private/${planted}/connectors.json`;
    const http = (extra: Record<string, unknown>) => ({
      connectors: [{ id: "x", transport: "streamable-http", url: "https://example.com/mcp", ...extra }],
    });
    const stdio = (extra: Record<string, unknown>) => ({
      connectors: [{ id: "x", transport: "stdio", command: "/usr/bin/mcp", ...extra }],
    });
    const cases: Array<{ name: string; file: unknown; env?: Record<string, string>; field: string }> = [
      { name: "missing id", file: { connectors: [{ transport: "streamable-http", url: "https://example.com/mcp" }] }, field: "connectors[0].id" },
      { name: "bad id uppercase", file: { connectors: [{ id: "Bad", transport: "streamable-http", url: "https://example.com/mcp" }] }, field: "connectors[0].id" },
      { name: "bad id double separator", file: { connectors: [{ id: "a__b", transport: "streamable-http", url: "https://example.com/mcp" }] }, field: "connectors[0].id" },
      { name: "bad id leading", file: { connectors: [{ id: "-a", transport: "streamable-http", url: "https://example.com/mcp" }] }, field: "connectors[0].id" },
      { name: "id too long", file: { connectors: [{ id: "a".repeat(25), transport: "streamable-http", url: "https://example.com/mcp" }] }, field: "connectors[0].id" },
      {
        name: "duplicate id",
        file: {
          connectors: [
            { id: "dup", transport: "streamable-http", url: "https://example.com/mcp" },
            { id: "dup", transport: "streamable-http", url: "https://example.com/mcp" },
          ],
        },
        field: "connectors[1].id",
      },
      { name: "bad transport", file: { connectors: [{ id: "x", transport: planted }] }, field: "connectors[0].transport" },
      { name: "blank name", file: http({ name: "  " }), field: "connectors[0].name" },
      { name: "bad name type", file: http({ name: 12345 }), field: "connectors[0].name" },
      { name: "bad enabled", file: http({ enabled: "yes" }), field: "connectors[0].enabled" },
      { name: "missing url", file: { connectors: [{ id: "x", transport: "streamable-http" }] }, field: "connectors[0].url" },
      { name: "ftp url", file: http({ url: `ftp://${planted}.example.com` }), field: "connectors[0].url" },
      { name: "url userinfo", file: http({ url: `https://u:${planted}@example.com/mcp` }), field: "connectors[0].url" },
      { name: "url query", file: http({ url: `https://example.com/mcp?key=${planted}` }), field: "connectors[0].url" },
      { name: "url too long", file: http({ url: `https://example.com/${"a".repeat(2000)}` }), field: "connectors[0].url" },
      { name: "headers secret field", file: http({ headers: { "X-A": planted } }), field: "connectors[0].headers" },
      { name: "env secret field", file: stdio({ env: { A: planted } }), field: "connectors[0].env" },
      { name: "apiKey secret field", file: http({ apiKey: planted }), field: "connectors[0].apiKey" },
      { name: "headers on stdio", file: stdio({ headers: {} }), field: "connectors[0].headers" },
      { name: "env on http", file: http({ env: {} }), field: "connectors[0].env" },
      { name: "unknown http field", file: http({ command: planted }), field: "connectors[0]" },
      { name: "unknown stdio field", file: stdio({ url: planted }), field: "connectors[0]" },
      { name: "bad bearer env name", file: http({ bearerTokenEnv: `1${planted}` }), env: {}, field: "connectors[0].bearerTokenEnv" },
      { name: "unset bearer env", file: http({ bearerTokenEnv: "MISSING_TOKEN" }), field: "connectors[0].bearerTokenEnv" },
      { name: "blank bearer env", file: http({ bearerTokenEnv: "BLANK_TOKEN" }), env: { BLANK_TOKEN: "   " }, field: "connectors[0].bearerTokenEnv" },
      { name: "bearer env invalid header chars", file: http({ bearerTokenEnv: "BAD_TOKEN" }), env: { BAD_TOKEN: `${planted}\nX: y` }, field: "connectors[0].bearerTokenEnv" },
      { name: "headersEnv not object", file: http({ headersEnv: planted }), field: "connectors[0].headersEnv" },
      { name: "headersEnv bad header name", file: http({ headersEnv: { "Bad Header": "V" } }), env: { V: "ok" }, field: "connectors[0].headersEnv" },
      { name: "headersEnv refused header", file: http({ headersEnv: { Host: "V" } }), env: { V: "example.com" }, field: "connectors[0].headersEnv" },
      { name: "headersEnv refused header any case", file: http({ headersEnv: { "Mcp-Session-Id": "V" } }), env: { V: "abc" }, field: "connectors[0].headersEnv" },
      {
        name: "headersEnv both Authorization",
        file: http({ bearerTokenEnv: "TOKEN", headersEnv: { authorization: "OTHER" } }),
        env: { TOKEN: "a", OTHER: "b" },
        field: "connectors[0].headersEnv",
      },
      { name: "headersEnv unset variable", file: http({ headersEnv: { "X-A": "MISSING" } }), field: "connectors[0].headersEnv" },
      { name: "headersEnv blank variable", file: http({ headersEnv: { "X-A": "BLANK" } }), env: { BLANK: "  " }, field: "connectors[0].headersEnv" },
      { name: "headersEnv value newline", file: http({ headersEnv: { "X-A": "BAD" } }), env: { BAD: "a\nb" }, field: "connectors[0].headersEnv" },
      {
        name: "duplicate header ignoring case",
        file: http({ headersEnv: { "X-A": "ONE", "x-a": "TWO" } }),
        env: { ONE: "1", TWO: "2" },
        field: "connectors[0].headersEnv",
      },
      { name: "missing command", file: { connectors: [{ id: "x", transport: "stdio" }] }, field: "connectors[0].command" },
      { name: "relative command", file: stdio({ command: `./${planted}` }), field: "connectors[0].command" },
      { name: "command with newline", file: stdio({ command: `/bin/${planted}\nx` }), field: "connectors[0].command" },
      { name: "command with NUL", file: stdio({ command: `/bin/${planted}\u0000` }), field: "connectors[0].command" },
      { name: "args not array", file: stdio({ args: planted }), field: "connectors[0].args" },
      { name: "too many args", file: stdio({ args: Array.from({ length: 65 }, () => "a") }), field: "connectors[0].args" },
      { name: "arg not string", file: stdio({ args: [planted, 1] }), field: "connectors[0].args" },
      { name: "arg with NUL", file: stdio({ args: [`a\u0000${planted}`] }), field: "connectors[0].args" },
      { name: "arg too long", file: stdio({ args: ["a".repeat(4001)] }), field: "connectors[0].args" },
      { name: "passEnv not array", file: stdio({ passEnv: planted }), field: "connectors[0].passEnv" },
      { name: "too many passEnv", file: stdio({ passEnv: Array.from({ length: 33 }, () => "A") }), field: "connectors[0].passEnv" },
      { name: "bad passEnv name", file: stdio({ passEnv: [`9${planted}`] }), field: "connectors[0].passEnv[0]" },
      { name: "TAPS passEnv", file: stdio({ passEnv: ["TAPS_CHAT_API_KEY"] }), field: "connectors[0].passEnv[0]" },
    ];
    for (const item of cases) {
      const error = expectConfigError(() =>
        loadConfig({ TAPS_MCP_CONNECTORS_FILE: path, ...item.env }, () => JSON.stringify(item.file)),
      );
      expect(error.message, item.name).toContain(item.field);
      expect(error.message, item.name).not.toContain(planted);
      expect(error.message, item.name).not.toContain(path);
    }
  });

  test("boundary values and prototype-like names are accepted safely", () => {
    const config = loadConnectors(
      {
        connectors: [
          {
            id: "a".repeat(24),
            name: "x".repeat(100),
            transport: "streamable-http",
            url: `https://example.com/${"a".repeat(1980)}`,
            headersEnv: Object.fromEntries([
              ["X-A", "A"],
              ["__proto__", "PROTO"],
            ]),
          },
          {
            id: "b",
            transport: "stdio",
            command: "mcp",
            args: Array.from({ length: 64 }, () => ""),
            passEnv: Array.from({ length: 32 }, (_, i) => `VAR_${i}`),
          },
        ],
      },
      { A: "a".repeat(4000), PROTO: "proto-value" },
    );
    expect(config.connectors?.[0]?.name).toBe("x".repeat(100));
    const headers = config.connectors?.[0]?.transport === "streamable-http" ? config.connectors[0].headers : {};
    expect(Object.prototype.hasOwnProperty.call(headers, "__proto__")).toBe(true);
    expect(headers["__proto__"]).toBe("proto-value");
    expect(config.connectors?.[1]?.transport === "stdio" ? config.connectors[1].args : []).toHaveLength(64);
  });
});
