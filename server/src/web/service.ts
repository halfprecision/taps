import {
  DEFAULT_WEB_CONFIG,
  DEFAULT_WEB_MAX_REDIRECTS,
  DEFAULT_WEB_MAX_RESPONSE_BYTES,
  toPublicWebConfig,
  type PublicWebConfig,
  type WebConfig,
} from "../config/web.ts";
import { extractWebContent } from "./extract.ts";
import { WebHttpError, webHttpFetch, type PinnedTransport, type WebHttpOptions, type WebHttpResponse } from "./http.ts";
import { executeWebSearch, type WebSearchResult } from "./search.ts";
import { SsrfError, type DnsLookupFn } from "./ssrf.ts";

export interface WebServiceOptions {
  readonly config?: WebConfig | undefined;
  readonly lookup?: DnsLookupFn | undefined;
  readonly transport?: PinnedTransport | undefined;
  readonly maxResponseBytes?: number | undefined;
  readonly maxRedirects?: number | undefined;
}

export interface WebFetchResult {
  readonly url: string;
  readonly finalUrl: string;
  readonly title: string | null;
  readonly contentType: string;
  readonly truncated: boolean;
  readonly truncationNote: string | null;
  readonly content: string;
}

const FETCH_HEADERS: Readonly<Record<string, string>> = {
  "User-Agent":
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  Accept: "text/html,application/xhtml+xml,application/json;q=0.9,text/plain;q=0.8,*/*;q=0.5",
  "Accept-Language": "en-US,en;q=0.9",
};

function scrubSecrets(message: string, config: WebConfig): string {
  let out = message;
  for (const secret of [config.braveApiKey, config.tavilyApiKey]) {
    if (secret !== undefined && secret !== "") out = out.split(secret).join("[redacted]");
  }
  return out;
}

function sanitizeError(error: unknown, config: WebConfig): Error {
  if (error instanceof SsrfError) {
    return new SsrfError(scrubSecrets(error.message, config));
  }
  if (error instanceof WebHttpError) {
    return new WebHttpError(scrubSecrets(error.message, config));
  }
  return new WebHttpError("The web request failed.");
}

export class WebService {
  readonly config: WebConfig;
  private readonly lookup: DnsLookupFn | undefined;
  private readonly transport: PinnedTransport | undefined;
  private readonly maxResponseBytes: number | undefined;
  private readonly maxRedirects: number | undefined;

  constructor(options: WebServiceOptions = {}) {
    this.config = options.config ?? DEFAULT_WEB_CONFIG;
    this.lookup = options.lookup;
    this.transport = options.transport;
    this.maxResponseBytes = options.maxResponseBytes;
    this.maxRedirects = options.maxRedirects;
  }

  publicConfig(): PublicWebConfig {
    return toPublicWebConfig(this.config);
  }

  private httpFetch(options: WebHttpOptions): Promise<WebHttpResponse> {
    return webHttpFetch({
      ...options,
      ...(options.lookup === undefined && this.lookup !== undefined ? { lookup: this.lookup } : {}),
      ...(options.transport === undefined && this.transport !== undefined ? { transport: this.transport } : {}),
      ...(options.maxBytes === undefined && this.maxResponseBytes !== undefined
        ? { maxBytes: this.maxResponseBytes }
        : {}),
      ...(options.maxRedirects === undefined &&
      this.maxRedirects !== undefined &&
      options.allowPrivateNetwork !== true
        ? { maxRedirects: this.maxRedirects }
        : {}),
    });
  }

  async search(query: string, count: number, signal: AbortSignal): Promise<WebSearchResult> {
    try {
      return await executeWebSearch(this.config, query, count, {
        signal,
        httpFetch: (options) => this.httpFetch(options),
      });
    } catch (error) {
      throw sanitizeError(error, this.config);
    }
  }

  async fetchPage(url: string, maxChars: number, signal: AbortSignal): Promise<WebFetchResult> {
    try {
      const response = await this.httpFetch({
        url,
        method: "GET",
        headers: FETCH_HEADERS,
        timeoutMs: this.config.timeoutSeconds * 1000,
        maxBytes: this.maxResponseBytes ?? DEFAULT_WEB_MAX_RESPONSE_BYTES,
        maxRedirects: this.maxRedirects ?? DEFAULT_WEB_MAX_REDIRECTS,
        allowPrivateNetwork: false,
        signal,
      });
      if (response.status < 200 || response.status >= 300) {
        throw new WebHttpError(`The page returned HTTP ${response.status}.`);
      }
      const extracted = extractWebContent({
        body: response.body,
        contentType: response.contentType,
        finalUrl: response.finalUrl,
        bodyTruncated: response.truncated,
        maxChars,
      });
      if (!extracted.ok) throw new WebHttpError(extracted.reason);
      return {
        url,
        finalUrl: response.finalUrl,
        title: extracted.value.title,
        contentType: response.contentType,
        truncated: extracted.value.truncated,
        truncationNote: extracted.value.truncationNote,
        content: extracted.value.content,
      };
    } catch (error) {
      throw sanitizeError(error, this.config);
    }
  }
}
