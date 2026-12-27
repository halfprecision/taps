export const DEFAULT_FETCH_MAX_CHARS = 20_000;
export const MIN_FETCH_MAX_CHARS = 500;
export const MAX_FETCH_MAX_CHARS = 40_000;

export interface ExtractedPage {
  readonly title: string | null;
  readonly content: string;
  readonly truncated: boolean;
  readonly truncationNote: string | null;
}

const NAMED_ENTITIES: Readonly<Record<string, string>> = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  nbsp: "\u00a0",
  mdash: "\u2014",
  ndash: "\u2013",
  hellip: "\u2026",
  copy: "\u00a9",
  reg: "\u00ae",
  trade: "\u2122",
};

function numericCodePoint(raw: string): string {
  const hex = raw[0] === "x" || raw[0] === "X";
  const value = Number.parseInt(hex ? raw.slice(1) : raw, hex ? 16 : 10);
  if (!Number.isFinite(value)) return "\uFFFD";
  if (value <= 0) return "\uFFFD";
  let code = value;
  if (code > 0x10ffff) code = 0x10ffff;
  if (code >= 0xd800 && code <= 0xdfff) return "\uFFFD";
  return String.fromCodePoint(code);
}

/** Decodes the common named HTML entities and numeric decimal/hex references. */
export function decodeHtmlEntities(text: string): string {
  return text.replace(
    /&(?:#([xX][0-9a-fA-F]+|[0-9]+)|([a-zA-Z][a-zA-Z0-9]+));/g,
    (match, numeric: string | undefined, named: string | undefined) => {
      if (numeric !== undefined) return numericCodePoint(numeric);
      if (named !== undefined) {
        const decoded = NAMED_ENTITIES[named.toLowerCase()];
        return decoded ?? match;
      }
      return match;
    },
  );
}

function decodeUtf8(body: Buffer): string {
  const text = body.toString("utf8");
  return text.startsWith("\uFEFF") ? text.slice(1) : text;
}

function normalizeWhitespace(value: string): string {
  return value.replace(/\s+/g, " ").trim();
}

function stripTags(value: string): string {
  return value.replace(/<[^>]*>/g, "");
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

const STRIPPED_BLOCK_TAGS = [
  "script",
  "style",
  "noscript",
  "template",
  "svg",
  "canvas",
  "iframe",
  "head",
  "nav",
  "header",
  "footer",
  "aside",
] as const;

function looksLikeHtml(text: string): boolean {
  const withoutLeading = text.replace(/^\s*(?:<!--[\s\S]*?-->\s*)*/, "");
  return /^<(!doctype\s+html|[a-z][a-z0-9-]*(?:\s|>|\/))/i.test(withoutLeading);
}

function extractHtml(html: string, finalUrl: string): { readonly title: string | null; readonly content: string } {
  let text = html.replace(/\r\n?/g, "\n");
  text = text.replace(/<!--[\s\S]*?-->/g, "");

  let title: string | null = null;
  const titleMatch = /<title\b[^>]*>([\s\S]*?)<\/title\s*>/i.exec(text);
  if (titleMatch !== null) {
    const rawTitle = titleMatch[1] ?? "";
    const cleaned = normalizeWhitespace(decodeHtmlEntities(stripTags(rawTitle)));
    if (cleaned !== "") title = cleaned;
  }

  for (const tag of STRIPPED_BLOCK_TAGS) {
    const paired = new RegExp(`<${tag}\\b[^>]*>[\\s\\S]*?<\\/${tag}\\s*>`, "gi");
    text = text.replace(paired, "\n");
    const selfClosing = new RegExp(`<${tag}\\b[^>]*\\/>`, "gi");
    text = text.replace(selfClosing, "\n");
  }

  const placeholders: string[] = [];
  const addPlaceholder = (value: string): string => {
    const token = `\uE000${placeholders.length}\uE001`;
    placeholders.push(value);
    return token;
  };

  // Code blocks next (after stripping script/head blocks) so their inner whitespace survives normalization.
  text = text.replace(/<pre\b[^>]*>([\s\S]*?)<\/pre\s*>/gi, (_match, inner: string) => {
    const code = decodeHtmlEntities(stripTags(inner.replace(/<br\s*\/?>/gi, "\n"))).trim();
    return `\n\n${addPlaceholder(`\`\`\`\n${code}\n\`\`\``)}\n\n`;
  });
  text = text.replace(/<code\b[^>]*>([\s\S]*?)<\/code\s*>/gi, (_match, inner: string) => {
    const code = normalizeWhitespace(decodeHtmlEntities(stripTags(inner)));
    return addPlaceholder(`\`${code}\``);
  });

  text = text.replace(/<a\b([^>]*)>([\s\S]*?)<\/a\s*>/gi, (_match, attributes: string, inner: string) => {
    const hrefAttribute = readAttribute(attributes, "href");
    if (hrefAttribute === null) return inner;
    const href = decodeHtmlEntities(hrefAttribute).trim();
    if (href === "") return inner;
    let target: URL | null = null;
    try {
      const parsed = new URL(href, finalUrl);
      if (parsed.protocol === "http:" || parsed.protocol === "https:") target = parsed;
    } catch {
      target = null;
    }
    if (target === null) return inner;
    const labelHtml = inner.replace(/<br\s*\/?>/gi, " ");
    const label = normalizeWhitespace(decodeHtmlEntities(stripTags(labelHtml)));
    return `[${label === "" ? target.toString() : label}](${target.toString()})`;
  });

  text = text.replace(/<h([1-6])\b[^>]*>/gi, (_match, level: string) => {
    const depth = Number(level);
    return `\n\n${"#".repeat(Number.isFinite(depth) ? depth : 1)} `;
  });
  text = text.replace(/<\/h[1-6]\s*>/gi, "\n\n");
  text = text.replace(/<br\b[^>]*\/?>/gi, "\n");
  text = text.replace(/<hr\b[^>]*\/?>/gi, "\n\n---\n\n");
  text = text.replace(/<li\b[^>]*>/gi, "\n- ");
  text = text.replace(/<\/li\s*>/gi, "\n");
  text = text.replace(/<blockquote\b[^>]*>/gi, "\n\n> ");
  text = text.replace(/<\/blockquote\s*>/gi, "\n\n");
  text = text.replace(/<\/?(?:p|div|article|section|main)\b[^>]*>/gi, "\n\n");
  text = text.replace(/<tr\b[^>]*>/gi, "\n");
  text = text.replace(/<\/tr\s*>/gi, "\n");
  text = text.replace(/<(?:td|th)\b[^>]*>/gi, " | ");
  text = text.replace(/<\/(?:td|th)\s*>/gi, " ");

  text = stripTags(text);
  text = decodeHtmlEntities(text);
  const lines = text.split("\n").map((line) => line.replace(/[^\S\n]+/g, " ").trim());
  let normalized = lines.join("\n").replace(/\n{3,}/g, "\n\n").trim();
  normalized = normalized.replace(/\uE000(\d+)\uE001/g, (match, index: string) => {
    const value = placeholders[Number(index)];
    return value ?? match;
  });
  return { title, content: normalized.trim() };
}

function truncateContent(
  content: string,
  maxChars: number,
): { readonly content: string; readonly truncated: boolean } {
  const limit = Math.max(0, Math.floor(maxChars));
  if (content.length <= limit) return { content, truncated: false };
  let end = limit;
  if (end > 0) {
    const last = content.charCodeAt(end - 1);
    if (last >= 0xd800 && last <= 0xdbff) end -= 1;
  }
  return { content: content.slice(0, end), truncated: true };
}

export type ExtractWebContentResult =
  | { readonly ok: true; readonly value: ExtractedPage }
  | { readonly ok: false; readonly reason: string };

export function extractWebContent(input: {
  readonly body: Buffer;
  readonly contentType: string;
  readonly finalUrl: string;
  readonly bodyTruncated: boolean;
  readonly maxChars?: number | undefined;
}): ExtractWebContentResult {
  const mime = (input.contentType.split(";", 1)[0] ?? "").trim().toLowerCase();
  const decoded = decodeUtf8(input.body);
  const maxChars = input.maxChars ?? DEFAULT_FETCH_MAX_CHARS;

  let title: string | null = null;
  let content: string;

  if (mime === "text/html" || mime === "application/xhtml+xml" || (mime === "" && looksLikeHtml(decoded))) {
    const extracted = extractHtml(decoded, input.finalUrl);
    title = extracted.title;
    content = extracted.content;
  } else if (mime === "application/json" || mime.endsWith("+json")) {
    let value = decoded;
    try {
      const parsed: unknown = JSON.parse(decoded);
      const pretty = JSON.stringify(parsed, null, 2);
      if (typeof pretty === "string") value = pretty;
    } catch {
      // Not valid JSON (often because the body was truncated): keep the raw text.
    }
    content = value;
  } else if (
    mime === "" ||
    mime.startsWith("text/") ||
    mime === "application/xml" ||
    mime.endsWith("+xml")
  ) {
    content = decoded;
  } else {
    return { ok: false, reason: `Unsupported binary content type (${mime}).` };
  }

  const cut = truncateContent(content, maxChars);
  const truncated = input.bodyTruncated || cut.truncated;
  let truncationNote: string | null = null;
  if (cut.truncated) {
    truncationNote = `Content was truncated to ${Math.max(0, Math.floor(maxChars))} characters.`;
  } else if (input.bodyTruncated) {
    truncationNote = "Response exceeded size limit and was truncated.";
  }
  return {
    ok: true,
    value: {
      title,
      content: cut.content,
      truncated,
      truncationNote,
    },
  };
}
