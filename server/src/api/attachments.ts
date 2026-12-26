import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createHash } from "node:crypto";
import {
  contentDisposition,
  detectMimeType,
  sanitizeFilename,
  toApiAttachment,
  type Attachment,
} from "../domain/attachments.ts";
import type { AttachmentFiles } from "../store/attachment-files.ts";
import { isValidStorageName } from "../store/attachment-files.ts";
import * as attachmentsStore from "../store/attachments.ts";
import * as chats from "../store/chats.ts";
import { ApiError, methodNotAllowed, notFound } from "./errors.ts";
import { invalidRequest, readBodyBytes } from "./validate.ts";

export interface AttachmentRouteDeps {
  readonly db: Database;
  readonly attachments: AttachmentFiles | undefined;
}

interface UploadInput {
  readonly bytes: Uint8Array;
  readonly filename: string;
  readonly declaredType: string | null;
  readonly fieldChatId: string | undefined;
}

function mediaType(header: string | null): string {
  return (header ?? "").split(";", 1)[0]?.trim().toLowerCase() ?? "";
}

function normalizeChatId(value: string | null | undefined): string | undefined {
  if (value === null || value === undefined) return undefined;
  const trimmed = value.trim();
  return trimmed === "" ? undefined : trimmed;
}

function tooLarge(maxBytes: number): ApiError {
  return new ApiError(413, "payload_too_large", `The file is too large; the limit is ${maxBytes} bytes.`);
}

function decodeFilenameHeader(raw: string | null): string | null {
  if (raw === null) return null;
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

async function readMultipart(
  request: Request,
  maxBytes: number,
): Promise<UploadInput> {
  const contentType = request.headers.get("content-type") ?? "";
  const bodyLimit = maxBytes + 64 * 1024;
  const bytes = await readBodyBytes(
    request,
    bodyLimit,
    `The multipart body is too large; the limit is ${bodyLimit} bytes.`,
  );
  let form: Awaited<ReturnType<Response["formData"]>>;
  try {
    form = await new Response(bytes, { headers: { "Content-Type": contentType } }).formData();
  } catch {
    throw invalidRequest("The multipart body is malformed.");
  }

  let file: File | undefined;
  let chatId: string | undefined;
  let seenChatId = false;
  for (const [key, value] of form.entries()) {
    if (key === "file") {
      if (typeof value === "string") throw invalidRequest('Field "file" must be a file.');
      if (file !== undefined) throw invalidRequest('Only one "file" field is allowed.');
      file = value;
    } else if (key === "chatId") {
      if (seenChatId) throw invalidRequest('Only one "chatId" field is allowed.');
      seenChatId = true;
      if (typeof value !== "string") throw invalidRequest('Field "chatId" must be a string.');
      chatId = normalizeChatId(value);
    } else {
      throw invalidRequest(`Unknown field "${key}".`);
    }
  }
  if (file === undefined) throw invalidRequest('Field "file" is required.');
  if (file.size > maxBytes) throw tooLarge(maxBytes);
  let contents: ArrayBuffer;
  try {
    contents = await file.arrayBuffer();
  } catch {
    throw invalidRequest("The file could not be read.");
  }
  const bytesRead = new Uint8Array(contents);
  if (bytesRead.byteLength > maxBytes) throw tooLarge(maxBytes);
  return {
    bytes: bytesRead,
    filename: sanitizeFilename(file.name),
    declaredType: file.type === "" ? null : file.type,
    fieldChatId: chatId,
  };
}

async function readRaw(request: Request, maxBytes: number): Promise<UploadInput> {
  const bytes = await readBodyBytes(request, maxBytes, `The file is too large; the limit is ${maxBytes} bytes.`);
  return {
    bytes,
    filename: sanitizeFilename(decodeFilenameHeader(request.headers.get("x-filename"))),
    declaredType: request.headers.get("content-type"),
    fieldChatId: undefined,
  };
}

export async function handleAttachmentCollection(
  request: Request,
  url: URL,
  deps: AttachmentRouteDeps,
  server?: Server<undefined>,
): Promise<Response> {
  const files = deps.attachments;
  if (files === undefined) throw notFound();
  if (request.method !== "POST") throw methodNotAllowed(["POST"]);

  const maxBytes = files.maxBytes;
  const queryChatId = normalizeChatId(url.searchParams.get("chatId"));
  if (queryChatId !== undefined && chats.getChat(deps.db, queryChatId) === null) throw notFound();

  // Bun's default idle timeout is too short for a slow phone upload.
  server?.timeout(request, 120);

  const upload =
    mediaType(request.headers.get("content-type")) === "multipart/form-data"
      ? await readMultipart(request, maxBytes)
      : await readRaw(request, maxBytes);

  let chatId = queryChatId;
  if (upload.fieldChatId !== undefined) {
    if (queryChatId !== undefined && queryChatId !== upload.fieldChatId) {
      throw invalidRequest("The chatId field and query parameter must match.");
    }
    if (chatId === undefined) {
      if (chats.getChat(deps.db, upload.fieldChatId) === null) throw notFound();
      chatId = upload.fieldChatId;
    }
  }

  if (upload.bytes.byteLength === 0) throw invalidRequest("The file is empty.");
  const mimeType = detectMimeType(upload.bytes, upload.declaredType, upload.filename);
  const sha256 = createHash("sha256").update(upload.bytes).digest("hex");
  const storagePath = files.write(upload.bytes);
  let attachment: Attachment;
  try {
    attachment = attachmentsStore.insertAttachment(deps.db, {
      chatId: chatId ?? null,
      messageId: null,
      filename: upload.filename,
      mimeType,
      sizeBytes: upload.bytes.byteLength,
      sha256,
      storagePath,
    });
  } catch (error) {
    try {
      files.remove(storagePath);
    } catch {
      // Best effort: the row was not stored.
    }
    throw error;
  }
  return Response.json({ attachment: toApiAttachment(attachment) }, { status: 201 });
}

export function handleAttachmentItem(
  request: Request,
  id: string,
  deps: AttachmentRouteDeps,
): Response {
  const files = deps.attachments;
  if (files === undefined) throw notFound();
  const method = request.method;

  if (method === "GET") {
    const attachment = attachmentsStore.getAttachment(deps.db, id);
    if (attachment === null) throw notFound();
    let opened;
    try {
      opened = files.open(attachment.storagePath);
    } catch {
      opened = null;
    }
    if (opened === null) throw notFound();
    return new Response(opened.file.stream(), {
      status: 200,
      headers: {
        "Content-Type": attachment.mimeType,
        "Content-Length": String(opened.size),
        "X-Content-Type-Options": "nosniff",
        "Content-Disposition": contentDisposition(attachment.mimeType, attachment.filename),
      },
    });
  }

  if (method === "DELETE") {
    const attachment = attachmentsStore.getAttachment(deps.db, id);
    if (attachment === null) throw notFound();
    if (attachment.messageId !== null) {
      throw new ApiError(409, "attachment_in_use", "The attachment belongs to a message.");
    }
    // An invalid stored path is treated as missing; it never points outside the attachment directory.
    if (isValidStorageName(attachment.storagePath)) files.remove(attachment.storagePath);
    attachmentsStore.deleteAttachment(deps.db, id);
    return new Response(null, { status: 204 });
  }

  throw methodNotAllowed(["GET", "DELETE"]);
}
