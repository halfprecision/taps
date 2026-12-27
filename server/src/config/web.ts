import type { StoredWebSettings } from "../store/web-settings.ts";
import { checkBaseUrl, ConfigError } from "./providers.ts";

export type WebSearchProviderName = "duckduckgo" | "brave" | "tavily" | "searxng";
export type ConfiguredWebSearchProvider = "auto" | WebSearchProviderName;

export type WebSecretSource = "saved" | "env" | "none";

export interface WebConfig {
  readonly searchProvider: ConfiguredWebSearchProvider;
  readonly braveApiKey?: string;
  readonly tavilyApiKey?: string;
  readonly searxngUrl?: string;
  readonly timeoutSeconds: number;
}

export interface WebConfigMetadata {
  readonly braveApiKeySource: WebSecretSource;
  readonly tavilyApiKeySource: WebSecretSource;
  readonly searxngUrlSource: WebSecretSource;
  readonly canManage: boolean;
  readonly requiresAdminToken: boolean;
}

export interface PublicWebConfig {
  readonly search: {
    readonly activeProvider: WebSearchProviderName;
    readonly configuredProvider: ConfiguredWebSearchProvider;
    readonly provider: ConfiguredWebSearchProvider;
    readonly providers: {
      readonly duckduckgo: { readonly configured: true; readonly requiresKey: false };
      readonly brave: { readonly configured: boolean; readonly requiresKey: true };
      readonly tavily: { readonly configured: boolean; readonly requiresKey: true };
      readonly searxng: { readonly configured: boolean; readonly requiresKey: false };
    };
    readonly timeoutSeconds: number;
    readonly hasBraveApiKey: boolean;
    readonly hasTavilyApiKey: boolean;
    readonly braveApiKeySource: WebSecretSource;
    readonly tavilyApiKeySource: WebSecretSource;
    readonly searxngUrl: string | null;
    readonly searxngUrlSource: WebSecretSource;
    readonly canManage: boolean;
    readonly requiresAdminToken: boolean;
  };
  readonly fetch: {
    readonly enabled: true;
    readonly timeoutSeconds: number;
    readonly maxResponseBytes: number;
    readonly maxRedirects: number;
  };
}

export const DEFAULT_WEB_TIMEOUT_SECONDS = 15;
export const DEFAULT_WEB_MAX_RESPONSE_BYTES = 2 * 1024 * 1024;
export const DEFAULT_WEB_MAX_REDIRECTS = 5;

const MIN_WEB_TIMEOUT_SECONDS = 1;
const MAX_WEB_TIMEOUT_SECONDS = 60;

const SEARCH_PROVIDERS: readonly ConfiguredWebSearchProvider[] = [
  "auto",
  "duckduckgo",
  "brave",
  "tavily",
  "searxng",
];

type Env = Readonly<Record<string, string | undefined>>;

export const DEFAULT_WEB_CONFIG: WebConfig = {
  searchProvider: "auto",
  timeoutSeconds: DEFAULT_WEB_TIMEOUT_SECONDS,
};

function readSearchProvider(raw: string | undefined): ConfiguredWebSearchProvider {
  const value = (raw ?? "").trim().toLowerCase();
  if (value === "") return "auto";
  const match = SEARCH_PROVIDERS.find((candidate) => candidate === value);
  if (match === undefined) {
    throw new ConfigError(
      "TAPS_WEB_SEARCH_PROVIDER must be one of auto, duckduckgo, brave, tavily or searxng.",
    );
  }
  return match;
}

function readTimeoutSeconds(raw: string | undefined): number {
  if (raw === undefined || raw.trim() === "") return DEFAULT_WEB_TIMEOUT_SECONDS;
  const value = raw.trim();
  if (!/^\d+$/.test(value)) {
    throw new ConfigError(
      `TAPS_WEB_TIMEOUT_SECONDS must be a whole number from ${MIN_WEB_TIMEOUT_SECONDS} to ${MAX_WEB_TIMEOUT_SECONDS}.`,
    );
  }
  const seconds = Number(value);
  if (seconds < MIN_WEB_TIMEOUT_SECONDS || seconds > MAX_WEB_TIMEOUT_SECONDS) {
    throw new ConfigError(
      `TAPS_WEB_TIMEOUT_SECONDS must be between ${MIN_WEB_TIMEOUT_SECONDS} and ${MAX_WEB_TIMEOUT_SECONDS}, got ${seconds}.`,
    );
  }
  return seconds;
}

/**
 * Reads built-in web tool settings. Error messages never echo API keys or
 * URLs. Empty strings count as unset.
 */
export function readWebConfig(env: Env): WebConfig {
  const searchProvider = readSearchProvider(env["TAPS_WEB_SEARCH_PROVIDER"]);
  const braveApiKeyRaw = (env["TAPS_BRAVE_SEARCH_API_KEY"] ?? "").trim();
  const tavilyApiKeyRaw = (env["TAPS_TAVILY_API_KEY"] ?? "").trim();
  const searxngUrlRaw = (env["TAPS_SEARXNG_URL"] ?? "").trim();

  let searxngUrl: string | undefined;
  if (searxngUrlRaw !== "") {
    const problem = checkBaseUrl(searxngUrlRaw);
    if (problem !== null) throw new ConfigError(`TAPS_SEARXNG_URL ${problem}`);
    searxngUrl = searxngUrlRaw.replace(/\/+$/, "");
  }
  const braveApiKey = braveApiKeyRaw === "" ? undefined : braveApiKeyRaw;
  const tavilyApiKey = tavilyApiKeyRaw === "" ? undefined : tavilyApiKeyRaw;
  const timeoutSeconds = readTimeoutSeconds(env["TAPS_WEB_TIMEOUT_SECONDS"]);

  if (searchProvider === "brave" && braveApiKey === undefined) {
    throw new ConfigError("TAPS_WEB_SEARCH_PROVIDER=brave requires TAPS_BRAVE_SEARCH_API_KEY to be set.");
  }
  if (searchProvider === "tavily" && tavilyApiKey === undefined) {
    throw new ConfigError("TAPS_WEB_SEARCH_PROVIDER=tavily requires TAPS_TAVILY_API_KEY to be set.");
  }
  if (searchProvider === "searxng" && searxngUrl === undefined) {
    throw new ConfigError("TAPS_WEB_SEARCH_PROVIDER=searxng requires TAPS_SEARXNG_URL to be set.");
  }

  return {
    searchProvider,
    ...(braveApiKey === undefined ? {} : { braveApiKey }),
    ...(tavilyApiKey === undefined ? {} : { tavilyApiKey }),
    ...(searxngUrl === undefined ? {} : { searxngUrl }),
    timeoutSeconds,
  };
}

export function resolveActiveSearchProvider(config: WebConfig): WebSearchProviderName {
  if (config.searchProvider !== "auto") return config.searchProvider;
  if (config.searxngUrl !== undefined) return "searxng";
  if (config.braveApiKey !== undefined) return "brave";
  if (config.tavilyApiKey !== undefined) return "tavily";
  return "duckduckgo";
}

function sourceFor(savedValue: string | null, baseValue: string | undefined): WebSecretSource {
  if (savedValue !== null) return "saved";
  return baseValue !== undefined ? "env" : "none";
}

export function resolveEffectiveWebConfig(
  base: WebConfig,
  stored: StoredWebSettings | null,
): {
  readonly config: WebConfig;
  readonly braveApiKeySource: WebSecretSource;
  readonly tavilyApiKeySource: WebSecretSource;
  readonly searxngUrlSource: WebSecretSource;
} {
  const savedBrave = stored?.braveApiKey ?? null;
  const savedTavily = stored?.tavilyApiKey ?? null;
  const savedSearxng = stored?.searxngUrl ?? null;
  const braveApiKey = savedBrave ?? base.braveApiKey;
  const tavilyApiKey = savedTavily ?? base.tavilyApiKey;
  const searxngUrl = savedSearxng ?? base.searxngUrl;
  return {
    config: {
      searchProvider: stored?.provider ?? base.searchProvider,
      ...(braveApiKey === undefined ? {} : { braveApiKey }),
      ...(tavilyApiKey === undefined ? {} : { tavilyApiKey }),
      ...(searxngUrl === undefined ? {} : { searxngUrl }),
      timeoutSeconds: base.timeoutSeconds,
    },
    braveApiKeySource: sourceFor(savedBrave, base.braveApiKey),
    tavilyApiKeySource: sourceFor(savedTavily, base.tavilyApiKey),
    searxngUrlSource: sourceFor(savedSearxng, base.searxngUrl),
  };
}

export function toPublicWebConfig(config: WebConfig, metadata?: WebConfigMetadata): PublicWebConfig {
  const resolved: WebConfigMetadata = metadata ?? {
    braveApiKeySource: config.braveApiKey !== undefined ? "env" : "none",
    tavilyApiKeySource: config.tavilyApiKey !== undefined ? "env" : "none",
    searxngUrlSource: config.searxngUrl !== undefined ? "env" : "none",
    canManage: false,
    requiresAdminToken: false,
  };
  return {
    search: {
      activeProvider: resolveActiveSearchProvider(config),
      configuredProvider: config.searchProvider,
      provider: config.searchProvider,
      providers: {
        duckduckgo: { configured: true, requiresKey: false },
        brave: { configured: config.braveApiKey !== undefined, requiresKey: true },
        tavily: { configured: config.tavilyApiKey !== undefined, requiresKey: true },
        searxng: { configured: config.searxngUrl !== undefined, requiresKey: false },
      },
      timeoutSeconds: config.timeoutSeconds,
      hasBraveApiKey: config.braveApiKey !== undefined,
      hasTavilyApiKey: config.tavilyApiKey !== undefined,
      braveApiKeySource: resolved.braveApiKeySource,
      tavilyApiKeySource: resolved.tavilyApiKeySource,
      searxngUrl: config.searxngUrl ?? null,
      searxngUrlSource: resolved.searxngUrlSource,
      canManage: resolved.canManage,
      requiresAdminToken: resolved.requiresAdminToken,
    },
    fetch: {
      enabled: true,
      timeoutSeconds: config.timeoutSeconds,
      maxResponseBytes: DEFAULT_WEB_MAX_RESPONSE_BYTES,
      maxRedirects: DEFAULT_WEB_MAX_REDIRECTS,
    },
  };
}
