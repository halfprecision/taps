export const DEFAULT_MEMORY_PATH = "notes";
export const MAX_PATH_LENGTH = 200;
export const MAX_PATH_SEGMENTS = 8;
export const MAX_TITLE_LENGTH = 200;
export const MAX_BODY_LENGTH = 4000;
export const MAX_QUERY_LENGTH = 500;

export type ParseResult<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly reason: string };

export type MemoryPathFilter =
  | { readonly kind: "exact"; readonly path: string }
  | { readonly kind: "below"; readonly prefix: string };

const SEGMENT_PATTERN = /^[a-z0-9][a-z0-9_-]{0,63}$/;

export function parseMemoryPath(value: unknown): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: 'Field "path" must be a string.' };
  if (value.length === 0) {
    return { ok: false, reason: 'Field "path" must have 1 to 8 segments joined by "/".' };
  }
  if (value.length > MAX_PATH_LENGTH) {
    return { ok: false, reason: `Field "path" must be at most ${MAX_PATH_LENGTH} characters.` };
  }
  if (value.startsWith("/") || value.endsWith("/") || value.includes("//")) {
    return { ok: false, reason: 'Field "path" must not have a leading, trailing or double slash.' };
  }
  const segments = value.split("/");
  if (segments.length > MAX_PATH_SEGMENTS) {
    return { ok: false, reason: `Field "path" must have at most ${MAX_PATH_SEGMENTS} segments.` };
  }
  for (const segment of segments) {
    if (!SEGMENT_PATTERN.test(segment)) {
      return {
        ok: false,
        reason:
          'Field "path" segments must be 1 to 64 lowercase letters, digits, "_" or "-", starting with a letter or digit.',
      };
    }
  }
  return { ok: true, value };
}

export function parseMemoryPathFilter(value: unknown): ParseResult<MemoryPathFilter> {
  if (typeof value !== "string") return { ok: false, reason: 'Field "path" must be a string.' };
  if (value.endsWith("/")) {
    const parsed = parseMemoryPath(value.slice(0, -1));
    if (!parsed.ok) return parsed;
    return { ok: true, value: { kind: "below", prefix: parsed.value } };
  }
  const parsed = parseMemoryPath(value);
  if (!parsed.ok) return parsed;
  return { ok: true, value: { kind: "exact", path: parsed.value } };
}

function parseTrimmedString(
  value: unknown,
  field: string,
  max: number,
): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  const normalized = value.trim().toWellFormed();
  if (normalized.length === 0 || normalized.length > max) {
    return { ok: false, reason: `Field "${field}" must be 1 to ${max} characters after trimming.` };
  }
  return { ok: true, value: normalized };
}

export function parseMemoryTitle(value: unknown): ParseResult<string> {
  return parseTrimmedString(value, "title", MAX_TITLE_LENGTH);
}

export function parseMemoryBody(value: unknown): ParseResult<string> {
  return parseTrimmedString(value, "body", MAX_BODY_LENGTH);
}

export function parseMemoryQuery(value: unknown, field = "query"): ParseResult<string> {
  return parseTrimmedString(value, field, MAX_QUERY_LENGTH);
}
