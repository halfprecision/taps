import type { Database } from "bun:sqlite";
import { createHash } from "node:crypto";
import { authorizeAdmin } from "../api/admin-auth.ts";
import { previewKey } from "../api/providers.ts";
import { isRecord, type JsonObject } from "../domain/blocks.ts";
import type { ApprovalMode } from "../domain/approvals.ts";
import {
  checkConnectorId,
  type Connector,
  type ConnectorTransport,
} from "../domain/connectors.ts";
import type { ToolDefinition } from "../providers/types.ts";
import { classifyTool, needsApproval, type ToolClass } from "../approvals/classify.ts";
import { getConfigConnectorApproval, listConnectors, storedConnector, type ManagedConnector } from "../store/connectors.ts";
import { McpError } from "./errors.ts";
import { McpHttpTransport } from "./http.ts";
import { offeredToolName } from "./names.ts";
import { formatToolResult } from "./results.ts";
import { McpSession, type McpTool, type McpTransport } from "./session.ts";
import { McpStdioTransport } from "./stdio.ts";

export const MAX_REQUEST_TOOLS = 64;
export const MAX_REQUEST_DEFINITION_BYTES = 128 * 1024;
const LOCAL_COMMAND_OFF_MESSAGE = "Local command connectors are turned off on this server.";

export interface ConnectorLimits {
  readonly connectTimeoutMs: number;
  readonly callTimeoutMs: number;
  readonly prepareWaitMs: number;
  readonly retryDelayMs: number;
  readonly maxResponseBytes: number;
}

export const DEFAULT_CONNECTOR_LIMITS: ConnectorLimits = {
  connectTimeoutMs: 15_000,
  callTimeoutMs: 60_000,
  prepareWaitMs: 5_000,
  retryDelayMs: 30_000,
  maxResponseBytes: 4 * 1024 * 1024,
};

export interface ConnectorManagerOptions {
  readonly db: Database;
  readonly config?: readonly Connector[] | undefined;
  readonly adminToken?: string | undefined;
  readonly readonly?: boolean | undefined;
  readonly allowStdio?: boolean | undefined;
  readonly limits?: Partial<ConnectorLimits> | undefined;
}

export interface ConnectorApprovalRequest {
  readonly connectorId: string;
  readonly connectorName: string;
  readonly toolName: string;
  readonly toolTitle: string | null;
  readonly args: JsonObject;
  readonly toolClass: ToolClass;
  readonly connectionHash: string;
}

export interface ConnectorCallResult {
  readonly valid: boolean;
  readonly ok: boolean;
  readonly output: string;
  readonly approval?: ConnectorApprovalRequest | undefined;
  /** The call was sent but its answer never arrived, so the action may have happened. */
  readonly uncertain?: true | undefined;
}

export interface ConnectorToolset {
  readonly definitions: readonly ToolDefinition[];
  has(name: string): boolean;
  call(name: string, rawArguments: string, signal: AbortSignal): Promise<ConnectorCallResult>;
}

export const EMPTY_TOOLSET: ConnectorToolset = {
  definitions: [],
  has: () => false,
  call: async () => ({ valid: false, ok: false, output: "error: unknown tool" }),
};

export type ConnectorSource = "config" | "managed";
export type ConnectorStatus = "connected" | "error" | "disabled" | "disconnected";

export interface ConnectorToolSummary {
  readonly name: string;
  readonly description: string;
  readonly offeredAs: string;
  readonly access: ToolClass;
}

export interface ConnectorKeyPreview {
  readonly name: string;
  readonly preview: string;
}

interface ConnectorDescriptionBase {
  readonly id: string;
  readonly name: string;
  readonly transport: ConnectorTransport;
  readonly enabled: boolean;
  readonly approval: ApprovalMode;
  readonly status: ConnectorStatus;
  readonly lastError: string | null;
  readonly tools: readonly ConnectorToolSummary[];
}

export interface ConfigConnectorDescription extends ConnectorDescriptionBase {
  readonly source: "config";
}

export interface ManagedHttpConnectorDescription extends ConnectorDescriptionBase {
  readonly source: "managed";
  readonly transport: "streamable-http";
  readonly url: string;
  readonly headers: readonly ConnectorKeyPreview[];
  readonly createdAt: string;
  readonly updatedAt: string;
}

export interface ManagedStdioConnectorDescription extends ConnectorDescriptionBase {
  readonly source: "managed";
  readonly transport: "stdio";
  readonly command: string;
  readonly args: readonly string[];
  readonly env: readonly ConnectorKeyPreview[];
  readonly createdAt: string;
  readonly updatedAt: string;
}

export type ConnectorDescription =
  | ConfigConnectorDescription
  | ManagedHttpConnectorDescription
  | ManagedStdioConnectorDescription;

export type ParsedConnectorArguments =
  | { readonly ok: true; readonly args: JsonObject }
  | { readonly ok: false; readonly message: string };

/** Parses raw tool arguments the same way for the manager and the turn runner. */
export function parseConnectorToolArguments(raw: string): ParsedConnectorArguments {
  if (raw.trim() === "") return { ok: true, args: {} };
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, message: "The arguments are not valid JSON." };
  }
  if (!isRecord(parsed)) {
    return { ok: false, message: "The arguments must be a JSON object." };
  }
  return { ok: true, args: parsed as unknown as JsonObject };
}

interface RuntimeEntry {
  connector: Connector;
  readonly source: ConnectorSource;
  row: ManagedConnector | null;
  status: ConnectorStatus;
  lastError: string | null;
  tools: readonly McpTool[];
  session: McpSession | null;
  connecting: Promise<void> | null;
  connectAbort: AbortController | null;
  connectingSession: McpSession | null;
  retryAfter: number;
  generation: number;
}

interface ToolTarget {
  readonly connectorId: string;
  readonly toolName: string;
}

function initialState(connector: Connector, allowStdio: boolean): { status: ConnectorStatus; lastError: string | null } {
  if (connector.transport === "stdio" && !allowStdio) {
    return { status: "disabled", lastError: LOCAL_COMMAND_OFF_MESSAGE };
  }
  if (!connector.enabled) return { status: "disabled", lastError: null };
  return { status: "disconnected", lastError: null };
}

function recordsEqual(a: Readonly<Record<string, string>>, b: Readonly<Record<string, string>>): boolean {
  const aKeys = Object.keys(a);
  const bKeys = Object.keys(b);
  if (aKeys.length !== bKeys.length) return false;
  return aKeys.every(
    (key) => Object.prototype.hasOwnProperty.call(b, key) && a[key] === b[key],
  );
}

function arraysEqual(a: readonly string[], b: readonly string[]): boolean {
  return a.length === b.length && a.every((value, index) => value === b[index]);
}

function onlyNameDiffers(a: Connector, b: Connector): boolean {
  if (a.id !== b.id || a.transport !== b.transport || a.enabled !== b.enabled) return false;
  if (a.transport === "streamable-http" && b.transport === "streamable-http") {
    return a.url === b.url && recordsEqual(a.headers, b.headers);
  }
  if (a.transport === "stdio" && b.transport === "stdio") {
    return (
      a.command === b.command &&
      arraysEqual(a.args, b.args) &&
      recordsEqual(a.env, b.env) &&
      arraysEqual(a.passEnv ?? [], b.passEnv ?? [])
    );
  }
  return false;
}

function previewOf(value: string): string {
  return previewKey(value) ?? "...";
}

export function connectorConnectionHash(connector: Connector): string {
  const material =
    connector.transport === "streamable-http"
      ? JSON.stringify({ transport: connector.transport, url: connector.url })
      : JSON.stringify({ transport: connector.transport, command: connector.command, args: connector.args });
  return createHash("sha256").update(material).digest("hex");
}

function describeEntry(entry: RuntimeEntry, approval: ApprovalMode): ConnectorDescription {
  const connector = entry.connector;
  const tools = entry.tools.map((tool) => ({
    name: tool.name,
    description: tool.description,
    offeredAs: offeredToolName(connector.id, tool.name),
    access: classifyTool(tool),
  }));
  const base = {
    id: connector.id,
    name: connector.name,
    transport: connector.transport,
    enabled: connector.enabled,
    approval,
    status: entry.status,
    lastError: entry.lastError,
    tools,
  };
  if (entry.source === "config") {
    return { ...base, source: "config" };
  }
  const createdAt = entry.row?.createdAt ?? "";
  const updatedAt = entry.row?.updatedAt ?? "";
  if (connector.transport === "streamable-http") {
    return {
      ...base,
      source: "managed",
      transport: "streamable-http",
      url: connector.url,
      headers: Object.entries(connector.headers).map(([name, value]) => ({ name, preview: previewOf(value) })),
      createdAt,
      updatedAt,
    };
  }
  return {
    ...base,
    source: "managed",
    transport: "stdio",
    command: connector.command,
    args: connector.args,
    env: Object.entries(connector.env).map(([name, value]) => ({ name, preview: previewOf(value) })),
    createdAt,
    updatedAt,
  };
}

export class ConnectorManager {
  private readonly db: Database;
  private readonly limits: ConnectorLimits;
  private readonly adminToken: string | undefined;
  private readonly readonlyMode: boolean;
  private readonly allowStdio: boolean;
  private readonly entries = new Map<string, RuntimeEntry>();
  private readonly configIds = new Set<string>();
  private readonly sessions = new Set<McpSession>();
  private shuttingDown = false;
  private shutdownPromise: Promise<void> | null = null;

  constructor(options: ConnectorManagerOptions) {
    this.db = options.db;
    this.limits = { ...DEFAULT_CONNECTOR_LIMITS, ...options.limits };
    this.adminToken =
      options.adminToken === undefined || options.adminToken === "" ? undefined : options.adminToken;
    this.readonlyMode = options.readonly === true;
    this.allowStdio = options.allowStdio === true;

    for (const connector of options.config ?? []) {
      this.configIds.add(connector.id);
      this.entries.set(connector.id, this.makeEntry(connector, "config", null));
    }
    for (const row of listConnectors(this.db)) {
      if (this.configIds.has(row.id)) {
        console.warn(`Connector "${row.id}" is set in the server's configuration; the stored connector is ignored.`);
        continue;
      }
      const connector = storedConnector(row);
      this.entries.set(row.id, this.makeEntry(connector, "managed", row));
    }
  }

  get canManage(): boolean {
    return !this.readonlyMode;
  }

  get requiresAdminToken(): boolean {
    return this.adminToken !== undefined && !this.readonlyMode;
  }

  get stdioAllowed(): boolean {
    return this.allowStdio;
  }

  isConfig(id: string): boolean {
    return this.configIds.has(id);
  }

  authorize(request: Request): void {
    authorizeAdmin(request, {
      adminToken: this.adminToken,
      readonly: this.readonlyMode,
      subject: "connectors",
    });
  }

  describe(id: string): ConnectorDescription | null {
    const entry = this.entries.get(id);
    return entry === undefined ? null : describeEntry(entry, this.approvalModeFor(entry));
  }

  list(): ConnectorDescription[] {
    return [...this.entries.values()].map((entry) => describeEntry(entry, this.approvalModeFor(entry)));
  }

  private approvalModeFor(entry: RuntimeEntry): ApprovalMode {
    if (entry.source === "managed") return entry.row?.approval ?? "changes";
    return getConfigConnectorApproval(this.db, entry.connector.id);
  }

  idFor(name: string): string {
    const slug = name
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 20)
      .replace(/-+$/g, "");
    const base = slug === "" ? "connector" : slug;
    const taken = new Set<string>();
    for (const id of this.entries.keys()) taken.add(id);
    for (const id of this.configIds) taken.add(id);
    for (const row of listConnectors(this.db)) taken.add(row.id);
    if (!taken.has(base)) return base;
    for (let n = 2; ; n += 1) {
      const candidate = `${base}-${n}`;
      if (!taken.has(candidate) && checkConnectorId(candidate) === null) return candidate;
    }
  }

  apply(row: ManagedConnector): void {
    if (this.configIds.has(row.id)) return;
    const connector = storedConnector(row);
    const existing = this.entries.get(row.id);
    if (existing !== undefined && onlyNameDiffers(existing.connector, connector)) {
      existing.connector = connector;
      existing.row = row;
      return;
    }
    if (existing !== undefined) {
      const oldSession = existing.session;
      existing.session = null;
      existing.generation += 1;
      this.cancelConnect(existing);
      if (oldSession !== null) void this.closeSession(oldSession);
    }
    const entry = this.makeEntry(connector, "managed", row);
    this.entries.set(row.id, entry);
  }

  drop(id: string): Promise<void> {
    if (this.configIds.has(id)) return Promise.resolve();
    const existing = this.entries.get(id);
    if (existing === undefined) return Promise.resolve();
    this.entries.delete(id);
    existing.generation += 1;
    this.cancelConnect(existing);
    const session = existing.session;
    existing.session = null;
    if (session === null) return Promise.resolve();
    return this.closeSession(session);
  }

  async refresh(id: string): Promise<void> {
    const entry = this.entries.get(id);
    if (entry === undefined || entry.status === "disabled") return;
    const oldSession = entry.session;
    entry.session = null;
    entry.generation += 1;
    this.cancelConnect(entry);
    entry.status = "disconnected";
    entry.lastError = null;
    if (oldSession !== null) await this.closeSession(oldSession);
    if (this.shuttingDown) return;
    await this.startConnect(entry);
  }

  start(): void {
    if (this.shuttingDown) return;
    for (const entry of this.entries.values()) {
      if (entry.status === "disabled") continue;
      try {
        void this.startConnect(entry).catch(() => {});
      } catch {
        // Starting in the background must never throw.
      }
    }
  }

  async prepare(signal: AbortSignal): Promise<ConnectorToolset> {
    if (this.entries.size === 0) return EMPTY_TOOLSET;
    const now = Date.now();
    const waits: Promise<void>[] = [];
    for (const entry of this.entries.values()) {
      if (entry.status === "disabled" || entry.status === "connected") continue;
      if (entry.retryAfter > now) continue;
      waits.push(this.startConnect(entry).catch(() => {}));
    }
    if (waits.length > 0) {
      await this.waitBounded(waits, signal, this.limits.prepareWaitMs);
    }
    return this.buildToolset();
  }

  shutdown(): Promise<void> {
    if (this.shutdownPromise !== null) return this.shutdownPromise;
    this.shuttingDown = true;
    for (const entry of this.entries.values()) {
      entry.generation += 1;
      this.cancelConnect(entry);
      entry.session = null;
      if (entry.status !== "disabled") entry.status = "disconnected";
    }
    const sessions = [...this.sessions];
    this.shutdownPromise = Promise.all(sessions.map((session) => this.closeSession(session))).then(() => {});
    return this.shutdownPromise;
  }

  private makeEntry(connector: Connector, source: ConnectorSource, row: ManagedConnector | null): RuntimeEntry {
    const initial = initialState(connector, this.allowStdio);
    return {
      connector,
      source,
      row,
      status: initial.status,
      lastError: initial.lastError,
      tools: [],
      session: null,
      connecting: null,
      connectAbort: null,
      connectingSession: null,
      retryAfter: 0,
      generation: 0,
    };
  }

  private isCurrent(entry: RuntimeEntry, generation: number): boolean {
    return this.entries.get(entry.connector.id) === entry && entry.generation === generation;
  }

  private createTransport(connector: Connector): McpTransport {
    if (connector.transport === "streamable-http") {
      return new McpHttpTransport({
        url: connector.url,
        headers: connector.headers,
        maxResponseBytes: this.limits.maxResponseBytes,
      });
    }
    return new McpStdioTransport({
      command: connector.command,
      args: connector.args,
      env: connector.env,
      passEnv: connector.passEnv,
      maxResponseBytes: this.limits.maxResponseBytes,
    });
  }

  private startConnect(entry: RuntimeEntry): Promise<void> {
    if (this.shuttingDown) return Promise.resolve();
    if (entry.status === "disabled") return Promise.resolve();
    if (entry.connecting !== null) return entry.connecting;
    if (!this.isCurrent(entry, entry.generation)) return Promise.resolve();
    const generation = entry.generation;
    let attempt: Promise<void>;
    attempt = this.doConnect(entry, generation)
      .catch(() => {})
      .finally(() => {
        if (entry.connecting === attempt) entry.connecting = null;
      });
    entry.connecting = attempt;
    return attempt;
  }

  private async doConnect(entry: RuntimeEntry, generation: number): Promise<void> {
    const connector = entry.connector;
    let session: McpSession | null = null;
    let sessionRef: McpSession | null = null;
    const deadline = new AbortController();
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      deadline.abort();
    }, this.limits.connectTimeoutMs);
    try {
      entry.connectAbort = deadline;
      const transport = this.createTransport(connector);
      session = new McpSession(transport, {
        timeoutMs: this.limits.callTimeoutMs,
        handshakeTimeoutMs: this.limits.connectTimeoutMs,
        onClosed: () => {
          if (sessionRef !== null) this.handleSessionClosed(entry, generation, sessionRef);
        },
      });
      sessionRef = session;
      entry.connectingSession = session;
      this.sessions.add(session);
      await session.initialize(deadline.signal);
      if (!this.isCurrent(entry, generation) || this.shuttingDown) {
        await this.closeSession(session);
        return;
      }
      const tools = await session.listTools(deadline.signal);
      if (!this.isCurrent(entry, generation) || this.shuttingDown) {
        await this.closeSession(session);
        return;
      }
      entry.connectingSession = null;
      entry.connectAbort = null;
      entry.session = session;
      entry.tools = tools;
      entry.status = "connected";
      entry.lastError = null;
      entry.retryAfter = 0;
    } catch (error) {
      const mapped = this.mapConnectError(error, timedOut);
      if (session !== null) await this.closeSession(session);
      if (!this.isCurrent(entry, generation) || this.shuttingDown) return;
      entry.status = "error";
      entry.lastError = mapped.message;
      entry.session = null;
      entry.retryAfter = Date.now() + this.limits.retryDelayMs;
    } finally {
      clearTimeout(timer);
      if (entry.connectingSession === session) entry.connectingSession = null;
      if (entry.connectAbort === deadline) entry.connectAbort = null;
    }
  }

  private cancelConnect(entry: RuntimeEntry): void {
    const abort = entry.connectAbort;
    entry.connectAbort = null;
    if (abort !== null) abort.abort();
    const session = entry.connectingSession;
    entry.connectingSession = null;
    if (session !== null) void this.closeSession(session);
    entry.connecting = null;
  }

  private mapConnectError(error: unknown, timedOut: boolean): McpError {
    if (error instanceof McpError) {
      if (timedOut && error.code === "aborted") return new McpError("timeout");
      return error;
    }
    return new McpError("protocol");
  }

  private handleSessionClosed(entry: RuntimeEntry, generation: number, session: McpSession): void {
    if (!this.isCurrent(entry, generation) || this.shuttingDown) return;
    if (entry.session !== session) return;
    entry.session = null;
    entry.status = "error";
    entry.lastError = new McpError("closed").message;
    entry.retryAfter = 0;
    void this.closeSession(session);
  }

  private closeSession(session: McpSession): Promise<void> {
    return session
      .close()
      .catch(() => {})
      .finally(() => {
        this.sessions.delete(session);
      });
  }

  private async waitBounded(
    promises: readonly Promise<void>[],
    signal: AbortSignal,
    maxMs: number,
  ): Promise<void> {
    if (promises.length === 0 || signal.aborted) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let onAbort: (() => void) | undefined;
    const stop = new Promise<void>((resolve) => {
      timer = setTimeout(resolve, maxMs);
      onAbort = () => resolve();
      signal.addEventListener("abort", onAbort, { once: true });
    });
    try {
      await Promise.race([Promise.all(promises).then(() => {}), stop]);
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      if (onAbort !== undefined) signal.removeEventListener("abort", onAbort);
    }
  }

  private buildToolset(): ConnectorToolset {
    const definitions: ToolDefinition[] = [];
    const targets = new Map<string, ToolTarget>();
    let bytes = 0;
    let omitted = 0;
    let full = false;
    for (const entry of this.entries.values()) {
      if (entry.status !== "connected") continue;
      for (const tool of entry.tools) {
        if (full) {
          omitted += 1;
          continue;
        }
        const offered = offeredToolName(entry.connector.id, tool.name);
        // Providers refuse a request that names one tool twice.
        if (targets.has(offered)) continue;
        const definition: ToolDefinition = {
          name: offered,
          description: `[${entry.connector.name}] ${tool.description}`,
          parameters: tool.inputSchema,
        };
        const size = new TextEncoder().encode(
          JSON.stringify({
            name: definition.name,
            description: definition.description,
            parameters: definition.parameters,
          }),
        ).byteLength;
        if (definitions.length >= MAX_REQUEST_TOOLS || bytes + size > MAX_REQUEST_DEFINITION_BYTES) {
          full = true;
          omitted += 1;
          continue;
        }
        definitions.push(definition);
        bytes += size;
        targets.set(offered, { connectorId: entry.connector.id, toolName: tool.name });
      }
    }
    if (omitted > 0) {
      console.warn(
        `MCP connector tools were left out of this request: ${definitions.length} included, ${omitted} left out (limits: ${MAX_REQUEST_TOOLS} tools and ${MAX_REQUEST_DEFINITION_BYTES} bytes).`,
      );
    }
    const frozenDefinitions: readonly ToolDefinition[] = definitions;
    return {
      definitions: frozenDefinitions,
      has: (name: string) => targets.has(name),
      call: async (name, rawArguments, signal) => {
        try {
          const target = targets.get(name);
          if (target === undefined) {
            return { valid: false, ok: false, output: "error: unknown tool" };
          }
          const parsed = parseConnectorToolArguments(rawArguments);
          if (!parsed.ok) {
            return { valid: false, ok: false, output: `error: ${parsed.message}` };
          }
          const entry = this.entries.get(target.connectorId);
          if (entry === undefined) return failed("this connector was removed");
          if (entry.status === "disabled") return failed("this connector is turned off");
          const liveTool = entry.tools.find((tool) => tool.name === target.toolName);
          const toolClass: ToolClass = liveTool === undefined ? "permanent" : classifyTool(liveTool);
          if (needsApproval(this.approvalModeFor(entry), toolClass)) {
            return {
              valid: true,
              ok: false,
              output: "error: this action needs the owner's approval first",
              approval: {
                connectorId: entry.connector.id,
                connectorName: entry.connector.name,
                toolName: target.toolName,
                toolTitle: liveTool?.title ?? null,
                args: parsed.args,
                toolClass,
                connectionHash: connectorConnectionHash(entry.connector),
              },
            };
          }
          return await this.callConnectorTool(target.connectorId, target.toolName, parsed.args, signal, false);
        } catch {
          return {
            valid: true,
            ok: false,
            output: "error: the connector could not be reached: The connector failed.",
          };
        }
      },
    };
  }

  /** Runs an approved connector action once, after re-checking that it is still safe to do so. */
  async runApproved(
    action: {
      readonly connectorId: string;
      readonly toolName: string;
      readonly args: JsonObject;
      readonly connectionHash: string;
    },
    signal: AbortSignal,
  ): Promise<ConnectorCallResult> {
    try {
      // Also runs after a reconnect: the connector may change while the call waits.
      const check = (entry: RuntimeEntry | undefined): ConnectorCallResult | null => {
        if (entry === undefined) return failed("this connector was removed");
        if (!entry.connector.enabled || entry.status === "disabled") return failed("this connector is turned off");
        if (connectorConnectionHash(entry.connector) !== action.connectionHash) {
          return { valid: true, ok: false, output: "error: this connector was changed after the approval" };
        }
        return null;
      };
      const initial = this.entries.get(action.connectorId);
      const initialProblem = check(initial);
      if (initialProblem !== null || initial === undefined) return initialProblem ?? failed("this connector was removed");
      if (signal.aborted) return stopped();
      let entry = initial;
      if (entry.status !== "connected" || entry.session === null) {
        const waited = await this.waitForConnect(entry, signal);
        if (waited === "aborted") return stopped();
        const current = this.entries.get(action.connectorId);
        const problem = check(current);
        if (problem !== null || current === undefined) return problem ?? failed("this connector was removed");
        if (current.status !== "connected" || current.session === null) {
          return reachedFailure(current.lastError ?? new McpError("unreachable").message);
        }
        entry = current;
      }
      const checkReady = (ready: RuntimeEntry): ConnectorCallResult | null => {
        const problem = check(ready);
        if (problem !== null) return problem;
        if (ready.tools.some((tool) => tool.name === action.toolName)) return null;
        return { valid: true, ok: false, output: "error: the connector no longer offers this tool" };
      };
      const problem = checkReady(entry);
      if (problem !== null) return problem;
      return await this.callWithEntry(
        entry,
        action.connectorId,
        action.toolName,
        action.args,
        signal,
        false,
        checkReady,
      );
    } catch {
      return reachedFailure(new McpError("unreachable").message);
    }
  }

  private async callConnectorTool(
    connectorId: string,
    toolName: string,
    args: JsonObject,
    signal: AbortSignal,
    retried: boolean,
  ): Promise<ConnectorCallResult> {
    try {
      const entry = this.entries.get(connectorId);
      if (entry === undefined) return failed("this connector was removed");
      if (entry.status === "disabled") return failed("this connector is turned off");
      if (signal.aborted) return stopped();
      if (entry.status !== "connected" || entry.session === null) {
        const waited = await this.waitForConnect(entry, signal);
        if (waited === "aborted") return stopped();
        const current = this.entries.get(connectorId);
        if (current === undefined) return failed("this connector was removed");
        if (current.status === "disabled") return failed("this connector is turned off");
        if (current.status !== "connected" || current.session === null) {
          return reachedFailure(current.lastError ?? new McpError("unreachable").message);
        }
        return await this.callWithEntry(current, connectorId, toolName, args, signal, retried);
      }
      return await this.callWithEntry(entry, connectorId, toolName, args, signal, retried);
    } catch {
      return reachedFailure(new McpError("unreachable").message);
    }
  }

  private async callWithEntry(
    entry: RuntimeEntry,
    connectorId: string,
    toolName: string,
    args: JsonObject,
    signal: AbortSignal,
    retried: boolean,
    checkReady?: (ready: RuntimeEntry) => ConnectorCallResult | null,
  ): Promise<ConnectorCallResult> {
    const session = entry.session;
    if (session === null) return reachedFailure(entry.lastError ?? new McpError("closed").message);
    try {
      const result = await session.callTool(toolName, args, signal);
      const formatted = formatToolResult(result);
      return { valid: true, ok: formatted.ok, output: formatted.output };
    } catch (error) {
      if (!(error instanceof McpError)) {
        return reachedFailure(new McpError("unreachable").message);
      }
      if (error.code === "aborted") return stopped();
      if (error.code === "timeout") {
        return { valid: true, ok: false, output: "error: the connector did not answer in time", uncertain: true };
      }
      if (error.code === "rpc") {
        return {
          valid: true,
          ok: false,
          output: `error: the connector answered with an error: ${error.detail ?? ""}`,
        };
      }
      if (error.code === "session_expired" && !retried) {
        // Another call may have reconnected already; leave that newer session alone.
        if (entry.session === session) {
          entry.session = null;
          if (!this.shuttingDown) entry.status = "disconnected";
        }
        // Other calls may still be waiting on the old session; closing it now would stop them.
        session.whenIdle(() => void this.closeSession(session));
        if (signal.aborted) return stopped();
        const current = this.entries.get(connectorId);
        if (current === undefined) return failed("this connector was removed");
        if (current.status === "disabled") return failed("this connector is turned off");
        if (current.status !== "connected" || current.session === null) {
          const waited = await this.waitForConnect(current, signal);
          if (waited === "aborted") return stopped();
        }
        const ready = this.entries.get(connectorId);
        if (ready === undefined) return failed("this connector was removed");
        if (ready.status !== "connected" || ready.session === null) {
          return reachedFailure(ready.lastError ?? new McpError("session_expired").message);
        }
        const problem = checkReady?.(ready) ?? null;
        if (problem !== null) return problem;
        return await this.callWithEntry(ready, connectorId, toolName, args, signal, true);
      }
      if (error.code === "too_large" && entry.connector.transport !== "stdio") {
        return { ...reachedFailure(error.message), uncertain: true };
      }
      await this.markError(entry, session, error);
      // An expired session was refused before the tool ran; anything else may have run.
      const failure = reachedFailure(error.message);
      return error.code === "session_expired" ? failure : { ...failure, uncertain: true };
    }
  }

  private async markError(entry: RuntimeEntry, session: McpSession, error: McpError): Promise<void> {
    if (this.entries.get(entry.connector.id) === entry && entry.session === session) {
      entry.session = null;
      entry.status = "error";
      entry.lastError = error.message;
      // It worked before, so the next turn may reconnect at once; only a failed attempt starts the delay.
      entry.retryAfter = 0;
    }
    await this.closeSession(session);
  }

  private async waitForConnect(entry: RuntimeEntry, signal: AbortSignal): Promise<"done" | "aborted"> {
    if (signal.aborted) return "aborted";
    const attempt = this.startConnect(entry);
    if (signal.aborted) return "aborted";
    return new Promise((resolve) => {
      let settled = false;
      const onAbort = (): void => {
        if (settled) return;
        settled = true;
        signal.removeEventListener("abort", onAbort);
        resolve("aborted");
      };
      signal.addEventListener("abort", onAbort, { once: true });
      void attempt.then(
        () => {
          if (settled) return;
          settled = true;
          signal.removeEventListener("abort", onAbort);
          resolve("done");
        },
        () => {
          if (settled) return;
          settled = true;
          signal.removeEventListener("abort", onAbort);
          resolve("done");
        },
      );
    });
  }
}

function failed(reason: string): ConnectorCallResult {
  return { valid: true, ok: false, output: `error: ${reason}` };
}

function reachedFailure(message: string): ConnectorCallResult {
  return { valid: true, ok: false, output: `error: the connector could not be reached: ${message}` };
}

function stopped(): ConnectorCallResult {
  return { valid: true, ok: false, output: "error: the call was stopped" };
}
