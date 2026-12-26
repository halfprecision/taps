import { isRecord } from "../domain/blocks.ts";
import { ApiError } from "./errors.ts";

export const MAX_BODY_BYTES = 1024 * 1024;

export function invalidRequest(message: string): ApiError {
  return new ApiError(400, "invalid_request", message);
}

/**
 * Reads a request body up to `limit` bytes. The declared length is checked
 * first, then the stream is read chunk by chunk and stopped as soon as it passes
 * the limit. A read failure also counts as 413.
 */
export async function readBodyBytes(request: Request, limit: number, message: string): Promise<Uint8Array> {
  const declared = Number(request.headers.get("content-length") ?? "");
  if (Number.isFinite(declared) && declared > limit) {
    throw new ApiError(413, "payload_too_large", message);
  }
  if (request.body === null) return new Uint8Array(0);
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      const value = chunk.value;
      total += value.byteLength;
      if (total > limit) {
        try {
          await reader.cancel();
        } catch {
          // The body is already being discarded.
        }
        throw new ApiError(413, "payload_too_large", message);
      }
      chunks.push(value);
    }
  } catch (error) {
    if (error instanceof ApiError) throw error;
    throw new ApiError(413, "payload_too_large", message);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

/**
 * Reads and validates a JSON request body: application/json content type
 * (parameters allowed), at most 1 MiB, valid JSON. The size is checked against
 * the actual body as well, not only the declared length.
 */
export async function readJsonBody(request: Request): Promise<unknown> {
  const contentType = request.headers.get("content-type") ?? "";
  const mime = (contentType.split(";", 1)[0] ?? "").trim().toLowerCase();
  if (mime !== "application/json") {
    throw new ApiError(415, "unsupported_media_type", "Content-Type must be application/json.");
  }
  const bytes = await readBodyBytes(request, MAX_BODY_BYTES, "Request body is too large.");
  const text = new TextDecoder().decode(bytes);
  try {
    return JSON.parse(text);
  } catch {
    throw new ApiError(400, "invalid_json", "Request body is not valid JSON.");
  }
}

export function expectObject(value: unknown): Record<string, unknown> {
  if (!isRecord(value)) {
    throw invalidRequest("Request body must be a JSON object.");
  }
  return value;
}

export function rejectUnknownFields(body: Record<string, unknown>, allowed: readonly string[]): void {
  for (const key of Object.keys(body)) {
    if (!allowed.includes(key)) {
      throw invalidRequest(`Unknown field "${key}".`);
    }
  }
}

function checkLength(field: string, trimmed: string, min: number, max: number): string {
  if (trimmed.length < min || trimmed.length > max) {
    throw invalidRequest(`Field "${field}" must be ${min} to ${max} characters.`);
  }
  return trimmed;
}

/** Reads a required string field; the stored value is trimmed. */
export function readRequiredString(body: Record<string, unknown>, field: string, min: number, max: number): string {
  const raw = body[field];
  if (raw === undefined) {
    throw invalidRequest(`Field "${field}" is required.`);
  }
  if (typeof raw !== "string") {
    throw invalidRequest(`Field "${field}" must be a string.`);
  }
  return checkLength(field, raw.trim(), min, max);
}

/** Reads an optional string field; absent means undefined, the stored value is trimmed. */
export function readOptionalString(
  body: Record<string, unknown>,
  field: string,
  min: number,
  max: number,
): string | undefined {
  const raw = body[field];
  if (raw === undefined) return undefined;
  if (typeof raw !== "string") {
    throw invalidRequest(`Field "${field}" must be a string.`);
  }
  return checkLength(field, raw.trim(), min, max);
}

/** Reads the message text: 1 to 32000 characters after trimming, not blank, stored untrimmed. */
export function readMessageText(body: Record<string, unknown>): string {
  const raw = body["text"];
  if (typeof raw !== "string") {
    throw invalidRequest('Field "text" must be a string.');
  }
  const trimmed = raw.trim();
  if (trimmed.length < 1 || trimmed.length > 32_000 || !/\S/.test(raw)) {
    throw invalidRequest('Field "text" must be 1 to 32000 characters and must not be blank.');
  }
  return raw;
}

/** Reads a query parameter, with an empty value counting as absent. */
export function readQueryParam(search: URLSearchParams, name: string): string | undefined {
  const raw = search.get(name);
  return raw === null || raw === "" ? undefined : raw;
}

export function readLimit(search: URLSearchParams): number {
  const raw = search.get("limit");
  if (raw === null || raw === "") return 50;
  if (!/^\d+$/.test(raw)) {
    throw invalidRequest('Query parameter "limit" must be a whole number.');
  }
  const limit = Number(raw);
  if (limit < 1 || limit > 200) {
    throw invalidRequest('Query parameter "limit" must be between 1 and 200.');
  }
  return limit;
}

/** The exclusive seq to page before, or null for the newest page. */
export function readBefore(search: URLSearchParams): number | null {
  const raw = search.get("before");
  if (raw === null || raw === "") return null;
  if (!/^\d+$/.test(raw)) {
    throw invalidRequest('Query parameter "before" must be a whole number.');
  }
  const before = Number(raw);
  if (before < 1) {
    throw invalidRequest('Query parameter "before" must be a positive whole number.');
  }
  return before;
}
