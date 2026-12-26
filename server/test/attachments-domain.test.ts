import { describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDatabase } from "../src/db/database.ts";
import {
  IMAGE_MIME_TYPES,
  TEXT_MIME_TYPES,
  contentDisposition,
  detectMimeType,
  isImageMimeType,
  isTextMimeType,
  sanitizeFilename,
  toApiAttachment,
} from "../src/domain/attachments.ts";
import { insertBot } from "../src/store/bots.ts";
import { AttachmentFiles } from "../src/store/attachment-files.ts";
import * as attachments from "../src/store/attachments.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertTurn } from "../src/store/turns.ts";

function withTempDir<T>(run: (dir: string) => T): T {
  const dir = mkdtempSync(join(tmpdir(), "taps-attachments-"));
  try {
    return run(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 1]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2]);
const GIF87 = new TextEncoder().encode("GIF87a....");
const GIF89 = new TextEncoder().encode("GIF89a....");
const WEBP = new Uint8Array([...new TextEncoder().encode("RIFF"), 4, 0, 0, 0, ...new TextEncoder().encode("WEBP")]);
const TEXT = new TextEncoder().encode("hello world");

describe("attachment domain", () => {
  test("mime type helpers match the allowlists", () => {
    expect([...IMAGE_MIME_TYPES]).toEqual(["image/jpeg", "image/png", "image/webp", "image/gif"]);
    expect([...TEXT_MIME_TYPES]).toEqual(["text/plain", "text/markdown", "text/csv", "application/json"]);
    for (const type of IMAGE_MIME_TYPES) {
      expect(isImageMimeType(type)).toBe(true);
      expect(isTextMimeType(type)).toBe(false);
    }
    for (const type of TEXT_MIME_TYPES) {
      expect(isTextMimeType(type)).toBe(true);
      expect(isImageMimeType(type)).toBe(false);
    }
    expect(isTextMimeType("application/pdf")).toBe(false);
  });

  test("toApiAttachment hides the storage path", () => {
    const attachment = {
      id: "a1",
      chatId: null,
      messageId: null,
      filename: "x.txt",
      mimeType: "text/plain",
      sizeBytes: 5,
      sha256: "abc",
      storagePath: "00000000-0000-0000-0000-000000000000",
      createdAt: "2024-01-01T00:00:00.000Z",
    };
    const api = toApiAttachment(attachment);
    expect(api).toEqual({
      id: "a1",
      chatId: null,
      messageId: null,
      filename: "x.txt",
      mimeType: "text/plain",
      sizeBytes: 5,
      sha256: "abc",
      createdAt: "2024-01-01T00:00:00.000Z",
    });
    expect("storagePath" in api).toBe(false);
  });

  test("sanitizeFilename strips paths, controls and bidi marks", () => {
    expect(sanitizeFilename(null)).toBe("file");
    expect(sanitizeFilename(undefined)).toBe("file");
    expect(sanitizeFilename("")).toBe("file");
    expect(sanitizeFilename("   ")).toBe("file");
    expect(sanitizeFilename(".")).toBe("file");
    expect(sanitizeFilename("..")).toBe("file");
    expect(sanitizeFilename("../../etc/passwd")).toBe("passwd");
    expect(sanitizeFilename("/etc/passwd")).toBe("passwd");
    expect(sanitizeFilename("..\\..\\x")).toBe("x");
    expect(sanitizeFilename("..%2F..%2Fetc%2Fpasswd")).toBe("passwd");
    expect(sanitizeFilename("a%5Cb%2fc.txt")).toBe("c.txt");
    expect(
      sanitizeFilename("bad\u0000\u001F\u007F\u009F\u2028\u2029\u200E\u200F\u202A\u202E\u2066\u2069name.txt"),
    ).toBe("badname.txt");
    expect(sanitizeFilename("  spaced.txt  ")).toBe("spaced.txt");
    expect(sanitizeFilename("lone\uD800surrogate")).toBe("lone\uFFFDsurrogate");
  });

  test("sanitizeFilename caps at 200 code points and keeps the extension", () => {
    const long = `${"a".repeat(5000)}.txt`;
    const capped = sanitizeFilename(long);
    expect(Array.from(capped).length).toBe(200);
    expect(capped.endsWith(".txt")).toBe(true);

    const emoji = sanitizeFilename(`${"😀".repeat(300)}.md`);
    expect(Array.from(emoji).length).toBe(200);
    expect(emoji.endsWith(".md")).toBe(true);
    expect(emoji).toBe(emoji.toWellFormed());
    expect(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(emoji)).toBe(false);

    const longExtension = sanitizeFilename(`${"a".repeat(300)}.${"b".repeat(20)}`);
    expect(Array.from(longExtension).length).toBe(200);
    expect(longExtension.endsWith(`.${"b".repeat(20)}`)).toBe(false);
  });

  test("detectMimeType trusts image magic bytes first", () => {
    expect(detectMimeType(PNG, "text/plain", "x.txt")).toBe("image/png");
    expect(detectMimeType(PNG, null, "x")).toBe("image/png");
    expect(detectMimeType(PNG, "image/jpeg", "x.jpg")).toBe("image/png");
    expect(detectMimeType(JPEG, null, "x")).toBe("image/jpeg");
    expect(detectMimeType(GIF87, null, "x")).toBe("image/gif");
    expect(detectMimeType(GIF89, null, "x")).toBe("image/gif");
    expect(detectMimeType(WEBP, null, "x")).toBe("image/webp");
  });

  test("detectMimeType derives text and PDF candidates and checks bytes", () => {
    expect(detectMimeType(TEXT, "text/plain", "x.bin")).toBe("text/plain");
    expect(detectMimeType(TEXT, "TEXT/PLAIN; charset=utf-8", "x.bin")).toBe("text/plain");
    expect(detectMimeType(TEXT, "application/octet-stream", "notes.md")).toBe("text/markdown");
    expect(detectMimeType(TEXT, null, "notes.markdown")).toBe("text/markdown");
    expect(detectMimeType(TEXT, null, "notes.txt")).toBe("text/plain");
    expect(detectMimeType(TEXT, null, "notes.csv")).toBe("text/csv");
    expect(detectMimeType(TEXT, "application/octet-stream", "notes.json")).toBe("application/json");
    expect(detectMimeType(new TextEncoder().encode("%PDF-1.7 body"), null, "doc.pdf")).toBe("application/pdf");
    expect(detectMimeType(new TextEncoder().encode("%PDF-1.7 body"), "application/pdf", "doc")).toBe("application/pdf");
    expect(detectMimeType(TEXT, "application/pdf", "doc.pdf")).toBe("application/octet-stream");
    expect(detectMimeType(new TextEncoder().encode("<html>hi</html>"), "text/html", "page.html")).toBe(
      "application/octet-stream",
    );
    expect(detectMimeType(new TextEncoder().encode("<svg></svg>"), "image/svg+xml", "pic.svg")).toBe(
      "application/octet-stream",
    );
    expect(detectMimeType(TEXT, "image/png", "pic.png")).toBe("application/octet-stream");
    expect(detectMimeType(new Uint8Array([104, 105, 0, 1]), "text/plain", "nul.txt")).toBe(
      "application/octet-stream",
    );
    expect(detectMimeType(new Uint8Array([0xff, 0xfe, 0xfd]), null, "bad.txt")).toBe("application/octet-stream");
    expect(detectMimeType(TEXT, null, "unknown.bin")).toBe("application/octet-stream");
  });

  test("contentDisposition is safe for any filename", () => {
    const image = contentDisposition("image/png", "cat.png");
    expect(image).toBe(`inline; filename="cat.png"; filename*=UTF-8''cat.png`);
    expect(contentDisposition("application/pdf", "doc.pdf").startsWith("attachment; ")).toBe(true);

    const odd = contentDisposition("text/plain", `a"b\\c%d\ne.txt`);
    expect(odd.startsWith("attachment; ")).toBe(true);
    expect(odd).not.toContain("\r");
    expect(odd).not.toContain("\n");
    expect(odd).toContain(`filename="a_b_c_d_e.txt"`);
    expect(odd).toContain("filename*=UTF-8''");
    expect(odd).toContain("%22");
    expect(odd).toContain("%5C");
    expect(odd).toContain("%25");
    expect(odd).toContain("%0A");

    const special = contentDisposition("text/plain", "x'()*é.txt");
    expect(special).toContain('filename="x_()*_.txt"');
    expect(special).toContain("%27%28%29%2A%C3%A9");
    expect(() => contentDisposition("text/plain", "bad\uD800.txt")).not.toThrow();
    expect(contentDisposition("text/plain", "bad\uD800.txt")).toContain("%EF%BF%BD");
  });
});

describe("AttachmentFiles", () => {
  test("writes UUID named files with private modes and reads them back", async () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-attachments-"));
    try {
      const target = join(dir, "nested", "attachments");
      const files = new AttachmentFiles(target, 1024);
      expect(files.maxBytes).toBe(1024);
      const bytes = new Uint8Array([1, 2, 3, 4, 5, 6]);
      const name = files.write(bytes);
      expect(name).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
      expect(readFileSync(join(target, name))).toEqual(Buffer.from(bytes));
      expect(statSync(target).mode & 0o777).toBe(0o700);
      expect(statSync(join(target, name)).mode & 0o777).toBe(0o600);

      expect(files.read(name)).toEqual(bytes);
      expect(files.read(name, 3)).toEqual(new Uint8Array([1, 2, 3]));
      expect(files.read(name, 0)).toEqual(new Uint8Array([]));
      expect(files.read(name, 99)).toEqual(bytes);
      expect(files.read("../outside")).toBeNull();
      expect(files.read("not-a-uuid")).toBeNull();
      expect(files.read("00000000-0000-0000-0000-000000000000")).toBeNull();

      const opened = files.open(name);
      expect(opened?.size).toBe(bytes.length);
      expect(new Uint8Array(await (opened?.file.bytes() ?? new Uint8Array()))).toEqual(bytes);
      expect(files.open("00000000-0000-0000-0000-000000000000")).toBeNull();
      expect(() => files.open("../outside")).toThrow();

      files.remove(name);
      expect(existsSync(join(target, name))).toBe(false);
      expect(() => files.remove(name)).not.toThrow();
      expect(() => files.remove("../outside")).toThrow();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("does not follow symlinks and reports non-regular files as missing", () => {
    withTempDir((dir) => {
      const target = join(dir, "attachments");
      const files = new AttachmentFiles(target, 1024);
      const name = files.write(new Uint8Array([9]));
      const outside = join(dir, "outside.txt");
      writeFileSync(outside, "secret");
      const linkName = "00000000-0000-0000-0000-000000000001";
      symlinkSync(outside, join(target, linkName));
      expect(files.open(linkName)).toBeNull();
      expect(files.read(linkName)).toBeNull();
      expect(files.read(linkName, 100)).toBeNull();

      files.remove(linkName);
      expect(existsSync(join(target, linkName))).toBe(false);
      expect(readFileSync(outside, "utf8")).toBe("secret");

      const folderName = "00000000-0000-0000-0000-000000000002";
      mkdirSync(join(target, folderName));
      expect(files.open(folderName)).toBeNull();
      expect(files.read(folderName)).toBeNull();
      expect(() => files.remove(folderName)).toThrow();
      expect(existsSync(join(target, name))).toBe(true);
    });
  });
});


describe("attachment store", () => {
  test("inserts, loads in one query, links and deletes", () => {
    const db = openDatabase(":memory:");
    const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
    const chat = insertChat(db, { botId: bot.id, title: "" });
    const other = insertChat(db, { botId: bot.id, title: "" });
    const turn = insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
    const message = insertMessage(db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "hi" }],
    });

    const first = attachments.insertAttachment(db, {
      chatId: null,
      messageId: null,
      filename: "a.txt",
      mimeType: "text/plain",
      sizeBytes: 3,
      sha256: "aa",
      storagePath: "00000000-0000-0000-0000-000000000010",
    });
    const second = attachments.insertAttachment(db, {
      chatId: other.id,
      messageId: null,
      filename: "b.txt",
      mimeType: "text/plain",
      sizeBytes: 4,
      sha256: "bb",
      storagePath: "00000000-0000-0000-0000-000000000011",
    });

    expect(attachments.getAttachment(db, first.id)).toEqual(first);
    expect(attachments.getAttachment(db, "missing")).toBeNull();
    const loaded = attachments.getAttachments(db, [first.id, second.id, "missing"]);
    expect(loaded.size).toBe(2);
    expect(loaded.get(first.id)).toEqual(first);
    expect(loaded.get(second.id)).toEqual(second);
    expect(attachments.getAttachments(db, []).size).toBe(0);

    attachments.linkAttachments(db, [first.id], chat.id, message.id);
    expect(attachments.getAttachment(db, first.id)?.chatId).toBe(chat.id);
    expect(attachments.getAttachment(db, first.id)?.messageId).toBe(message.id);
    expect(() => attachments.linkAttachments(db, [first.id], chat.id, message.id)).toThrow();

    expect(attachments.deleteAttachment(db, first.id)).toBe(true);
    expect(attachments.getAttachment(db, first.id)).toBeNull();
    expect(attachments.deleteAttachment(db, first.id)).toBe(false);
    db.close();
  });
});
