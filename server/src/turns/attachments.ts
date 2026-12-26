import { Buffer } from "node:buffer";
import type { Attachment } from "../domain/attachments.ts";
import { isTextMimeType } from "../domain/attachments.ts";
import type { MessageBlock } from "../domain/blocks.ts";
import type { Message } from "../domain/types.ts";
import type { ProviderMessage, UserContentPart } from "../providers/types.ts";
import type { AttachmentFiles } from "../store/attachment-files.ts";

export const MAX_TEXT_PREVIEW_BYTES = 64 * 1024;
export const MAX_TEXT_TOTAL_BYTES = 256 * 1024;
export const MAX_IMAGE_TOTAL_BYTES = 20 * 1024 * 1024;

type AttachmentBlock = Extract<MessageBlock, { readonly type: "image" | "file" }>;

interface RenderedBlock {
  readonly text: string;
  readonly part: UserContentPart;
}

function attachmentName(block: AttachmentBlock): string {
  return JSON.stringify(block.filename);
}

function missingNote(block: AttachmentBlock): string {
  const name = attachmentName(block);
  return block.type === "image" ? `[Image ${name} is no longer available]` : `[File ${name} is no longer available]`;
}

function notIncludedNote(block: AttachmentBlock): string {
  const name = attachmentName(block);
  return block.type === "image"
    ? `[Image ${name} (${block.mimeType}, ${block.sizeBytes} bytes); the picture itself is not included]`
    : `[File ${name} (${block.mimeType}, ${block.sizeBytes} bytes); its content is not included]`;
}

function decodePreview(bytes: Uint8Array): string {
  // Stream decoding without a final flush drops an incomplete UTF-8 sequence at the cut
  // instead of turning it into U+FFFD.
  let decoded = new TextDecoder("utf-8").decode(bytes, { stream: true });
  if (decoded.startsWith("\uFEFF")) decoded = decoded.slice(1);
  let out = "";
  for (const char of decoded) {
    const code = char.codePointAt(0) ?? 0;
    if (
      code <= 0x08 ||
      code === 0x0b ||
      code === 0x0c ||
      (code >= 0x0e && code <= 0x1f) ||
      (code >= 0x7f && code <= 0x9f)
    ) {
      continue;
    }
    out += char;
  }
  return out;
}

class HistoryBuilder {
  private textBudget = MAX_TEXT_TOTAL_BYTES;
  private imageBudget = MAX_IMAGE_TOTAL_BYTES;
  private newestImageSeen = false;
  private readonly reads = new Map<string, Uint8Array | null>();
  private readonly availability = new Map<string, boolean>();
  private readonly files: AttachmentFiles | undefined;
  private readonly attachments: ReadonlyMap<string, Attachment>;

  constructor(files: AttachmentFiles | undefined, attachments: ReadonlyMap<string, Attachment>) {
    this.files = files;
    this.attachments = attachments;
  }

  build(message: Message): ProviderMessage {
    const textParts: string[] = [];
    const parts: UserContentPart[] = [];
    const attachmentBlocks: AttachmentBlock[] = [];
    for (const block of message.blocks) {
      if (block.type === "text") {
        textParts.push(block.text);
      } else if (block.type === "image" || block.type === "file") {
        attachmentBlocks.push(block);
      }
    }
    const userText = textParts.join("");
    if (attachmentBlocks.length === 0) {
      return { role: "user", text: userText };
    }
    if (/\S/.test(userText)) {
      parts.push({ type: "text", text: userText });
    }
    const pieces: string[] = [];
    if (/\S/.test(userText)) pieces.push(userText);
    // Budgets are spent newest message first, and inside a message in block order.
    for (const block of attachmentBlocks) {
      const rendered = this.render(block);
      pieces.push(rendered.text);
      parts.push(rendered.part);
    }
    return { role: "user", text: pieces.join("\n\n"), parts };
  }

  private render(block: AttachmentBlock): RenderedBlock {
    const name = attachmentName(block);
    const missing = missingNote(block);
    const missingResult = (): RenderedBlock => ({
      text: missing,
      part: { type: "text", text: missing },
    });

    if (this.files === undefined) return missingResult();
    const attachment = this.attachments.get(block.attachmentId);
    if (attachment === undefined) return missingResult();
    const storagePath = attachment.storagePath;

    if (block.type === "file" && isTextMimeType(block.mimeType)) {
      const needed = Math.min(block.sizeBytes, MAX_TEXT_PREVIEW_BYTES);
      if (needed > this.textBudget) {
        if (!this.isAvailable(storagePath)) return missingResult();
        const note = notIncludedNote(block);
        return { text: note, part: { type: "text", text: note } };
      }
      const bytes = this.readOnce(storagePath, needed);
      if (bytes === null) return missingResult();
      this.textBudget -= needed;
      const isCut = block.sizeBytes > MAX_TEXT_PREVIEW_BYTES;
      const header = `[File ${name} (${block.mimeType}, ${block.sizeBytes} bytes)]`;
      const footer = isCut
        ? `[End of the preview of ${name}; the rest is not included]`
        : `[End of file ${name}]`;
      const rendered = `${header}\n${decodePreview(bytes)}\n${footer}`;
      return { text: rendered, part: { type: "text", text: rendered } };
    }

    if (block.type === "image") {
      const isNewestImage = !this.newestImageSeen;
      this.newestImageSeen = true;
      if (!isNewestImage && block.sizeBytes > this.imageBudget) {
        if (!this.isAvailable(storagePath)) return missingResult();
        const note = notIncludedNote(block);
        return { text: note, part: { type: "text", text: note } };
      }
      const bytes = this.readOnce(storagePath, undefined);
      if (bytes === null) return missingResult();
      this.imageBudget -= block.sizeBytes;
      const data = Buffer.from(bytes).toString("base64");
      return {
        text: notIncludedNote(block),
        part: { type: "image", mimeType: block.mimeType, data },
      };
    }

    if (!this.isAvailable(storagePath)) return missingResult();
    const note = notIncludedNote(block);
    return { text: note, part: { type: "text", text: note } };
  }

  private isAvailable(storagePath: string): boolean {
    const cached = this.availability.get(storagePath);
    if (cached !== undefined) return cached;
    let available = false;
    if (this.files !== undefined) {
      try {
        available = this.files.read(storagePath, 0) !== null;
      } catch {
        available = false;
      }
    }
    this.availability.set(storagePath, available);
    return available;
  }

  private readOnce(storagePath: string, limit: number | undefined): Uint8Array | null {
    const key = `${storagePath}\0${limit === undefined ? "all" : String(limit)}`;
    if (this.reads.has(key)) return this.reads.get(key) ?? null;
    let bytes: Uint8Array | null = null;
    if (this.files !== undefined) {
      try {
        bytes = this.files.read(storagePath, limit);
      } catch {
        bytes = null;
      }
    }
    this.reads.set(key, bytes);
    this.availability.set(storagePath, bytes !== null);
    return bytes;
  }
}

/**
 * Builds provider user messages for the whole visible history. Budgets are
 * spent from the newest message to the oldest; the returned map keeps every
 * message's rendered provider message.
 */
export function buildUserMessages(
  history: readonly Message[],
  files: AttachmentFiles | undefined,
  attachments: ReadonlyMap<string, Attachment>,
): Map<string, ProviderMessage> {
  const builder = new HistoryBuilder(files, attachments);
  const out = new Map<string, ProviderMessage>();
  for (let index = history.length - 1; index >= 0; index -= 1) {
    const message = history[index];
    if (message === undefined || message.role !== "user") continue;
    out.set(message.id, builder.build(message));
  }
  return out;
}
