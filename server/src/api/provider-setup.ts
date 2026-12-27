import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { DEFAULT_COMMANDS, DEFAULT_NAMES } from "../config/providers.ts";
import { claudeAdapter } from "../providers/cli/claude.ts";
import { codexAdapter } from "../providers/cli/codex.ts";
import { CliDriver, type CliAdapter } from "../providers/cli/driver.ts";
import { findCommand } from "../providers/cli/process.ts";
import { vibeAdapter } from "../providers/cli/vibe.ts";
import { ChatCompletionsDriver } from "../providers/chat-completions.ts";
import type { CliKind, DetectedProvider, ProviderDetector } from "../providers/detect.ts";
import type { ProviderManager } from "../providers/manager.ts";
import type { ProviderModel } from "../providers/models.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import { DEFAULT_OPENAI_BASE_URL, OpenAIResponsesDriver } from "../providers/responses.ts";
import {
  ProviderError,
  type ProviderDriver,
  type ProviderEvent,
  type ProviderKind,
  type ProviderRequest,
} from "../providers/types.ts";
import * as store from "../store/providers.ts";
import { SEND_MESSAGE_TOOL } from "../turns/send-message.ts";
import { ApiError, notFound } from "./errors.ts";
import {
  differentOrigin,
  providerReadOnly,
  readApiKey,
  readBaseUrl,
  readKind,
  readReasoningEffort,
} from "./providers.ts";
import {
  expectObject,
  invalidRequest,
  readJsonBody,
  readOptionalString,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

export interface ProviderSetupDeps {
  readonly db: Database;
  readonly registry: ProviderRegistry;
  readonly manager: ProviderManager;
  readonly detector: ProviderDetector;
  readonly limiter: ProviderCheckLimiter;
}

const CHAT_TEST_FIELDS = ["kind", "baseUrl", "apiKey", "model"] as const;
const RESPONSES_TEST_FIELDS = ["kind", "baseUrl", "apiKey", "model", "reasoningEffort"] as const;
const CLI_TEST_FIELDS = ["kind", "model"] as const;
const PROVIDER_TEST_FIELDS = ["providerId", "apiKey", "baseUrl", "model"] as const;
const MAX_CHECKS = 4;
const MODEL_CHECK_TIMEOUT_MS = 45_000;
const PROVIDER_TIMEOUT_MESSAGE = "The provider took too long to respond.";
const MODEL_NOT_USABLE_MESSAGE = "This model can't be used with Taps. Choose another one.";
const MODEL_PROMPT = "Reply with the single word OK.";

export class ProviderCheckLimiter {
  private active = 0;
  private readonly limit: number;

  constructor(limit = MAX_CHECKS) {
    this.limit = limit;
  }

  tryAcquire(): boolean {
    if (this.active >= this.limit) return false;
    this.active += 1;
    return true;
  }

  release(): void {
    this.active = Math.max(0, this.active - 1);
  }
}

interface TestSuccess {
  readonly ok: true;
  readonly keyVerified: boolean;
  readonly reply: "received" | "not_tested";
  readonly models: readonly ProviderModel[];
  readonly suggestedModel: string | null;
  readonly modelsTruncated: boolean;
}

interface TestFailure {
  readonly ok: false;
  readonly error: { readonly code: string; readonly message: string };
}

type TestResult = TestSuccess | TestFailure;

type CheckPlan =
  | { readonly type: "chat-list"; readonly driver: ChatCompletionsDriver | OpenAIResponsesDriver }
  | { readonly type: "cli-inspect"; readonly kind: CliKind }
  | { readonly type: "model"; readonly driver: ProviderDriver; readonly model: string }
  | { readonly type: "result"; readonly result: TestResult };

interface ExistingProvider {
  readonly driver: ProviderDriver;
  readonly kind: ProviderKind;
  readonly config: boolean;
  readonly row: store.ManagedProvider | null;
}

function failure(code: string, message: string): TestFailure {
  return { ok: false, error: { code, message } };
}

function failureFromError(error: ProviderError, stage: "models" | "reply"): TestFailure {
  if (error.code === "provider_rejected" && error.status === 402) {
    return failure("provider_credit", "The provider asks for more credit.");
  }
  if (stage === "reply" && (error.code === "provider_rejected" || error.code === "provider_protocol")) {
    return failure("model_not_usable", MODEL_NOT_USABLE_MESSAGE);
  }
  return failure(error.code, error.message);
}

function readOptionalModel(body: Record<string, unknown>): string | undefined {
  return readOptionalString(body, "model", 1, 200);
}

function hasField(body: Record<string, unknown>, field: string): boolean {
  return Object.prototype.hasOwnProperty.call(body, field);
}

function readApiKeyValue(raw: unknown): string {
  return readApiKey(raw);
}

function cliDisabled(): ApiError {
  return new ApiError(403, "cli_providers_disabled", "Command-line providers are not allowed on this server.");
}

function checkCliAllowed(manager: ProviderManager): void {
  if (!manager.cliAllowed) throw cliDisabled();
}

function checkCliInstalled(kind: CliKind): void {
  if (findCommand(DEFAULT_COMMANDS[kind], process.env["PATH"] ?? "") === null) {
    throw invalidRequest("That command-line tool is not installed on the server.");
  }
}

function cliAdapterFor(kind: CliKind): CliAdapter {
  if (kind === "claude-cli") return claudeAdapter;
  if (kind === "codex-cli") return codexAdapter;
  return vibeAdapter;
}

function newCliDriver(kind: CliKind): CliDriver {
  return new CliDriver(cliAdapterFor(kind), {
    id: kind,
    name: DEFAULT_NAMES[kind],
    command: DEFAULT_COMMANDS[kind],
  });
}

function resolveProvider(deps: ProviderSetupDeps, id: string): ExistingProvider | null {
  if (deps.registry.isConfig(id)) {
    const driver = deps.registry.get(id);
    if (driver === undefined) return null;
    const kind = driver.describe?.().kind ?? "chat-completions";
    return { driver, kind, config: true, row: null };
  }
  const row = store.getProvider(deps.db, id);
  if (row === null) return null;
  return { driver: deps.manager.driverFor(row), kind: row.kind, config: false, row };
}

function cliFieldError(field: string): ApiError {
  return invalidRequest(`Field "${field}" is not allowed for a command-line provider.`);
}

function planForProvider(
  body: Record<string, unknown>,
  deps: ProviderSetupDeps,
): CheckPlan {
  rejectUnknownFields(body, PROVIDER_TEST_FIELDS);
  const id = readRequiredString(body, "providerId", 1, 200);
  const model = readOptionalModel(body);
  const apiKeyInBody = hasField(body, "apiKey");
  const baseUrlInBody = hasField(body, "baseUrl");
  const existing = resolveProvider(deps, id);
  if (existing === null) throw notFound();
  if (existing.config && (apiKeyInBody || baseUrlInBody)) throw providerReadOnly();
  if (existing.kind !== "chat-completions" && existing.kind !== "openai-responses") {
    if (apiKeyInBody) throw cliFieldError("apiKey");
    if (baseUrlInBody) throw cliFieldError("baseUrl");
    checkCliAllowed(deps.manager);
    checkCliInstalled(existing.kind);
    if (model === undefined) return { type: "cli-inspect", kind: existing.kind };
    return { type: "model", driver: existing.driver, model };
  }
  if (existing.config) {
    if (model !== undefined) return { type: "model", driver: existing.driver, model };
    if (existing.driver instanceof ChatCompletionsDriver || existing.driver instanceof OpenAIResponsesDriver) {
      return { type: "chat-list", driver: existing.driver };
    }
    return { type: "result", result: failure("provider_unreachable", "Could not reach the provider.") };
  }
  const row = existing.row;
  if (row === null) throw notFound();
  let overrideBaseUrl: string | undefined;
  if (baseUrlInBody) overrideBaseUrl = readBaseUrl(body);
  let overrideKey: string | null | undefined;
  if (apiKeyInBody) {
    const rawKey = body["apiKey"];
    overrideKey = rawKey === null ? null : readApiKeyValue(rawKey);
  }
  if (
    overrideBaseUrl !== undefined &&
    row.apiKey !== null &&
    overrideKey === undefined &&
    differentOrigin(row.baseUrl, overrideBaseUrl)
  ) {
    throw new ApiError(400, "api_key_required", "Enter the API key again when you change the server of a provider.");
  }
  const effectiveBaseUrl = overrideBaseUrl ?? row.baseUrl ?? "";
  const effectiveKey = overrideKey === undefined ? row.apiKey : overrideKey;
  const driver =
    row.kind === "openai-responses"
      ? new OpenAIResponsesDriver({
          baseUrl: effectiveBaseUrl,
          ...(effectiveKey === null ? {} : { apiKey: effectiveKey }),
          ...(row.reasoningEffort === null ? {} : { reasoningEffort: row.reasoningEffort }),
        })
      : new ChatCompletionsDriver({
          baseUrl: effectiveBaseUrl,
          ...(effectiveKey === null ? {} : { apiKey: effectiveKey }),
        });
  if (model === undefined) return { type: "chat-list", driver };
  return { type: "model", driver, model };
}

function planForKind(body: Record<string, unknown>, deps: ProviderSetupDeps): CheckPlan {
  const kind = readKind(body);
  if (kind === "openai-responses") {
    rejectUnknownFields(body, RESPONSES_TEST_FIELDS);
    const baseUrl = body["baseUrl"] === undefined ? DEFAULT_OPENAI_BASE_URL : readBaseUrl(body);
    const rawKey = body["apiKey"];
    const apiKey = rawKey === undefined || rawKey === null ? null : readApiKeyValue(rawKey);
    const model = readOptionalModel(body);
    const rawEffort = body["reasoningEffort"];
    const reasoningEffort = rawEffort === undefined ? null : readReasoningEffort(rawEffort);
    const driver = new OpenAIResponsesDriver({
      baseUrl,
      ...(apiKey === null ? {} : { apiKey }),
      ...(reasoningEffort === null ? {} : { reasoningEffort }),
    });
    if (model === undefined) return { type: "chat-list", driver };
    return { type: "model", driver, model };
  }
  if (kind === "chat-completions") {
    rejectUnknownFields(body, CHAT_TEST_FIELDS);
    const baseUrl = readBaseUrl(body);
    const rawKey = body["apiKey"];
    const apiKey = rawKey === undefined || rawKey === null ? null : readApiKeyValue(rawKey);
    const model = readOptionalModel(body);
    const driver = new ChatCompletionsDriver({
      baseUrl,
      ...(apiKey === null ? {} : { apiKey }),
    });
    if (model === undefined) return { type: "chat-list", driver };
    return { type: "model", driver, model };
  }
  rejectUnknownFields(body, CLI_TEST_FIELDS);
  const model = readOptionalModel(body);
  checkCliAllowed(deps.manager);
  checkCliInstalled(kind);
  if (model === undefined) return { type: "cli-inspect", kind };
  return { type: "model", driver: newCliDriver(kind), model };
}

type NextOutcome =
  | { readonly kind: "value"; readonly value: IteratorResult<ProviderEvent> }
  | { readonly kind: "error"; readonly error: unknown }
  | { readonly kind: "aborted" };

function nextOrAbort(iterator: AsyncIterator<ProviderEvent>, signal: AbortSignal): Promise<NextOutcome> {
  if (signal.aborted) return Promise.resolve({ kind: "aborted" });
  return new Promise((resolve) => {
    const onAbort = (): void => {
      resolve({ kind: "aborted" });
    };
    signal.addEventListener("abort", onAbort, { once: true });
    iterator.next().then(
      (value) => {
        signal.removeEventListener("abort", onAbort);
        resolve({ kind: "value", value });
      },
      (error: unknown) => {
        signal.removeEventListener("abort", onAbort);
        resolve({ kind: "error", error });
      },
    );
  });
}

async function checkModel(driver: ProviderDriver, model: string, requestSignal: AbortSignal): Promise<TestResult> {
  const controller = new AbortController();
  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    controller.abort(new ProviderError("provider_timeout", PROVIDER_TIMEOUT_MESSAGE));
  }, MODEL_CHECK_TIMEOUT_MS);
  const onAbort = (): void => {
    controller.abort(requestSignal.reason);
  };
  if (requestSignal.aborted) controller.abort(requestSignal.reason);
  else requestSignal.addEventListener("abort", onAbort, { once: true });

  const request: ProviderRequest = {
    model,
    system: "",
    messages: [{ role: "user", text: MODEL_PROMPT }],
    tools: [SEND_MESSAGE_TOOL],
  };

  let iterator: AsyncIterator<ProviderEvent> | undefined;
  try {
    if (controller.signal.aborted) throw controller.signal.reason;
    iterator = driver.stream(request, controller.signal)[Symbol.asyncIterator]();
    let gotReply = false;
    while (true) {
      const next = await nextOrAbort(iterator, controller.signal);
      if (next.kind === "aborted") throw controller.signal.reason;
      if (next.kind === "error") throw next.error;
      if (next.value.done) break;
      const event = next.value.value;
      if (event.type === "text_delta" && /\S/.test(event.text)) {
        gotReply = true;
        break;
      }
      if (event.type === "tool_call_start") {
        gotReply = true;
        break;
      }
      if (event.type === "finish") break;
    }
    if (!gotReply) return failure("model_not_usable", MODEL_NOT_USABLE_MESSAGE);
    return {
      ok: true,
      keyVerified: true,
      reply: "received",
      models: [],
      suggestedModel: null,
      modelsTruncated: false,
    };
  } catch (error) {
    if (requestSignal.aborted) throw requestSignal.reason;
    if (timedOut) return failureFromError(new ProviderError("provider_timeout", PROVIDER_TIMEOUT_MESSAGE), "reply");
    if (error instanceof ProviderError) return failureFromError(error, "reply");
    throw error;
  } finally {
    if (iterator?.return !== undefined) {
      try {
        await iterator.return();
      } catch {
        // The stream is already closed or aborted.
      }
    }
    clearTimeout(timer);
    requestSignal.removeEventListener("abort", onAbort);
  }
}

async function executePlan(plan: CheckPlan, signal: AbortSignal, deps: ProviderSetupDeps): Promise<TestResult> {
  if (plan.type === "result") return plan.result;
  if (plan.type === "chat-list") {
    try {
      const list = await plan.driver.fetchModels(signal);
      return {
        ok: true,
        keyVerified: list.keyVerified,
        reply: "not_tested",
        models: list.models,
        suggestedModel: list.suggestedModel,
        modelsTruncated: list.truncated,
      };
    } catch (error) {
      if (signal.aborted) throw signal.reason;
      if (error instanceof ProviderError) return failureFromError(error, "models");
      throw error;
    }
  }
  if (plan.type === "cli-inspect") {
    const entry: DetectedProvider | null = await deps.detector.inspectCli(plan.kind, signal);
    if (signal.aborted) throw signal.reason;
    if (entry === null) throw invalidRequest("That command-line tool is not installed on the server.");
    if (entry.state === "needs_step") {
      return failure("provider_auth", entry.message ?? "The provider's command is not signed in.");
    }
    if (entry.state === "not_allowed") throw cliDisabled();
    return {
      ok: true,
      keyVerified: entry.state === "ready",
      reply: "not_tested",
      models: entry.models,
      suggestedModel: entry.suggestedModel,
      modelsTruncated: false,
    };
  }
  return checkModel(plan.driver, plan.model, signal);
}

export function detectedProvidersResponse(
  deps: Pick<ProviderSetupDeps, "db" | "registry" | "detector">,
  server?: Server<undefined>,
  request?: Request,
): Promise<Response> {
  if (server !== undefined && request !== undefined) server.timeout(request, 60);
  return deps.detector.detect().then((entries) => {
    const detected = entries.map((entry) => ({
      ...entry,
      providerId: providerIdFor(deps.db, deps.registry, entry),
    }));
    return Response.json({ detected });
  });
}

function providerIdFor(db: Database, registry: ProviderRegistry, entry: DetectedProvider): string | null {
  if (entry.id === "ollama") {
    for (const id of registry.ids()) {
      const driver = registry.get(id);
      if (driver?.preset === "ollama") return id;
    }
    return null;
  }
  const kind = entry.kind;
  let fallback: string | null = null;
  for (const id of registry.ids()) {
    const driver = registry.get(id);
    const info = driver?.describe?.();
    if (info?.kind !== kind) continue;
    if (fallback === null) fallback = id;
    if (registry.isConfig(id)) continue;
    const row = store.getProvider(db, id);
    if (row !== null && row.kind === kind && row.enabled) return id;
  }
  return fallback;
}

export async function testProvider(
  request: Request,
  deps: ProviderSetupDeps,
  server?: Server<undefined>,
): Promise<Response> {
  deps.manager.authorize(request);
  server?.timeout(request, 90);
  const body = expectObject(await readJsonBody(request));
  let plan: CheckPlan;
  if (hasField(body, "providerId") && body["providerId"] !== undefined) {
    plan = planForProvider(body, deps);
  } else if (body["kind"] !== undefined) {
    plan = planForKind(body, deps);
  } else {
    throw invalidRequest('Field "kind" is required.');
  }
  if (!deps.limiter.tryAcquire()) {
    throw new ApiError(429, "too_many_checks", "Too many checks are running. Try again in a moment.");
  }
  try {
    const result = await executePlan(plan, request.signal, deps);
    return Response.json(result);
  } catch (error) {
    if (request.signal.aborted) return new Response(null, { status: 499 });
    throw error;
  } finally {
    deps.limiter.release();
  }
}
