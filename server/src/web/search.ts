import type { WebConfig, WebSearchProviderName } from "../config/web.ts";
import { resolveActiveSearchProvider } from "../config/web.ts";
import { isRecord } from "../domain/blocks.ts";
import { decodeHtmlEntities } from "./extract.ts";
import { WebHttpError, type WebHttpOptions, type WebHttpResponse } from "./http.ts";
import { SsrfError } from "./ssrf.ts";

export const DEFAULT_SEARCH_COUNT = 5;
export const MAX_SEARCH_COUNT = 10;

export interface WebSearchResultItem {
  readonly title: string;
  readonly url: string;
  readonly snippet: string;
}

export interface WebSearchResult {
  readonly provider: WebSearchProviderName;
  readonly query: string;
  readonly results: readonly WebSearchResultItem[];
}

export type WebSearchParseResult =
  | { readonly ok: true; readonly results: WebSearchResultItem[] }
  | { readonly ok: false; readonly reason: string };

export type WebSearchHttpFetch = (options: WebHttpOptions) => Promise<WebHttpResponse>;

export interface WebSearchDeps {
  readonly httpFetch: WebSearchHttpFetch;
  readonly signal: AbortSignal;
}

const DUCKDUCKGO_CHALLENGE_REASON =
  "DuckDuckGo returned a rate-limit or bot challenge page. Try again shortly or configure Brave, Tavily, or SearXNG.";

const BROWSER_USER_AGENT =
  "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

function normalizeText(value: string, maxLength: number): string {
  const normalized = value.replace(/\s+/g, " ").trim();
  if (normalized.length <= maxLength) return normalized;
  let end = maxLength;
  const last = normalized.charCodeAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end -= 1;
  return normalized.slice(0, end);
}

function cleanHtmlText(value: string, maxLength: number): string {
  return normalizeText(decodeHtmlEntities(value.replace(/<[^>]*>/g, " ")), maxLength);
}

function normalizeResultUrl(raw: string): string | null {
  const trimmed = raw.trim();
  if (trimmed === "") return null;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return null;
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") return null;
  return url.toString();
}

function readAttribute(attributes: string, name: string): string | null {
  const pattern = new RegExp(
    `(?:^|\\s)${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s"'>]+))`,
    "i",
  );
  const match = pattern.exec(attributes);
  if (match === null) return null;
  return match[1] ?? match[2] ?? match[3] ?? null;
}

function classTokens(attributes: string): readonly string[] {
  const raw = readAttribute(attributes, "class");
  if (raw === null) return [];
  return decodeHtmlEntities(raw)
    .split(/\s+/)
    .filter((token) => token !== "");
}

function isDuckDuckGoHost(hostname: string): boolean {
  const host = hostname.toLowerCase();
  return host === "duckduckgo.com" || host.endsWith(".duckduckgo.com");
}

function isDuckDuckGoAdUrl(url: URL): boolean {
  return isDuckDuckGoHost(url.hostname) && url.pathname.startsWith("/y.js");
}

function unwrapDuckDuckGoUrl(rawHref: string): string | null {
  const href = decodeHtmlEntities(rawHref).trim();
  if (href === "") return null;
  let parsed: URL;
  try {
    parsed = new URL(href, "https://duckduckgo.com");
  } catch {
    return null;
  }
  if (isDuckDuckGoHost(parsed.hostname) && parsed.pathname.startsWith("/l")) {
    const target = parsed.searchParams.get("uddg");
    if (target !== null && target !== "") {
      let targetUrl: URL;
      try {
        targetUrl = new URL(target, "https://duckduckgo.com");
      } catch {
        return null;
      }
      if (targetUrl.protocol !== "http:" && targetUrl.protocol !== "https:") return null;
      if (isDuckDuckGoAdUrl(targetUrl)) return null;
      return targetUrl.toString();
    }
  }
  if (isDuckDuckGoAdUrl(parsed)) return null;
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;
  return parsed.toString();
}

interface RawAnchor {
  readonly start: number;
  readonly end: number;
  readonly href: string;
  readonly inner: string;
}

interface RawSnippet {
  readonly start: number;
  readonly html: string;
}

export function parseDuckDuckGoHtml(html: string, limit: number): WebSearchParseResult {
  const lower = html.toLowerCase();
  if (
    lower.includes("anomaly-modal") ||
    lower.includes("bots use duckduckgo") ||
    lower.includes("cc=botnet") ||
    lower.includes("captcha")
  ) {
    return { ok: false, reason: DUCKDUCKGO_CHALLENGE_REASON };
  }

  const cap = Number.isFinite(limit) ? Math.max(0, Math.floor(limit)) : DEFAULT_SEARCH_COUNT;
  if (cap === 0) return { ok: true, results: [] };

  const anchors: RawAnchor[] = [];
  const anchorPattern = /<a\b([^>]*)>([\s\S]*?)<\/a\s*>/gi;
  let match: RegExpExecArray | null;
  while ((match = anchorPattern.exec(html)) !== null) {
    const attributes = match[1] ?? "";
    const classes = classTokens(attributes);
    if (!classes.includes("result__a") && !classes.includes("result-link")) continue;
    const href = readAttribute(attributes, "href");
    if (href === null) continue;
    anchors.push({
      start: match.index,
      end: anchorPattern.lastIndex,
      href,
      inner: match[2] ?? "",
    });
  }

  const snippets: RawSnippet[] = [];
  const snippetOpenPattern = /<([a-z][a-z0-9-]*)\b([^>]*)>/gi;
  while ((match = snippetOpenPattern.exec(html)) !== null) {
    const attributes = match[2] ?? "";
    const classes = classTokens(attributes);
    if (!classes.includes("result__snippet") && !classes.includes("result-snippet")) continue;
    const tag = (match[1] ?? "").toLowerCase();
    const contentStart = snippetOpenPattern.lastIndex;
    const rest = html.slice(contentStart);
    const closeMatch = new RegExp(`</${tag}\\s*>`, "i").exec(rest);
    if (closeMatch === null) continue;
    snippets.push({ start: match.index, html: rest.slice(0, closeMatch.index) });
    snippetOpenPattern.lastIndex = contentStart + closeMatch.index + closeMatch[0].length;
  }
  snippets.sort((a, b) => a.start - b.start);

  const results: WebSearchResultItem[] = [];
  let snippetIndex = 0;
  for (let i = 0; i < anchors.length && results.length < cap; i += 1) {
    const anchor = anchors[i];
    if (anchor === undefined) continue;
    const url = unwrapDuckDuckGoUrl(anchor.href);
    if (url === null) continue;
    const nextAnchorStart = anchors[i + 1]?.start ?? Number.POSITIVE_INFINITY;
    while (snippetIndex < snippets.length && (snippets[snippetIndex]?.start ?? 0) < anchor.end) {
      snippetIndex += 1;
    }
    const snippetCandidate = snippets[snippetIndex];
    let snippetHtml = "";
    if (snippetCandidate !== undefined && snippetCandidate.start < nextAnchorStart) {
      snippetHtml = snippetCandidate.html;
      snippetIndex += 1;
    }
    const title = cleanHtmlText(anchor.inner, 300) || normalizeText(url, 300);
    const snippet = cleanHtmlText(snippetHtml, 500);
    results.push({ title, url, snippet });
  }
  return { ok: true, results };
}

function parseJsonResults(
  raw: string,
  limit: number,
  providerLabel: string,
  listFromRoot: (root: Record<string, unknown>) => unknown,
  toItem: (entry: Record<string, unknown>) => { readonly title: string; readonly url: string; readonly snippet: string } | null,
): WebSearchParseResult {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, reason: `${providerLabel} returned invalid JSON.` };
  }
  if (!isRecord(parsed)) {
    return { ok: false, reason: `${providerLabel} returned an invalid response.` };
  }
  const list = listFromRoot(parsed);
  if (!Array.isArray(list)) {
    return { ok: false, reason: `${providerLabel} returned an invalid response.` };
  }
  const cap = Number.isFinite(limit) ? Math.max(0, Math.floor(limit)) : DEFAULT_SEARCH_COUNT;
  const results: WebSearchResultItem[] = [];
  for (const entry of list) {
    if (results.length >= cap) break;
    if (!isRecord(entry)) continue;
    const item = toItem(entry);
    if (item === null) continue;
    results.push(item);
  }
  return { ok: true, results };
}

function stringField(entry: Record<string, unknown>, keys: readonly string[]): string {
  for (const key of keys) {
    const value = entry[key];
    if (typeof value === "string" && value.trim() !== "") return value;
  }
  return "";
}

function makeItem(
  titleRaw: string,
  urlRaw: string,
  snippetRaw: string,
): WebSearchResultItem | null {
  const url = normalizeResultUrl(urlRaw);
  if (url === null) return null;
  const title = cleanHtmlText(titleRaw, 300) || normalizeText(url, 300);
  const snippet = cleanHtmlText(snippetRaw, 500);
  return { title, url, snippet };
}

export function parseBraveSearchJson(raw: string, limit: number): WebSearchParseResult {
  return parseJsonResults(
    raw,
    limit,
    "Brave Search",
    (root) => {
      const web = root["web"];
      return isRecord(web) ? web["results"] : undefined;
    },
    (entry) =>
      makeItem(
        stringField(entry, ["title"]),
        stringField(entry, ["url"]),
        stringField(entry, ["description", "snippet"]),
      ),
  );
}

export function parseTavilySearchJson(raw: string, limit: number): WebSearchParseResult {
  return parseJsonResults(
    raw,
    limit,
    "Tavily",
    (root) => root["results"],
    (entry) =>
      makeItem(
        stringField(entry, ["title"]),
        stringField(entry, ["url"]),
        stringField(entry, ["content", "snippet"]),
      ),
  );
}

export function parseSearxngSearchJson(raw: string, limit: number): WebSearchParseResult {
  return parseJsonResults(
    raw,
    limit,
    "SearXNG",
    (root) => root["results"],
    (entry) =>
      makeItem(
        stringField(entry, ["title"]),
        stringField(entry, ["url"]),
        stringField(entry, ["content", "snippet"]),
      ),
  );
}

function scrubSecrets(message: string, config: WebConfig): string {
  let out = message;
  for (const secret of [config.braveApiKey, config.tavilyApiKey]) {
    if (secret !== undefined && secret !== "") out = out.split(secret).join("[redacted]");
  }
  return out;
}

function sanitizedSearchError(error: unknown, config: WebConfig): Error {
  if (error instanceof SsrfError) return error;
  if (error instanceof WebHttpError) return new WebHttpError(scrubSecrets(error.message, config));
  return new WebHttpError("The web search failed.");
}

async function runDuckDuckGo(
  query: string,
  limit: number,
  timeoutMs: number,
  deps: WebSearchDeps,
): Promise<WebSearchResultItem[]> {
  const response = await deps.httpFetch({
    url: `https://html.duckduckgo.com/html/?q=${encodeURIComponent(query)}`,
    method: "GET",
    headers: {
      "User-Agent": BROWSER_USER_AGENT,
      Accept: "text/html",
      "Accept-Language": "en-US,en;q=0.9",
    },
    timeoutMs,
    signal: deps.signal,
  });
  if (response.status === 403 || response.status === 429 || response.status === 202) {
    throw new WebHttpError(DUCKDUCKGO_CHALLENGE_REASON);
  }
  if (response.status < 200 || response.status >= 300) {
    throw new WebHttpError(`DuckDuckGo search failed with HTTP ${response.status}.`);
  }
  const parsed = parseDuckDuckGoHtml(response.body.toString("utf8"), limit);
  if (!parsed.ok) throw new WebHttpError(parsed.reason);
  return parsed.results;
}

async function runBrave(
  config: WebConfig,
  query: string,
  limit: number,
  timeoutMs: number,
  deps: WebSearchDeps,
): Promise<WebSearchResultItem[]> {
  const key = config.braveApiKey;
  if (key === undefined) throw new WebHttpError("Brave Search is not configured.");
  const response = await deps.httpFetch({
    url: `https://api.search.brave.com/res/v1/web/search?q=${encodeURIComponent(query)}&count=${limit}`,
    method: "GET",
    headers: {
      "X-Subscription-Token": key,
      Accept: "application/json",
    },
    timeoutMs,
    signal: deps.signal,
  });
  if (response.status === 401 || response.status === 403) {
    throw new WebHttpError("Brave Search rejected the API key.");
  }
  if (response.status === 429) {
    throw new WebHttpError("Brave Search rate limit reached. Try again shortly.");
  }
  if (response.status < 200 || response.status >= 300) {
    throw new WebHttpError(`Brave Search failed with HTTP ${response.status}.`);
  }
  const parsed = parseBraveSearchJson(response.body.toString("utf8"), limit);
  if (!parsed.ok) throw new WebHttpError(parsed.reason);
  return parsed.results;
}

async function runTavily(
  config: WebConfig,
  query: string,
  limit: number,
  timeoutMs: number,
  deps: WebSearchDeps,
): Promise<WebSearchResultItem[]> {
  const key = config.tavilyApiKey;
  if (key === undefined) throw new WebHttpError("Tavily is not configured.");
  const response = await deps.httpFetch({
    url: "https://api.tavily.com/search",
    method: "POST",
    headers: {
      Authorization: `Bearer ${key}`,
      "Content-Type": "application/json",
      Accept: "application/json",
    },
    body: JSON.stringify({ query, max_results: limit, search_depth: "basic" }),
    timeoutMs,
    signal: deps.signal,
  });
  if (response.status === 401 || response.status === 403) {
    throw new WebHttpError("Tavily rejected the API key.");
  }
  if (response.status === 429) {
    throw new WebHttpError("Tavily rate limit reached. Try again shortly.");
  }
  if (response.status < 200 || response.status >= 300) {
    throw new WebHttpError(`Tavily search failed with HTTP ${response.status}.`);
  }
  const parsed = parseTavilySearchJson(response.body.toString("utf8"), limit);
  if (!parsed.ok) throw new WebHttpError(parsed.reason);
  return parsed.results;
}

async function runSearxng(
  config: WebConfig,
  query: string,
  limit: number,
  timeoutMs: number,
  deps: WebSearchDeps,
): Promise<WebSearchResultItem[]> {
  const base = config.searxngUrl?.replace(/\/+$/, "");
  if (base === undefined || base === "") throw new WebHttpError("SearXNG is not configured.");
  const response = await deps.httpFetch({
    url: `${base}/search?q=${encodeURIComponent(query)}&format=json`,
    method: "GET",
    headers: { Accept: "application/json" },
    timeoutMs,
    signal: deps.signal,
    allowPrivateNetwork: true,
    maxRedirects: 0,
  });
  if (response.status === 429) {
    throw new WebHttpError("SearXNG rate limit reached. Try again shortly.");
  }
  if (response.status < 200 || response.status >= 300) {
    throw new WebHttpError(`SearXNG search failed with HTTP ${response.status}.`);
  }
  const parsed = parseSearxngSearchJson(response.body.toString("utf8"), limit);
  if (!parsed.ok) throw new WebHttpError(parsed.reason);
  return parsed.results;
}

export async function executeWebSearch(
  config: WebConfig,
  query: string,
  count: number,
  deps: WebSearchDeps,
): Promise<WebSearchResult> {
  const provider = resolveActiveSearchProvider(config);
  const cleanQuery = query.trim();
  const limit = Number.isFinite(count)
    ? Math.min(MAX_SEARCH_COUNT, Math.max(1, Math.floor(count)))
    : DEFAULT_SEARCH_COUNT;
  const timeoutMs = config.timeoutSeconds * 1000;
  try {
    let results: WebSearchResultItem[];
    switch (provider) {
      case "duckduckgo":
        results = await runDuckDuckGo(cleanQuery, limit, timeoutMs, deps);
        break;
      case "brave":
        results = await runBrave(config, cleanQuery, limit, timeoutMs, deps);
        break;
      case "tavily":
        results = await runTavily(config, cleanQuery, limit, timeoutMs, deps);
        break;
      case "searxng":
        results = await runSearxng(config, cleanQuery, limit, timeoutMs, deps);
        break;
    }
    return { provider, query: cleanQuery, results };
  } catch (error) {
    throw sanitizedSearchError(error, config);
  }
}
