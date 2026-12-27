import * as http from "node:http";
import * as https from "node:https";
import type { Readable, Transform } from "node:stream";
import * as zlib from "node:zlib";
import {
  hasControlOrWhitespace,
  isIpLiteral,
  resolveAndValidateHost,
  SsrfError,
  validatePublicUrl,
  type DnsLookupFn,
  type PublicUrlResult,
  type ValidatedHost,
} from "./ssrf.ts";

const DEFAULT_TIMEOUT_MS = 15_000;
const DEFAULT_MAX_BYTES = 2 * 1024 * 1024;
const DEFAULT_MAX_REDIRECTS = 5;

export class WebHttpError extends Error {
  override readonly name = "WebHttpError";
}

export interface PinnedHttpRequest {
  readonly url: URL;
  readonly method: "GET" | "POST";
  readonly headers: Readonly<Record<string, string>>;
  readonly body?: string | undefined;
  readonly pinned?: ValidatedHost | undefined;
  readonly timeoutMs: number;
  readonly maxBytes: number;
  readonly signal?: AbortSignal | undefined;
}

export interface PinnedHttpRawResponse {
  readonly status: number;
  readonly headers: Readonly<Record<string, string | readonly string[] | undefined>>;
  readonly body: Buffer;
  readonly truncated: boolean;
}

export type PinnedTransport = (req: PinnedHttpRequest) => Promise<PinnedHttpRawResponse>;

export interface WebHttpOptions {
  readonly url: string;
  readonly method?: "GET" | "POST" | undefined;
  readonly headers?: Readonly<Record<string, string>> | undefined;
  readonly body?: string | undefined;
  readonly timeoutMs?: number | undefined;
  readonly maxBytes?: number | undefined;
  readonly maxRedirects?: number | undefined;
  readonly signal?: AbortSignal | undefined;
  /** ONLY for owner-configured SearXNG. Forces maxRedirects to 0. Never set for web_fetch. */
  readonly allowPrivateNetwork?: boolean | undefined;
  readonly lookup?: DnsLookupFn | undefined;
  readonly transport?: PinnedTransport | undefined;
}

export interface WebHttpResponse {
  readonly status: number;
  readonly finalUrl: string;
  readonly contentType: string;
  readonly headers: Readonly<Record<string, string>>;
  readonly body: Buffer;
  readonly truncated: boolean;
}

function isAllLookupOptions(options: unknown): boolean {
  return (
    typeof options === "object" &&
    options !== null &&
    "all" in options &&
    (options as { readonly all?: unknown }).all === true
  );
}

function pinnedLookup(pinned: ValidatedHost): http.RequestOptions["lookup"] {
  const lookup = (_hostname: string, options: unknown, callback: unknown): void => {
    if (typeof options === "function") {
      (options as (error: null, address: string, family: number) => void)(null, pinned.address, pinned.family);
      return;
    }
    const cb = callback as (
      error: null,
      address: string | readonly { readonly address: string; readonly family: number }[],
      family?: number,
    ) => void;
    if (isAllLookupOptions(options)) {
      cb(null, [{ address: pinned.address, family: pinned.family }]);
    } else {
      cb(null, pinned.address, pinned.family);
    }
  };
  return lookup as unknown as http.RequestOptions["lookup"];
}

/** Real node:http/https transport. The connection always uses the pinned address when present. */
function realTransport(req: PinnedHttpRequest): Promise<PinnedHttpRawResponse> {
  const isHttps = req.url.protocol === "https:";
  return new Promise((resolve, reject) => {
    let settled = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let request: http.ClientRequest | null = null;
    let response: http.IncomingMessage | null = null;
    let decoder: Transform | null = null;
    let responseEnded = false;

    const removeAbortListener = (): void => {
      req.signal?.removeEventListener("abort", onAbort);
    };
    const clearTimer = (): void => {
      if (timer !== null) {
        clearTimeout(timer);
        timer = null;
      }
    };
    const destroyAll = (): void => {
      if (decoder !== null) {
        decoder.destroy();
        decoder = null;
      }
      if (response !== null) {
        response.destroy();
        response = null;
      }
      if (request !== null) {
        request.destroy();
        request = null;
      }
    };
    const settle = (value: PinnedHttpRawResponse): void => {
      if (settled) return;
      settled = true;
      clearTimer();
      removeAbortListener();
      resolve(value);
    };
    const fail = (error: unknown): void => {
      if (settled) return;
      settled = true;
      clearTimer();
      removeAbortListener();
      destroyAll();
      reject(error instanceof Error ? error : new WebHttpError("The request failed."));
    };
    const onAbort = (): void => {
      fail(new WebHttpError("The request was aborted."));
    };

    if (req.signal?.aborted) {
      reject(new WebHttpError("The request was aborted."));
      return;
    }
    if (req.timeoutMs > 0) {
      timer = setTimeout(() => {
        fail(new WebHttpError("The request timed out."));
      }, req.timeoutMs);
    }
    req.signal?.addEventListener("abort", onAbort, { once: true });

    const headers: Record<string, string> = {};
    for (const [name, value] of Object.entries(req.headers)) {
      if (name.toLowerCase() === "host") continue;
      headers[name] = value;
    }
    headers["Host"] = req.url.host;

    const options: https.RequestOptions = {
      protocol: req.url.protocol,
      hostname: req.url.hostname,
      port: req.url.port === "" ? (isHttps ? 443 : 80) : Number(req.url.port),
      path: `${req.url.pathname}${req.url.search}`,
      method: req.method,
      headers,
      agent: false,
      ...(req.pinned === undefined ? {} : { lookup: pinnedLookup(req.pinned) }),
      ...(isHttps
        ? {
            ...(isIpLiteral(req.url.hostname) ? {} : { servername: req.url.hostname }),
            rejectUnauthorized: true,
          }
        : {}),
    };

    try {
      request = isHttps ? https.request(options) : http.request(options);
      request.on("error", (error: unknown) => {
        fail(error);
      });
      request.on("response", (res: http.IncomingMessage) => {
        if (settled) {
          res.destroy();
          return;
        }
        response = res;
        const status = res.statusCode ?? 0;
        const rawHeaders: Record<string, string | readonly string[] | undefined> = {};
        for (const [name, value] of Object.entries(res.headers)) {
          rawHeaders[name] = value;
        }
        res.on("end", () => {
          responseEnded = true;
        });
        const encodingHeader = res.headers["content-encoding"];
        const encoding =
          (Array.isArray(encodingHeader) ? encodingHeader.join(",") : (encodingHeader ?? ""))
            .split(",")[0]
            ?.trim()
            .toLowerCase() ?? "";
        let source: Readable = res;
        if (encoding === "gzip" || encoding === "x-gzip") {
          decoder = zlib.createGunzip();
          res.pipe(decoder);
          source = decoder;
        } else if (encoding === "deflate") {
          decoder = zlib.createInflate();
          res.pipe(decoder);
          source = decoder;
        } else if (encoding === "br") {
          decoder = zlib.createBrotliDecompress();
          res.pipe(decoder);
          source = decoder;
        }
        const chunks: Buffer[] = [];
        let total = 0;
        let truncated = false;

        source.on("data", (chunk: unknown) => {
          if (settled) return;
          const buffer = Buffer.isBuffer(chunk)
            ? chunk
            : Buffer.from(chunk as Uint8Array);
          if (total + buffer.length > req.maxBytes) {
            const remaining = Math.max(0, req.maxBytes - total);
            if (remaining > 0) chunks.push(buffer.subarray(0, remaining));
            total += remaining;
            truncated = true;
            const body = Buffer.concat(chunks, total);
            settle({ status, headers: rawHeaders, body, truncated });
            destroyAll();
            return;
          }
          chunks.push(buffer);
          total += buffer.length;
        });
        source.on("end", () => {
          if (settled) return;
          settle({
            status,
            headers: rawHeaders,
            body: Buffer.concat(chunks, total),
            truncated,
          });
        });
        const onStreamError = (error: unknown): void => {
          fail(error);
        };
        source.on("error", onStreamError);
        res.on("error", onStreamError);
        res.on("aborted", () => {
          fail(new WebHttpError("The connection was closed before the response completed."));
        });
        res.on("close", () => {
          if (!responseEnded && !settled) {
            fail(new WebHttpError("The connection was closed before the response completed."));
          }
        });
      });
      if (req.body !== undefined && req.method !== "GET") request.write(req.body);
      request.end();
    } catch (error) {
      fail(error);
    }
  });
}

function validatePrivateUrl(rawUrl: string): PublicUrlResult {
  if (typeof rawUrl !== "string" || rawUrl.length === 0) {
    return { ok: false, reason: "URL must not be empty." };
  }
  if (rawUrl.length > 2048) return { ok: false, reason: "URL is too long." };
  if (hasControlOrWhitespace(rawUrl)) {
    return { ok: false, reason: "URL must not contain control characters or whitespace." };
  }
  let url: URL;
  try {
    url = new URL(rawUrl);
  } catch {
    return { ok: false, reason: "URL is not valid." };
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    return { ok: false, reason: "Only http and https URLs are allowed." };
  }
  if (url.username !== "" || url.password !== "") {
    return { ok: false, reason: "URLs with user info are not allowed." };
  }
  if (url.hostname === "") return { ok: false, reason: "URL must include a hostname." };
  return { ok: true, url };
}

function headerValue(
  headers: Readonly<Record<string, string | readonly string[] | undefined>>,
  name: string,
): string | undefined {
  const target = name.toLowerCase();
  for (const [key, value] of Object.entries(headers)) {
    if (key.toLowerCase() !== target) continue;
    if (typeof value === "string") return value;
    if (Array.isArray(value)) {
      const first = value[0];
      return typeof first === "string" ? first : undefined;
    }
    return undefined;
  }
  return undefined;
}

function stripHeaders(headers: Record<string, string>, names: ReadonlySet<string>): void {
  for (const key of Object.keys(headers)) {
    if (names.has(key.toLowerCase())) delete headers[key];
  }
}

type TransportRequest = Omit<PinnedHttpRequest, "timeoutMs" | "signal">;

async function awaitWithDeadline<T>(
  promise: Promise<T>,
  deadline: number,
  callerSignal: AbortSignal | undefined,
): Promise<T> {
  if (callerSignal?.aborted) {
    promise.catch(() => {});
    throw new WebHttpError("The request was aborted.");
  }
  const remaining = deadline - Date.now();
  if (remaining <= 0) {
    promise.catch(() => {});
    throw new WebHttpError("The request timed out.");
  }
  let timer: ReturnType<typeof setTimeout> | null = null;
  let onAbort: (() => void) | null = null;
  const timeoutPromise = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      reject(new WebHttpError("The request timed out."));
    }, remaining);
  });
  const abortPromise = new Promise<never>((_resolve, reject) => {
    if (callerSignal === undefined) return;
    onAbort = () => {
      reject(new WebHttpError("The request was aborted."));
    };
    callerSignal.addEventListener("abort", onAbort, { once: true });
  });
  try {
    return await Promise.race([promise, timeoutPromise, abortPromise]);
  } finally {
    if (timer !== null) clearTimeout(timer);
    if (callerSignal !== undefined && onAbort !== null) {
      callerSignal.removeEventListener("abort", onAbort);
    }
  }
}

async function callTransport(
  transport: PinnedTransport,
  request: TransportRequest,
  deadline: number,
  callerSignal: AbortSignal | undefined,
): Promise<PinnedHttpRawResponse> {
  if (callerSignal?.aborted) throw new WebHttpError("The request was aborted.");
  const remaining = deadline - Date.now();
  if (remaining <= 0) throw new WebHttpError("The request timed out.");
  const controller = new AbortController();
  let timedOut = false;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let onAbort: (() => void) | null = null;
  const abortPromise = new Promise<never>((_resolve, reject) => {
    onAbort = () => {
      controller.abort();
      reject(new WebHttpError("The request was aborted."));
    };
    if (callerSignal !== undefined) {
      if (callerSignal.aborted) {
        controller.abort();
        reject(new WebHttpError("The request was aborted."));
        return;
      }
      callerSignal.addEventListener("abort", onAbort, { once: true });
    }
  });
  const timeoutPromise = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      timedOut = true;
      controller.abort();
      reject(new WebHttpError("The request timed out."));
    }, remaining);
  });
  try {
    return await Promise.race([
      transport({ ...request, timeoutMs: remaining, signal: controller.signal }),
      abortPromise,
      timeoutPromise,
    ]);
  } catch (error) {
    controller.abort();
    if (timedOut) throw new WebHttpError("The request timed out.");
    if (callerSignal?.aborted) throw new WebHttpError("The request was aborted.");
    throw error;
  } finally {
    if (timer !== null) clearTimeout(timer);
    if (callerSignal !== undefined && onAbort !== null) {
      callerSignal.removeEventListener("abort", onAbort);
    }
  }
}

export async function webHttpFetch(options: WebHttpOptions): Promise<WebHttpResponse> {
  const timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const maxBytes = options.maxBytes ?? DEFAULT_MAX_BYTES;
  const allowPrivate = options.allowPrivateNetwork === true;
  const maxRedirects = allowPrivate ? 0 : (options.maxRedirects ?? DEFAULT_MAX_REDIRECTS);
  const signal = options.signal;
  const transport: PinnedTransport = options.transport ?? realTransport;
  const deadline = Date.now() + timeoutMs;
  let method: "GET" | "POST" = options.method ?? "GET";
  let body: string | undefined = options.body;
  const headers: Record<string, string> = { ...options.headers };
  let currentUrl = options.url;
  let hops = 0;

  for (;;) {
    if (signal?.aborted) throw new WebHttpError("The request was aborted.");
    if (Date.now() >= deadline) throw new WebHttpError("The request timed out.");
    let parsedUrl: URL;
    let pinned: ValidatedHost | undefined;
    if (allowPrivate) {
      const checked = validatePrivateUrl(currentUrl);
      if (!checked.ok) throw new WebHttpError(checked.reason);
      parsedUrl = checked.url;
    } else {
      const checked = validatePublicUrl(currentUrl);
      if (!checked.ok) throw new SsrfError(checked.reason);
      parsedUrl = checked.url;
      pinned = await awaitWithDeadline(
        resolveAndValidateHost(parsedUrl.hostname, options.lookup),
        deadline,
        signal,
      );
      if (signal?.aborted) throw new WebHttpError("The request was aborted.");
    }

    const raw = await callTransport(
      transport,
      {
        url: parsedUrl,
        method,
        headers,
        ...(body === undefined ? {} : { body }),
        ...(pinned === undefined ? {} : { pinned }),
        maxBytes,
      },
      deadline,
      signal,
    );
    if (signal?.aborted) throw new WebHttpError("The request was aborted.");

    const location = headerValue(raw.headers, "location");
    const isRedirect =
      raw.status === 301 ||
      raw.status === 302 ||
      raw.status === 303 ||
      raw.status === 307 ||
      raw.status === 308;
    if (isRedirect && location !== undefined && location.trim() !== "") {
      if (hops >= maxRedirects) throw new WebHttpError("Too many redirects.");
      hops += 1;
      let nextParsed: URL;
      try {
        nextParsed = new URL(location, parsedUrl);
      } catch {
        throw new WebHttpError("Invalid redirect URL.");
      }
      if (nextParsed.origin !== parsedUrl.origin) {
        stripHeaders(headers, new Set(["authorization", "cookie", "x-subscription-token"]));
      }
      if (raw.status === 303 || ((raw.status === 301 || raw.status === 302) && method === "POST")) {
        method = "GET";
        body = undefined;
        stripHeaders(headers, new Set(["content-length"]));
      }
      currentUrl = nextParsed.toString();
      continue;
    }

    const responseHeaders: Record<string, string> = {};
    for (const [key, value] of Object.entries(raw.headers)) {
      if (typeof value === "string") responseHeaders[key.toLowerCase()] = value;
      else if (Array.isArray(value)) responseHeaders[key.toLowerCase()] = value.join(", ");
    }
    const contentType = headerValue(raw.headers, "content-type") ?? "";
    return {
      status: raw.status,
      finalUrl: parsedUrl.toString(),
      contentType,
      headers: responseHeaders,
      body: raw.body,
      truncated: raw.truncated,
    };
  }
}
