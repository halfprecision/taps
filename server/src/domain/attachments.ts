export interface Attachment {
  readonly id: string;
  readonly chatId: string | null;
  readonly messageId: string | null;
  readonly filename: string;
  readonly mimeType: string;
  readonly sizeBytes: number;
  readonly sha256: string;
  readonly storagePath: string;
  readonly createdAt: string;
}

export interface ApiAttachment {
  readonly id: string;
  readonly chatId: string | null;
  readonly messageId: string | null;
  readonly filename: string;
  readonly mimeType: string;
  readonly sizeBytes: number;
  readonly sha256: string;
  readonly createdAt: string;
}

/** The API shape of an attachment: everything except its storage path. */
export function toApiAttachment(attachment: Attachment): ApiAttachment {
  return {
    id: attachment.id,
    chatId: attachment.chatId,
    messageId: attachment.messageId,
    filename: attachment.filename,
    mimeType: attachment.mimeType,
    sizeBytes: attachment.sizeBytes,
    sha256: attachment.sha256,
    createdAt: attachment.createdAt,
  };
}

export const IMAGE_MIME_TYPES = ["image/jpeg", "image/png", "image/webp", "image/gif"] as const;

export const TEXT_MIME_TYPES = ["text/plain", "text/markdown", "text/csv", "application/json"] as const;

export function isImageMimeType(mimeType: string): boolean {
  return (IMAGE_MIME_TYPES as readonly string[]).includes(mimeType);
}

export function isTextMimeType(mimeType: string): boolean {
  return (TEXT_MIME_TYPES as readonly string[]).includes(mimeType);
}

const ALLOWED_MIME_TYPES: ReadonlySet<string> = new Set([...IMAGE_MIME_TYPES, ...TEXT_MIME_TYPES, "application/pdf"]);

const EXTENSION_MIME_TYPES: Readonly<Record<string, string>> = {
  txt: "text/plain",
  md: "text/markdown",
  markdown: "text/markdown",
  csv: "text/csv",
  json: "application/json",
  pdf: "application/pdf",
};

function isRemovedFilenameChar(char: string): boolean {
  const code = char.codePointAt(0) ?? 0;
  return (
    code <= 0x1f ||
    (code >= 0x7f && code <= 0x9f) ||
    code === 0x2028 ||
    code === 0x2029 ||
    code === 0x200e ||
    code === 0x200f ||
    (code >= 0x202a && code <= 0x202e) ||
    (code >= 0x2066 && code <= 0x2069)
  );
}

/**
 * Turns a client supplied file name into a short plain name with no path or control characters.
 * Never returns an empty string, "." or "..", and never splits a surrogate pair.
 */
export function sanitizeFilename(raw: string | null | undefined): string {
  let name = (raw ?? "").toWellFormed();
  name = name.replace(/%2f|%5c/gi, "/");
  const slash = name.lastIndexOf("/");
  const backslash = name.lastIndexOf("\\");
  name = name.slice(Math.max(slash, backslash) + 1);
  name = Array.from(name)
    .filter((char) => !isRemovedFilenameChar(char))
    .join("");
  name = name.trim();
  if (name === "" || name === "." || name === "..") return "file";
  const points = Array.from(name);
  if (points.length <= 200) return name;

  const dot = name.lastIndexOf(".");
  if (dot > 0) {
    const extension = name.slice(dot);
    const extensionPoints = Array.from(extension);
    if (extensionPoints.length > 1 && extensionPoints.length <= 16) {
      const basePoints = Array.from(name.slice(0, dot));
      return basePoints.slice(0, Math.max(0, 200 - extensionPoints.length)).join("") + extension;
    }
  }
  return points.slice(0, 200).join("");
}

function hasBytes(bytes: Uint8Array, at: number, expected: readonly number[]): boolean {
  if (bytes.length < at + expected.length) return false;
  for (let index = 0; index < expected.length; index += 1) {
    if (bytes[at + index] !== expected[index]) return false;
  }
  return true;
}

function asciiBytes(text: string): readonly number[] {
  return Array.from(text, (char) => char.charCodeAt(0));
}

const PNG_MAGIC = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const PDF_MAGIC = asciiBytes("%PDF-");
const GIF87A = asciiBytes("GIF87a");
const GIF89A = asciiBytes("GIF89a");
const RIFF = asciiBytes("RIFF");
const WEBP = asciiBytes("WEBP");

function imageFromMagic(bytes: Uint8Array): string | null {
  if (hasBytes(bytes, 0, PNG_MAGIC)) return "image/png";
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (hasBytes(bytes, 0, GIF87A) || hasBytes(bytes, 0, GIF89A)) return "image/gif";
  if (hasBytes(bytes, 0, RIFF) && hasBytes(bytes, 8, WEBP)) return "image/webp";
  return null;
}

function candidateFromExtension(filename: string): string | undefined {
  const dot = filename.lastIndexOf(".");
  if (dot === -1) return undefined;
  const extension = filename.slice(dot + 1).toLowerCase();
  return EXTENSION_MIME_TYPES[extension];
}

function isValidUtf8(bytes: Uint8Array): boolean {
  if (bytes.includes(0)) return false;
  try {
    new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return true;
  } catch {
    return false;
  }
}

/**
 * Chooses the stored MIME type: image magic bytes win over the declared type;
 * otherwise only allowlisted text and PDF types are kept, and anything else is
 * application/octet-stream. The bytes always have to match the chosen type.
 */
export function detectMimeType(bytes: Uint8Array, declared: string | null, filename: string): string {
  const magicImage = imageFromMagic(bytes);
  if (magicImage !== null) return magicImage;

  const declaredValue = (declared ?? "").split(";", 1)[0]?.trim().toLowerCase() ?? "";
  let candidate = declaredValue;
  if (candidate === "" || candidate === "application/octet-stream" || !ALLOWED_MIME_TYPES.has(candidate)) {
    candidate = candidateFromExtension(filename) ?? "";
  }
  if (isTextMimeType(candidate)) {
    return isValidUtf8(bytes) ? candidate : "application/octet-stream";
  }
  if (candidate === "application/pdf") {
    return hasBytes(bytes, 0, PDF_MAGIC) ? "application/pdf" : "application/octet-stream";
  }
  return "application/octet-stream";
}

function asciiFallback(filename: string): string {
  let out = "";
  for (const char of filename) {
    const code = char.codePointAt(0) ?? 0;
    if (code < 0x20 || code > 0x7e || char === '"' || char === "'" || char === "\\" || char === "%") {
      out += "_";
    } else {
      out += char;
    }
  }
  return out;
}

/** Builds a safe Content-Disposition header for any stored file name. */
export function contentDisposition(mimeType: string, filename: string): string {
  const wellFormed = filename.toWellFormed();
  const ascii = asciiFallback(wellFormed);
  const encoded = encodeURIComponent(wellFormed).replace(
    /['()*]/g,
    (char) => `%${(char.codePointAt(0) ?? 0).toString(16).toUpperCase()}`,
  );
  const disposition = isImageMimeType(mimeType) ? "inline" : "attachment";
  return `${disposition}; filename="${ascii}"; filename*=UTF-8''${encoded}`;
}
