export const DEFAULT_MEMORY_PATH = "notes";
export const MAX_PATH_LENGTH = 200;
export const MAX_PATH_SEGMENTS = 8;
export const MAX_TITLE_LENGTH = 200;
export const MAX_BODY_LENGTH = 4000;
export const MAX_QUERY_LENGTH = 500;
export const MAX_SOURCE_QUOTE_LENGTH = 400;

export const MEMORY_STATUSES = ["active", "archived"] as const;
export type MemoryStatus = (typeof MEMORY_STATUSES)[number];

export const MEMORY_CONFIDENCES = ["confirmed", "inferred"] as const;
export type MemoryConfidence = (typeof MEMORY_CONFIDENCES)[number];

export const MEMORY_ORIGINS = ["user", "tool", "auto", "import"] as const;
export type MemoryOrigin = (typeof MEMORY_ORIGINS)[number];

export const MEMORY_ARCHIVE_REASONS = [
  "manual",
  "expired",
  "duplicate",
  "superseded",
  "obsolete",
  "contradicted",
  "stale",
] as const;
export type MemoryArchiveReason = (typeof MEMORY_ARCHIVE_REASONS)[number];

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

export function parseMemoryStatus(value: unknown, field = "status"): ParseResult<MemoryStatus> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  const trimmed = value.trim();
  if (!(MEMORY_STATUSES as readonly string[]).includes(trimmed)) {
    return { ok: false, reason: `Field "${field}" must be one of ${MEMORY_STATUSES.join(", ")}.` };
  }
  return { ok: true, value: trimmed as MemoryStatus };
}

export function parseMemoryConfidence(value: unknown, field = "confidence"): ParseResult<MemoryConfidence> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  const trimmed = value.trim();
  if (!(MEMORY_CONFIDENCES as readonly string[]).includes(trimmed)) {
    return { ok: false, reason: `Field "${field}" must be one of ${MEMORY_CONFIDENCES.join(", ")}.` };
  }
  return { ok: true, value: trimmed as MemoryConfidence };
}

const DATE_ONLY_PATTERN = /^(\d{4})-(\d{2})-(\d{2})$/;
const ISO_DATETIME_PATTERN =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/;

function isRealCalendarDate(year: number, month: number, day: number): boolean {
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  const date = new Date(Date.UTC(year, month - 1, day));
  return (
    date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day
  );
}

function parseIsoDateParts(value: string): boolean {
  const match = DATE_ONLY_PATTERN.exec(value.slice(0, 10));
  if (match === null) return false;
  return isRealCalendarDate(Number(match[1]), Number(match[2]), Number(match[3]));
}

export function parseMemoryExpiresAt(value: unknown, field = "expiresAt"): ParseResult<string | null> {
  if (value === null) return { ok: true, value: null };
  if (typeof value !== "string") {
    return { ok: false, reason: `Field "${field}" must be a date string or null.` };
  }
  const trimmed = value.trim();
  const dateOnly = DATE_ONLY_PATTERN.exec(trimmed);
  if (dateOnly !== null) {
    if (!isRealCalendarDate(Number(dateOnly[1]), Number(dateOnly[2]), Number(dateOnly[3]))) {
      return { ok: false, reason: `Field "${field}" must be a real calendar date.` };
    }
    return { ok: true, value: `${trimmed}T23:59:59.999Z` };
  }
  if (!ISO_DATETIME_PATTERN.test(trimmed) || !parseIsoDateParts(trimmed)) {
    return { ok: false, reason: `Field "${field}" must be a YYYY-MM-DD date or an ISO 8601 datetime.` };
  }
  const parsed = Date.parse(trimmed);
  if (!Number.isFinite(parsed)) {
    return { ok: false, reason: `Field "${field}" must be a valid date and time.` };
  }
  return { ok: true, value: new Date(parsed).toISOString() };
}

const DISALLOWED_QUOTE_CHAR = /[^\P{Cc}\t\n]/u;

export function parseSourceQuote(value: unknown, field = "sourceQuote"): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  const trimmed = value.trim().toWellFormed();
  if (trimmed.length === 0 || trimmed.length > MAX_SOURCE_QUOTE_LENGTH) {
    return { ok: false, reason: `Field "${field}" must be 1 to ${MAX_SOURCE_QUOTE_LENGTH} characters.` };
  }
  if (DISALLOWED_QUOTE_CHAR.test(trimmed)) {
    return { ok: false, reason: `Field "${field}" must not contain control characters.` };
  }
  return { ok: true, value: trimmed };
}
