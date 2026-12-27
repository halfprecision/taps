import type { Database } from "bun:sqlite";
import { checkBaseUrl } from "../config/providers.ts";
import { resolveEffectiveWebConfig, type ConfiguredWebSearchProvider } from "../config/web.ts";
import {
  getStoredWebSettings,
  upsertWebSettings,
  type StoredWebSettings,
  type WebSettingsPatch,
} from "../store/web-settings.ts";
import type { WebService } from "../web/service.ts";
import { authorizeAdmin, authorizeToken } from "./admin-auth.ts";
import {
  expectObject,
  invalidRequest,
  readJsonBody,
  rejectUnknownFields,
} from "./validate.ts";

export interface WebRouteDeps {
  readonly db: Database;
  readonly web: WebService;
  readonly adminToken?: string | undefined;
  readonly readonly?: boolean | undefined;
}

const WEB_SETTINGS_FIELDS = [
  "provider",
  "braveApiKey",
  "tavilyApiKey",
  "searxngUrl",
  "clearBraveApiKey",
  "clearTavilyApiKey",
  "clearSearxngUrl",
] as const;

const WEB_PROVIDERS: readonly ConfiguredWebSearchProvider[] = [
  "auto",
  "duckduckgo",
  "brave",
  "tavily",
  "searxng",
];

function readWebProvider(raw: unknown): ConfiguredWebSearchProvider | null {
  if (raw === null) return null;
  const match = WEB_PROVIDERS.find((candidate) => candidate === raw);
  if (match === undefined) {
    throw invalidRequest(
      'Field "provider" must be auto, duckduckgo, brave, tavily, searxng or null.',
    );
  }
  return match;
}

function readClearFlag(body: Record<string, unknown>, field: string): boolean {
  const raw = body[field];
  if (raw === undefined) return false;
  if (typeof raw !== "boolean") throw invalidRequest(`Field "${field}" must be a boolean.`);
  return raw;
}

function readSecretValue(field: string, raw: string): string {
  const key = raw.trim();
  if (key.length < 1 || key.length > 2000) {
    throw invalidRequest(`Field "${field}" must be 1 to 2000 characters.`);
  }
  if (!/^[\x21-\x7e]+$/.test(key)) {
    throw invalidRequest(`Field "${field}" must contain only visible ASCII characters.`);
  }
  return key;
}

function readOptionalSecret(field: string, raw: unknown): string | null {
  if (raw === null) return null;
  if (typeof raw !== "string") throw invalidRequest(`Field "${field}" must be a string or null.`);
  return readSecretValue(field, raw);
}

function readOptionalSearxngUrl(raw: unknown): string | null {
  if (raw === null) return null;
  if (typeof raw !== "string") throw invalidRequest('Field "searxngUrl" must be a string or null.');
  const value = raw.trim();
  if (value.length < 1 || value.length > 2000) {
    throw invalidRequest('Field "searxngUrl" must be 1 to 2000 characters.');
  }
  const problem = checkBaseUrl(value);
  if (problem !== null) throw invalidRequest(`Field "searxngUrl" ${problem}`);
  return value.replace(/\/+$/, "");
}

function conflictClear(field: string, clearField: string): void {
  throw invalidRequest(`Field "${field}" and "${clearField}" cannot be sent together.`);
}

export function getWebSettings(request: Request, deps: WebRouteDeps): Response {
  authorizeToken(
    request,
    deps.adminToken,
    "This server needs an admin token to view web search settings.",
  );
  return Response.json(deps.web.publicConfig());
}

export async function updateWebSettings(request: Request, deps: WebRouteDeps): Promise<Response> {
  authorizeAdmin(request, {
    adminToken: deps.adminToken,
    readonly: deps.readonly === true,
    subject: "web",
  });
  const body = expectObject(await readJsonBody(request));
  rejectUnknownFields(body, WEB_SETTINGS_FIELDS);
  if (WEB_SETTINGS_FIELDS.every((field) => body[field] === undefined)) {
    throw invalidRequest("Provide at least one field to update.");
  }

  const clearBrave = readClearFlag(body, "clearBraveApiKey");
  const clearTavily = readClearFlag(body, "clearTavilyApiKey");
  const clearSearxng = readClearFlag(body, "clearSearxngUrl");
  const rawBrave = body["braveApiKey"];
  const rawTavily = body["tavilyApiKey"];
  const rawSearxng = body["searxngUrl"];
  if (clearBrave && rawBrave !== undefined && rawBrave !== null) {
    conflictClear("braveApiKey", "clearBraveApiKey");
  }
  if (clearTavily && rawTavily !== undefined && rawTavily !== null) {
    conflictClear("tavilyApiKey", "clearTavilyApiKey");
  }
  if (clearSearxng && rawSearxng !== undefined && rawSearxng !== null) {
    conflictClear("searxngUrl", "clearSearxngUrl");
  }

  const patch: {
    provider?: ConfiguredWebSearchProvider | null;
    braveApiKey?: string | null;
    tavilyApiKey?: string | null;
    searxngUrl?: string | null;
  } = {};
  if (body["provider"] !== undefined) patch.provider = readWebProvider(body["provider"]);
  if (clearBrave) patch.braveApiKey = null;
  else if (rawBrave !== undefined) patch.braveApiKey = readOptionalSecret("braveApiKey", rawBrave);
  if (clearTavily) patch.tavilyApiKey = null;
  else if (rawTavily !== undefined) patch.tavilyApiKey = readOptionalSecret("tavilyApiKey", rawTavily);
  if (clearSearxng) patch.searxngUrl = null;
  else if (rawSearxng !== undefined) patch.searxngUrl = readOptionalSearxngUrl(rawSearxng);

  const existing = getStoredWebSettings(deps.db);
  const candidate: StoredWebSettings = {
    provider: patch.provider === undefined ? (existing?.provider ?? null) : patch.provider,
    braveApiKey: patch.braveApiKey === undefined ? (existing?.braveApiKey ?? null) : patch.braveApiKey,
    tavilyApiKey: patch.tavilyApiKey === undefined ? (existing?.tavilyApiKey ?? null) : patch.tavilyApiKey,
    searxngUrl: patch.searxngUrl === undefined ? (existing?.searxngUrl ?? null) : patch.searxngUrl,
    updatedAt: existing?.updatedAt ?? "",
  };
  const effective = resolveEffectiveWebConfig(deps.web.baseConfig(), candidate).config;
  if (effective.searchProvider === "brave" && effective.braveApiKey === undefined) {
    throw invalidRequest("Brave Search requires an API key.");
  }
  if (effective.searchProvider === "tavily" && effective.tavilyApiKey === undefined) {
    throw invalidRequest("Tavily requires an API key.");
  }
  if (effective.searchProvider === "searxng" && effective.searxngUrl === undefined) {
    throw invalidRequest("SearXNG requires a URL.");
  }

  const settingsPatch: WebSettingsPatch = patch;
  upsertWebSettings(deps.db, settingsPatch);
  return Response.json(deps.web.publicConfig());
}
