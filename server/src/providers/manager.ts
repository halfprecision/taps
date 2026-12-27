import type { Database } from "bun:sqlite";
import { authorizeAdmin } from "../api/admin-auth.ts";
import { DEFAULT_COMMANDS, type ProviderConfig } from "../config/providers.ts";
import { listProviders, type ManagedProvider, type ManagedProviderKind } from "../store/providers.ts";
import { createProviderDriver } from "./create.ts";
import { DisabledDriver } from "./disabled.ts";
import type { ProviderRegistry } from "./registry.ts";
import { DEFAULT_OPENAI_BASE_URL } from "./responses.ts";
import type { ProviderDriver, ProviderInfo } from "./types.ts";

export interface ProviderManagerOptions {
  readonly db: Database;
  readonly registry: ProviderRegistry;
  readonly adminToken?: string | undefined;
  readonly readonly?: boolean | undefined;
  readonly allowCli?: boolean | undefined;
}

export function isCliKind(kind: ManagedProviderKind): kind is "codex-cli" | "claude-cli" | "vibe-cli" {
  return kind === "codex-cli" || kind === "claude-cli" || kind === "vibe-cli";
}

export function isApiKind(kind: ManagedProviderKind): kind is "chat-completions" | "openai-responses" {
  return kind === "chat-completions" || kind === "openai-responses";
}

function configFor(row: ManagedProvider): ProviderConfig {
  if (row.kind === "chat-completions") {
    const base = { kind: "chat-completions" as const, id: row.id, name: row.name, baseUrl: row.baseUrl ?? "" };
    return row.apiKey === null ? base : { ...base, apiKey: row.apiKey };
  }
  if (row.kind === "openai-responses") {
    return {
      kind: "openai-responses",
      id: row.id,
      name: row.name,
      baseUrl: row.baseUrl ?? DEFAULT_OPENAI_BASE_URL,
      ...(row.apiKey === null ? {} : { apiKey: row.apiKey }),
      ...(row.reasoningEffort === null ? {} : { reasoningEffort: row.reasoningEffort }),
    };
  }
  const base = {
    id: row.id,
    name: row.name,
    command: DEFAULT_COMMANDS[row.kind],
    extraArgs: [] as string[],
    passEnv: [] as string[],
    timeoutSeconds: 300,
  };
  if (row.kind === "codex-cli") return { kind: "codex-cli", ...base };
  if (row.kind === "claude-cli") return { kind: "claude-cli", ...base };
  return { kind: "vibe-cli", ...base };
}

export class ProviderManager {
  private readonly db: Database;
  private readonly registry: ProviderRegistry;
  private readonly adminToken: string | undefined;
  private readonly readonlyMode: boolean;
  private readonly allowCli: boolean;

  constructor(options: ProviderManagerOptions) {
    this.db = options.db;
    this.registry = options.registry;
    this.adminToken =
      options.adminToken === undefined || options.adminToken === "" ? undefined : options.adminToken;
    this.readonlyMode = options.readonly === true;
    this.allowCli = options.allowCli === true;
    for (const row of listProviders(this.db)) {
      if (this.registry.isConfig(row.id)) {
        console.warn(`Provider "${row.id}" is set in the server's configuration; the stored provider is ignored.`);
        continue;
      }
      this.apply(row);
    }
  }

  get canManageProviders(): boolean {
    return !this.readonlyMode;
  }

  get requiresAdminToken(): boolean {
    return this.adminToken !== undefined && !this.readonlyMode;
  }

  get cliAllowed(): boolean {
    return this.allowCli;
  }

  apply(row: ManagedProvider): void {
    const driver = this.driverFor(row);
    const disabled = !row.enabled || (isCliKind(row.kind) && !this.allowCli);
    this.registry.setManaged(disabled ? new DisabledDriver(driver) : driver);
  }

  driverFor(row: ManagedProvider): ProviderDriver & { describe(): ProviderInfo } {
    return createProviderDriver(configFor(row));
  }

  drop(id: string): void {
    this.registry.removeManaged(id);
  }

  idFor(kind: ManagedProviderKind, name: string): string {
    let base: string;
    if (isApiKind(kind)) {
      const slug = name
        .toLowerCase()
        .replace(/[^a-z0-9]+/g, "-")
        .replace(/^-+|-+$/g, "")
        .slice(0, 48);
      base = slug === "" ? "provider" : slug;
    } else {
      base = kind;
    }
    const taken = new Set<string>([
      "chat-completions",
      "openai-responses",
      "detected",
      "test",
      ...this.registry.ids(),
    ]);
    for (const row of listProviders(this.db)) taken.add(row.id);
    if (!taken.has(base)) return base;
    for (let n = 2; ; n += 1) {
      const candidate = `${base}-${n}`;
      if (!taken.has(candidate)) return candidate;
    }
  }

  authorize(request: Request): void {
    authorizeAdmin(request, {
      adminToken: this.adminToken,
      readonly: this.readonlyMode,
      subject: "providers",
    });
  }
}
