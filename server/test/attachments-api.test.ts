import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { Buffer } from "node:buffer";
import { createHash } from "node:crypto";
import { Agent, request as httpRequest } from "node:http";
import { createConnection } from "node:net";
import { existsSync, mkdtempSync, readdirSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createApp, type App } from "../src/app.ts";
import { createTurnStream } from "../src/api/sse.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { AttachmentFiles } from "../src/store/attachment-files.ts";
import * as attachments from "../src/store/attachments.ts";
import { MockDriver, sendMessageCall, type MockCall } from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly dir: string;
  readonly files: AttachmentFiles | undefined;
  readonly bot: Bot;
  readonly chat: Chat;
}

const running: Harness[] = [];

async function harness(
  calls: readonly MockCall[] = [],
  options: { maxBytes?: number; withAttachments?: boolean } = {},
): Promise<Harness> {
  const dir = mkdtempSync(join(tmpdir(), "taps-attachments-api-"));
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const files =
    options.withAttachments === false
      ? undefined
      : new AttachmentFiles(join(dir, "attachments"), options.maxBytes ?? 4096);
  const app = createApp({ db, providers: new ProviderRegistry([driver]), attachments: files });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const botResponse = await fetch(`${base}/v1/bots`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ name: "Testbot", provider: "mock", model: "test-model" }),
  });
  const bot = ((await botResponse.json()) as { bot: Bot }).bot;
  const chatResponse = await fetch(`${base}/v1/chats`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ botId: bot.id, title: "chat" }),
  });
  const chat = ((await chatResponse.json()) as { chat: Chat }).chat;
  const h: Harness = { db, driver, app, server, base, dir, files, bot, chat };
  running.push(h);
  return h;
}

afterEach(async () => {
  while (running.length > 0) {
    const h = running.pop();
    if (h === undefined) break;
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    h.db.close();
    rmSync(h.dir, { recursive: true, force: true });
  }
});

function attachmentDir(h: Harness): string {
  return join(h.dir, "attachments");
}

function storedFiles(h: Harness): string[] {
  const dir = attachmentDir(h);
  return existsSync(dir) ? readdirSync(dir) : [];
}

function uploadRaw(
  h: Harness,
  bytes: Uint8Array | string,
  headers: Record<string, string> = {},
  query = "",
): Promise<Response> {
  return fetch(`${h.base}/v1/attachments${query}`, {
    method: "POST",
    headers,
    body: typeof bytes === "string" ? bytes : bytes,
  });
}

async function uploadBytes(
  h: Harness,
  bytes: Uint8Array,
  options: { filename?: string; contentType?: string; query?: string } = {},
): Promise<{ id: string; filename: string; mimeType: string; sizeBytes: number; sha256: string }> {
  const headers: Record<string, string> = {};
  if (options.contentType !== undefined) headers["Content-Type"] = options.contentType;
  if (options.filename !== undefined) headers["X-Filename"] = encodeURIComponent(options.filename);
  const response = await uploadRaw(h, bytes, headers, options.query ?? "");
  expect(response.status).toBe(201);
  return (await response.json() as { attachment: { id: string; filename: string; mimeType: string; sizeBytes: number; sha256: string } }).attachment;
}

function sha256(bytes: Uint8Array): string {
  return createHash("sha256").update(bytes).digest("hex");
}

const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4]);

function chunkedStream(chunks: readonly Uint8Array[]): ReadableStream<Uint8Array> {
  return new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) controller.enqueue(chunk);
      controller.close();
    },
  });
}

function chunkedFetch(
  url: string,
  headers: Record<string, string>,
  chunks: readonly Uint8Array[],
): Promise<Response> {
  return fetch(url, { method: "POST", headers, body: chunkedStream(chunks) });
}


function rawHttpHead(base: string, path: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const url = new URL(base);
    const socket = createConnection({ host: url.hostname, port: Number(url.port) });
    let data = "";
    socket.setEncoding("utf8");
    socket.on("connect", () => {
      socket.write(`GET ${path} HTTP/1.1\r\nHost: ${url.host}\r\nConnection: close\r\n\r\n`);
    });
    socket.on("data", (chunk: string) => {
      data += chunk;
    });
    socket.on("end", () => resolve(data));
    socket.on("error", reject);
  });
}

function multipartBody(boundary: string, parts: readonly string[]): string {
  return parts.map((part) => `--${boundary}\r\n${part}\r\n`).join("") + `--${boundary}--\r\n`;
}

interface AgentResponse {
  readonly status: number;
  readonly body: string;
  readonly reusedSocket: boolean;
}

function agentRequest(
  agent: Agent,
  urlString: string,
  options: {
    readonly method?: string;
    readonly headers?: Record<string, string>;
    readonly body?: Uint8Array | string;
  } = {},
): Promise<AgentResponse> {
  return new Promise((resolve, reject) => {
    const url = new URL(urlString);
    const body =
      options.body === undefined
        ? undefined
        : typeof options.body === "string"
          ? Buffer.from(options.body)
          : Buffer.from(options.body);
    const headers: Record<string, string> = { ...options.headers };
    if (body !== undefined) headers["Content-Length"] = String(body.length);
    const request = httpRequest(
      {
        hostname: url.hostname,
        port: Number(url.port),
        path: `${url.pathname}${url.search}`,
        method: options.method ?? "GET",
        headers,
        agent,
      },
      (response) => {
        const chunks: Buffer[] = [];
        response.on("data", (chunk: Buffer) => chunks.push(chunk));
        response.on("error", reject);
        response.on("end", () => {
          resolve({
            status: response.statusCode ?? 0,
            body: Buffer.concat(chunks).toString("utf8"),
            reusedSocket: request.reusedSocket === true,
          });
        });
      },
    );
    request.on("error", reject);
    if (body !== undefined) request.write(body);
    request.end();
  });
}

function listMessages(h: Harness, chatId = h.chat.id): Promise<Response> {
  return fetch(`${h.base}/v1/chats/${chatId}/messages`);
}

async function sendMessage(
  h: Harness,
  body: unknown,
  chatId = h.chat.id,
): Promise<Response> {
  return fetch(`${h.base}/v1/chats/${chatId}/messages`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

describe("attachments API upload", () => {
  test("raw upload reports metadata and stores a UUID file with equal bytes", async () => {
    const h = await harness();
    const bytes = new TextEncoder().encode("hello world");
    const response = await uploadRaw(h, bytes, {
      "Content-Type": "text/plain",
      "X-Filename": "notes%2Etxt",
    });
    expect(response.status).toBe(201);
    const body = (await response.json()) as { attachment: Record<string, unknown> };
    const attachment = body.attachment;
    expect(Object.keys(attachment).sort()).toEqual([
      "chatId",
      "createdAt",
      "filename",
      "id",
      "messageId",
      "mimeType",
      "sha256",
      "sizeBytes",
    ]);
    expect("storagePath" in attachment).toBe(false);
    expect(attachment.filename).toBe("notes.txt");
    expect(attachment.mimeType).toBe("text/plain");
    expect(attachment.sizeBytes).toBe(bytes.length);
    expect(attachment.sha256).toBe(sha256(bytes));
    expect(attachment.chatId).toBeNull();
    expect(attachment.messageId).toBeNull();

    const stored = storedFiles(h);
    expect(stored).toHaveLength(1);
    expect(stored[0]).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
    expect(stored[0]?.includes(".")).toBe(false);
    const onDisk = await Bun.file(join(attachmentDir(h), stored[0] ?? "")).bytes();
    expect(new Uint8Array(onDisk)).toEqual(bytes);
  });

  test("multipart upload works with a file field and optional chatId", async () => {
    const h = await harness();
    const form = new FormData();
    form.append("file", new File([PNG], "cat.png", { type: "image/png" }));
    form.append("chatId", h.chat.id);
    const response = await fetch(`${h.base}/v1/attachments`, { method: "POST", body: form });
    expect(response.status).toBe(201);
    const body = (await response.json()) as {
      attachment: { id: string; chatId: string | null; filename: string; mimeType: string; sizeBytes: number; sha256: string };
    };
    expect(body.attachment.chatId).toBe(h.chat.id);
    expect(body.attachment.filename).toBe("cat.png");
    expect(body.attachment.mimeType).toBe("image/png");
    expect(body.attachment.sizeBytes).toBe(PNG.length);
    expect(body.attachment.sha256).toBe(sha256(PNG));
    expect(storedFiles(h)).toHaveLength(1);
  });

  test("stores detected types and never serves declared HTML, SVG or mislabelled images", async () => {
    const h = await harness();
    const text = new TextEncoder().encode("hello");
    expect((await uploadBytes(h, text, { filename: "notes.md", contentType: "application/octet-stream" })).mimeType)
      .toBe("text/markdown");
    expect((await uploadBytes(h, new TextEncoder().encode("<html>hi</html>"), { filename: "page.html", contentType: "text/html" })).mimeType)
      .toBe("application/octet-stream");
    expect((await uploadBytes(h, new TextEncoder().encode("<svg></svg>"), { filename: "pic.svg", contentType: "image/svg+xml" })).mimeType)
      .toBe("application/octet-stream");
    expect((await uploadBytes(h, text, { filename: "fake.png", contentType: "image/png" })).mimeType)
      .toBe("application/octet-stream");
    expect((await uploadBytes(h, PNG, { filename: "cat.txt", contentType: "text/plain" })).mimeType)
      .toBe("image/png");
    expect((await uploadBytes(h, new Uint8Array([104, 105, 0, 1]), { filename: "nul.txt", contentType: "text/plain" })).mimeType)
      .toBe("application/octet-stream");
    expect((await uploadBytes(h, new Uint8Array([0xff, 0xfe, 0xfd]), { filename: "bad.txt" })).mimeType)
      .toBe("application/octet-stream");
    const pdf = new TextEncoder().encode("%PDF-1.7\n");
    expect((await uploadBytes(h, pdf, { filename: "doc.pdf", contentType: "application/pdf" })).mimeType)
      .toBe("application/pdf");
    expect((await uploadBytes(h, text, { filename: "fake.pdf", contentType: "application/pdf" })).mimeType)
      .toBe("application/octet-stream");
  });

  test("sanitizes traversal and control names in both upload forms", async () => {
    const h = await harness();
    const text = new TextEncoder().encode("data");
    const names = [
      "../../etc/passwd",
      "/etc/passwd",
      "..\\..\\x",
      "..%2F..%2Fetc%2Fpasswd",
      "bad\u0000\u0007\r\n.txt",
      "..",
      "a".repeat(5000) + ".txt",
    ];
    for (const rawName of names) {
      const response = await uploadRaw(h, text, {
        "Content-Type": "text/plain",
        "X-Filename": encodeURIComponent(rawName),
      });
      expect(response.status).toBe(201);
      const attachment = ((await response.json()) as { attachment: { filename: string } }).attachment;
      expect(attachment.filename.length).toBeGreaterThan(0);
      expect(attachment.filename).not.toContain("/");
      expect(attachment.filename).not.toContain("\\");
      expect(attachment.filename).not.toContain("\r");
      expect(attachment.filename).not.toContain("\n");
      expect(Array.from(attachment.filename).length).toBeLessThanOrEqual(200);
    }
    const multipartNames = ["../../etc/passwd", "/etc/passwd", "..\\..\\x", "..%2F..%2Fetc%2Fpasswd", ".."];
    for (const rawName of multipartNames) {
      const form = new FormData();
      form.append("file", new File([text], rawName, { type: "text/plain" }));
      const response = await fetch(`${h.base}/v1/attachments`, { method: "POST", body: form });
      expect(response.status).toBe(201);
      const attachment = ((await response.json()) as { attachment: { filename: string } }).attachment;
      expect(["passwd", "x", "file"]).toContain(attachment.filename);
    }
    for (const file of storedFiles(h)) {
      expect(file).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
    }
    expect(storedFiles(h)).toHaveLength(names.length + multipartNames.length);
  });

  test("multipart validation errors", async () => {
    const h = await harness();
    const post = (form: FormData, query = ""): Promise<Response> =>
      fetch(`${h.base}/v1/attachments${query}`, { method: "POST", body: form });

    const missing = new FormData();
    missing.append("chatId", h.chat.id);
    expect((await post(missing)).status).toBe(400);

    const twoFiles = new FormData();
    twoFiles.append("file", new File(["a"], "a.txt"));
    twoFiles.append("file", new File(["b"], "b.txt"));
    expect((await post(twoFiles)).status).toBe(400);

    const stringFile = new FormData();
    stringFile.append("file", "not a file");
    expect((await post(stringFile)).status).toBe(400);

    const unknownField = new FormData();
    unknownField.append("file", new File(["a"], "a.txt"));
    unknownField.append("extra", "x");
    expect((await post(unknownField)).status).toBe(400);

    const duplicateChat = new FormData();
    duplicateChat.append("file", new File(["a"], "a.txt"));
    duplicateChat.append("chatId", h.chat.id);
    duplicateChat.append("chatId", h.chat.id);
    expect((await post(duplicateChat)).status).toBe(400);

    const unknownChat = new FormData();
    unknownChat.append("file", new File(["a"], "a.txt"));
    unknownChat.append("chatId", "missing");
    expect((await post(unknownChat)).status).toBe(404);

    const otherChatResponse = await fetch(`${h.base}/v1/chats`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ botId: h.bot.id, title: "other" }),
    });
    const otherChat = ((await otherChatResponse.json()) as { chat: Chat }).chat;
    const conflict = new FormData();
    conflict.append("file", new File(["a"], "a.txt"));
    conflict.append("chatId", h.chat.id);
    expect((await post(conflict, `?chatId=${otherChat.id}`)).status).toBe(400);

    const malformed = await fetch(`${h.base}/v1/attachments`, {
      method: "POST",
      headers: { "Content-Type": "multipart/form-data; boundary=abc" },
      body: "not multipart at all",
    });
    expect(malformed.status).toBe(400);
    const malformedBody = await malformed.json() as { error: string };
    expect(malformedBody.error).toBe("invalid_request");

    expect(storedFiles(h)).toHaveLength(0);
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM attachments").get()?.n).toBe(0);
  });

  test("query chatId is checked before reading the body", async () => {
    const h = await harness([], { maxBytes: 32 });
    const response = await h.app.fetch(
      new Request(`${h.base}/v1/attachments?chatId=missing`, {
        method: "POST",
        headers: {
          "Content-Type": "text/plain",
          "X-Filename": "x.txt",
          "Content-Length": "100",
        },
        body: new Uint8Array(100),
      }),
    );
    expect(response.status).toBe(404);
  });
});

describe("attachments API limits", () => {
  test("accepts exactly the limit and rejects over it with JSON 413", async () => {
    const h = await harness([], { maxBytes: 32 });
    const text = new TextEncoder().encode("x".repeat(32));
    const accepted = await uploadRaw(h, text, { "Content-Type": "text/plain", "X-Filename": "ok.txt" });
    expect(accepted.status).toBe(201);

    const over = new TextEncoder().encode("x".repeat(33));
    const rejected = await uploadRaw(h, over, { "Content-Type": "text/plain", "X-Filename": "big.txt" });
    expect(rejected.status).toBe(413);
    const rejectedBody = (await rejected.json()) as { error: string; message: string };
    expect(rejectedBody.error).toBe("payload_too_large");
    expect(rejectedBody.message).toContain("32");

    const form = new FormData();
    form.append("file", new File([text], "ok.txt", { type: "text/plain" }));
    const multipartAccepted = await fetch(`${h.base}/v1/attachments`, { method: "POST", body: form });
    expect(multipartAccepted.status).toBe(201);

    const bigForm = new FormData();
    bigForm.append("file", new File([over], "big.txt", { type: "text/plain" }));
    const multipartRejected = await fetch(`${h.base}/v1/attachments`, { method: "POST", body: bigForm });
    expect(multipartRejected.status).toBe(413);
    expect(((await multipartRejected.json()) as { error: string }).error).toBe("payload_too_large");

    expect(storedFiles(h)).toHaveLength(2);
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM attachments").get()?.n).toBe(2);
  });

  test("413 by declared length and by chunked actual size without Content-Length", async () => {
    const h = await harness([], { maxBytes: 32 });
    const declared = new Request(`${h.base}/v1/attachments`, {
      method: "POST",
      headers: {
        "Content-Type": "text/plain",
        "X-Filename": "big.txt",
        "Content-Length": "33",
      },
      body: new TextEncoder().encode("x"),
    });
    const declaredResponse = await h.app.fetch(declared);
    expect(declaredResponse.status).toBe(413);
    expect(((await declaredResponse.json()) as { error: string }).error).toBe("payload_too_large");

    const chunk = new TextEncoder().encode("x".repeat(20));
    const chunked = await chunkedFetch(
      `${h.base}/v1/attachments`,
      { "Content-Type": "text/plain", "X-Filename": "big.txt" },
      [chunk, chunk],
    );
    expect(chunked.status).toBe(413);
    expect(((await chunked.json()) as { error: string }).error).toBe("payload_too_large");

    const exactChunked = await chunkedFetch(
      `${h.base}/v1/attachments`,
      { "Content-Type": "text/plain", "X-Filename": "ok.txt" },
      [new TextEncoder().encode("x".repeat(16)), new TextEncoder().encode("x".repeat(16))],
    );
    expect(exactChunked.status).toBe(201);

    const boundary = "boundary123";
    const overBody = multipartBody(boundary, [
      `Content-Disposition: form-data; name="file"; filename="big.txt"\r\nContent-Type: text/plain\r\n\r\n${"x".repeat(33)}`,
    ]);
    const multipartChunked = await chunkedFetch(
      `${h.base}/v1/attachments`,
      { "Content-Type": `multipart/form-data; boundary=${boundary}` },
      [new TextEncoder().encode(overBody.slice(0, 10)), new TextEncoder().encode(overBody.slice(10))],
    );
    expect(multipartChunked.status).toBe(413);
    expect(((await multipartChunked.json()) as { error: string }).error).toBe("payload_too_large");

    expect(storedFiles(h)).toHaveLength(1);
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM attachments").get()?.n).toBe(1);
  });

  test("empty uploads are rejected and leave nothing behind", async () => {
    const h = await harness();
    const raw = await uploadRaw(h, new Uint8Array(0), { "X-Filename": "empty.txt" });
    expect(raw.status).toBe(400);
    expect(await raw.json()).toEqual({ error: "invalid_request", message: "The file is empty." });

    const form = new FormData();
    form.append("file", new File([], "empty.txt", { type: "text/plain" }));
    const multipart = await fetch(`${h.base}/v1/attachments`, { method: "POST", body: form });
    expect(multipart.status).toBe(400);
    expect(await multipart.json()).toEqual({ error: "invalid_request", message: "The file is empty." });
    expect(storedFiles(h)).toHaveLength(0);
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM attachments").get()?.n).toBe(0);
  });

  test("JSON routes still reject over 1 MiB, including chunked bodies", async () => {
    const h = await harness();
    const big = JSON.stringify({ name: "x".repeat(1024 * 1024 + 10), provider: "mock", model: "m" });
    const normal = await fetch(`${h.base}/v1/bots`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: big,
    });
    expect(normal.status).toBe(413);
    expect(((await normal.json()) as { error: string }).error).toBe("payload_too_large");

    const chunked = await chunkedFetch(
      `${h.base}/v1/bots`,
      { "Content-Type": "application/json" },
      [new TextEncoder().encode(big.slice(0, 500_000)), new TextEncoder().encode(big.slice(500_000))],
    );
    expect(chunked.status).toBe(413);
    expect(((await chunked.json()) as { error: string }).error).toBe("payload_too_large");
  });
});

describe("attachments API download and delete", () => {
  test("GET returns exact bytes and headers over a real server", async () => {
    const h = await harness();
    const bytes = new TextEncoder().encode("bonjour le monde");
    const filename = 'we"ird\r\né.txt';
    const uploaded = await uploadBytes(h, bytes, { filename, contentType: "text/plain" });
    const response = await fetch(`${h.base}/v1/attachments/${uploaded.id}`);
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/plain");
    expect(response.headers.get("content-length")).toBe(String(bytes.length));
    expect(response.headers.get("x-content-type-options")).toBe("nosniff");
    const disposition = response.headers.get("content-disposition") ?? "";
    expect(disposition.startsWith("attachment; ")).toBe(true);
    expect(disposition).toContain(`filename="we_ird_`);
    expect(disposition).toContain("filename*=UTF-8''");
    expect(disposition).not.toContain("\r");
    expect(disposition).not.toContain("\n");
    expect(new Uint8Array(await response.arrayBuffer())).toEqual(bytes);

    const rawHead = (await rawHttpHead(h.base, `/v1/attachments/${uploaded.id}`)).split("\r\n\r\n")[0] ?? "";
    const lengthLines = rawHead
      .split("\r\n")
      .filter((line) => line.toLowerCase().startsWith("content-length:"));
    expect(lengthLines.map((line) => line.toLowerCase())).toEqual([`content-length: ${bytes.length}`]);

    const image = await uploadBytes(h, PNG, { filename: "cat.png", contentType: "image/png" });
    const imageResponse = await fetch(`${h.base}/v1/attachments/${image.id}`);
    expect(imageResponse.status).toBe(200);
    expect(imageResponse.headers.get("content-type")).toBe("image/png");
    expect(imageResponse.headers.get("content-disposition")?.startsWith("inline; ")).toBe(true);
    expect(new Uint8Array(await imageResponse.arrayBuffer())).toEqual(PNG);
  });

  test("GET is 404 when the row, file or path is missing or tampered", async () => {
    const h = await harness();
    const missing = await fetch(`${h.base}/v1/attachments/missing`);
    expect(missing.status).toBe(404);

    const bytes = new TextEncoder().encode("hello");
    const uploaded = await uploadBytes(h, bytes, { filename: "x.txt", contentType: "text/plain" });
    const stored = storedFiles(h)[0] ?? "";
    unlinkSync(join(attachmentDir(h), stored));
    expect((await fetch(`${h.base}/v1/attachments/${uploaded.id}`)).status).toBe(404);

    const outside = join(h.dir, "outside.txt");
    writeFileSync(outside, "outside secret");
    const now = new Date().toISOString();
    h.db.run(
      "INSERT INTO attachments (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at) VALUES (?, NULL, NULL, ?, ?, ?, ?, ?, ?)",
      ["tampered", "../outside.txt", "text/plain", 13, "aa", "../outside.txt", now],
    );
    expect((await fetch(`${h.base}/v1/attachments/tampered`)).status).toBe(404);
    expect(await Bun.file(outside).text()).toBe("outside secret");
    expect((await fetch(`${h.base}/v1/attachments/tampered`, { method: "DELETE" })).status).toBe(204);
    expect(existsSync(outside)).toBe(true);

    const taps = join(h.dir, "taps.sqlite");
    writeFileSync(taps, "database bytes");
    h.db.run(
      "INSERT INTO attachments (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at) VALUES (?, NULL, NULL, ?, ?, ?, ?, ?, ?)",
      ["tampered-sqlite", "taps.sqlite", "application/octet-stream", 14, "bb", "../taps.sqlite", now],
    );
    expect((await fetch(`${h.base}/v1/attachments/tampered-sqlite`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/attachments/tampered-sqlite`, { method: "DELETE" })).status).toBe(204);
    expect(existsSync(taps)).toBe(true);
    expect(await Bun.file(taps).text()).toBe("database bytes");
  });

  test("DELETE removes the file and row, handles missing files, and refuses linked attachments", async () => {
    const h = await harness([{ events: sendMessageCall("ok") }]);
    const bytes = new TextEncoder().encode("hello");
    const first = await uploadBytes(h, bytes, { filename: "x.txt", contentType: "text/plain" });
    const stored = storedFiles(h)[0] ?? "";
    const removed = await fetch(`${h.base}/v1/attachments/${first.id}`, { method: "DELETE" });
    expect(removed.status).toBe(204);
    expect(existsSync(join(attachmentDir(h), stored))).toBe(false);
    expect(attachments.getAttachment(h.db, first.id)).toBeNull();
    expect((await fetch(`${h.base}/v1/attachments/${first.id}`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/attachments/missing`, { method: "DELETE" })).status).toBe(404);

    const second = await uploadBytes(h, bytes, { filename: "y.txt", contentType: "text/plain" });
    for (const file of storedFiles(h)) unlinkSync(join(attachmentDir(h), file));
    const missingFileDelete = await fetch(`${h.base}/v1/attachments/${second.id}`, { method: "DELETE" });
    expect(missingFileDelete.status).toBe(204);
    expect(attachments.getAttachment(h.db, second.id)).toBeNull();

    const linked = await uploadBytes(h, bytes, { filename: "z.txt", contentType: "text/plain", query: `?chatId=${h.chat.id}` });
    const response = await sendMessage(h, { text: "use it", attachmentIds: [linked.id] });
    expect(response.status).toBe(200);
    await response.text();
    const refused = await fetch(`${h.base}/v1/attachments/${linked.id}`, { method: "DELETE" });
    expect(refused.status).toBe(409);
    expect(await refused.json()).toEqual({
      error: "attachment_in_use",
      message: "The attachment belongs to a message.",
    });
    expect(attachments.getAttachment(h.db, linked.id)).not.toBeNull();
    expect(storedFiles(h)).toHaveLength(1);
  });

  test("wrong methods get 405 with Allow, and a missing attachment store gives 404", async () => {
    const h = await harness();
    const collectionGet = await fetch(`${h.base}/v1/attachments`);
    expect(collectionGet.status).toBe(405);
    expect(collectionGet.headers.get("allow")).toBe("POST");
    const collectionDelete = await fetch(`${h.base}/v1/attachments`, { method: "DELETE" });
    expect(collectionDelete.status).toBe(405);
    expect(collectionDelete.headers.get("allow")).toBe("POST");

    const itemPut = await fetch(`${h.base}/v1/attachments/any`, { method: "PUT" });
    expect(itemPut.status).toBe(405);
    expect(itemPut.headers.get("allow")).toBe("GET, DELETE");
    const itemPatch = await fetch(`${h.base}/v1/attachments/any`, { method: "PATCH" });
    expect(itemPatch.status).toBe(405);
    expect(itemPatch.headers.get("allow")).toBe("GET, DELETE");

    const off = await harness([], { withAttachments: false });
    expect((await fetch(`${off.base}/v1/attachments`, { method: "POST" })).status).toBe(404);
    expect((await fetch(`${off.base}/v1/attachments`)).status).toBe(404);
    expect((await fetch(`${off.base}/v1/attachments/any`)).status).toBe(404);
    expect((await fetch(`${off.base}/v1/attachments/any`, { method: "DELETE" })).status).toBe(404);
    expect((await fetch(`${off.base}/v1/attachments/${off.chat.id}`)).status).toBe(404);
  });
});

describe("sending messages with attachments", () => {
  test("stores and returns blocks in order, links attachments and lists them", async () => {
    const h = await harness([{ events: sendMessageCall("got it") }]);
    const textBytes = new TextEncoder().encode("read me");
    const file = await uploadBytes(h, textBytes, { filename: "notes.txt", contentType: "text/plain", query: `?chatId=${h.chat.id}` });
    const image = await uploadBytes(h, PNG, { filename: "cat.png", contentType: "image/png", query: `?chatId=${h.chat.id}` });

    const response = await sendMessage(h, { text: " look ", attachmentIds: [file.id, image.id] });
    expect(response.status).toBe(200);
    await response.text();

    const history = (await (await listMessages(h)).json()) as {
      messages: Array<{ id: string; turnId: string; role: string; blocks: unknown[] }>;
    };
    expect(history.messages).toHaveLength(2);
    const userMessage = history.messages[0];
    expect(userMessage?.role).toBe("user");
    expect(userMessage?.blocks).toEqual([
      { type: "text", text: " look " },
      { type: "file", attachmentId: file.id, mimeType: "text/plain", filename: "notes.txt", sizeBytes: textBytes.length },
      { type: "image", attachmentId: image.id, mimeType: "image/png", filename: "cat.png", sizeBytes: PNG.length },
    ]);
    expect(attachments.getAttachment(h.db, file.id)?.chatId).toBe(h.chat.id);
    expect(attachments.getAttachment(h.db, file.id)?.messageId).toBe(userMessage?.id ?? null);
    expect(attachments.getAttachment(h.db, image.id)?.messageId).toBe(userMessage?.id ?? null);
  });

  test("attachment-only and blank text messages have no text block", async () => {
    const h = await harness([
      { events: sendMessageCall("one") },
      { events: sendMessageCall("two") },
      { events: sendMessageCall("three") },
    ]);
    const first = await uploadBytes(h, PNG, { filename: "one.png", contentType: "image/png" });
    const second = await uploadBytes(h, PNG, { filename: "two.png", contentType: "image/png" });
    const third = await uploadBytes(h, PNG, { filename: "three.png", contentType: "image/png" });

    const noText = await sendMessage(h, { attachmentIds: [first.id] });
    expect(noText.status).toBe(200);
    await noText.text();
    const blank = await sendMessage(h, { text: "   ", attachmentIds: [second.id] });
    expect(blank.status).toBe(200);
    await blank.text();
    const emptyText = await sendMessage(h, { text: "", attachmentIds: [third.id] });
    expect(emptyText.status).toBe(200);
    await emptyText.text();

    const history = (await (await listMessages(h)).json()) as {
      messages: Array<{ role: string; blocks: Array<{ type: string }> }>;
    };
    const users = history.messages.filter((message) => message.role === "user");
    expect(users).toHaveLength(3);
    for (const user of users) {
      expect(user.blocks).toHaveLength(1);
      expect(user.blocks[0]?.type).toBe("image");
    }
  });

  test("text-only messages keep the old rules", async () => {
    const h = await harness([{ events: sendMessageCall("ok") }]);
    const missing = await sendMessage(h, {});
    expect(missing.status).toBe(400);
    const blank = await sendMessage(h, { text: "   " });
    expect(blank.status).toBe(400);
    const emptyIds = await sendMessage(h, { text: "hi", attachmentIds: [] });
    expect(emptyIds.status).toBe(200);
    await emptyIds.text();
    const history = (await (await listMessages(h)).json()) as {
      messages: Array<{ blocks: unknown[] }>;
    };
    expect(history.messages[0]?.blocks).toEqual([{ type: "text", text: "hi" }]);
  });

  test("rejects bad attachment lists and foreign or used attachments without storing a turn", async () => {
    const h = await harness([{ events: sendMessageCall("ok") }]);
    const otherChatResponse = await fetch(`${h.base}/v1/chats`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ botId: h.bot.id, title: "other" }),
    });
    const otherChat = ((await otherChatResponse.json()) as { chat: Chat }).chat;
    const foreign = await uploadBytes(h, PNG, { filename: "foreign.png", contentType: "image/png", query: `?chatId=${otherChat.id}` });
    const own = await uploadBytes(h, PNG, { filename: "own.png", contentType: "image/png" });
    const countBefore = () => ({
      turns: h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM turns").get()?.n,
      messages: h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM messages").get()?.n,
    });
    const before = countBefore();

    const unknown = await sendMessage(h, { attachmentIds: ["missing-id"] });
    expect(unknown.status).toBe(404);
    expect(await unknown.json()).toEqual({ error: "not_found", message: 'Unknown attachment "missing-id".' });

    const foreignResponse = await sendMessage(h, { attachmentIds: [foreign.id] });
    expect(foreignResponse.status).toBe(400);
    expect(await foreignResponse.json()).toEqual({
      error: "invalid_request",
      message: "An attachment belongs to another chat.",
    });

    const badBodies: unknown[] = [
      { attachmentIds: "x" },
      { attachmentIds: 1 },
      { attachmentIds: {} },
      { attachmentIds: [1] },
      { attachmentIds: [" "] },
      { attachmentIds: [own.id, own.id] },
      { attachmentIds: Array.from({ length: 11 }, (_, index) => `id-${index}`) },
      { text: 42, attachmentIds: [own.id] },
      { text: "x".repeat(32_001), attachmentIds: [own.id] },
    ];
    for (const body of badBodies) {
      const response = await sendMessage(h, body);
      expect(response.status).toBe(400);
    }
    expect(countBefore()).toEqual(before);

    const used = await sendMessage(h, { text: "first", attachmentIds: [own.id] });
    expect(used.status).toBe(200);
    await used.text();
    const afterUse = countBefore();
    const reuse = await sendMessage(h, { text: "second", attachmentIds: [own.id] });
    expect(reuse.status).toBe(400);
    expect(await reuse.json()).toEqual({
      error: "invalid_request",
      message: "An attachment is already used in a message.",
    });
    expect(countBefore()).toEqual(afterUse);

    const stillWorks = await sendMessage(h, { text: "plain" });
    expect(stillWorks.status).toBe(200);
    await stillWorks.text();
  });

  test("without an attachment store, attachment ids are answered as unknown", async () => {
    const h = await harness([], { withAttachments: false });
    const response = await sendMessage(h, { attachmentIds: ["some-id"] });
    expect(response.status).toBe(404);
    expect(await response.json()).toEqual({ error: "not_found", message: 'Unknown attachment "some-id".' });
  });
});

describe("post-media SSE stream hardening", () => {
  test("a large JPEG upload followed on the same keep-alive socket by an SSE message completes", async () => {
    const gate = new Promise<void>((resolve) => setTimeout(resolve, 300));
    const h = await harness([{ gate, events: sendMessageCall("Done with the photo.") }], {
      maxBytes: 3 * 1024 * 1024,
    });
    const agent = new Agent({ keepAlive: true, maxSockets: 1 });
    try {
      const jpeg = new Uint8Array(2 * 1024 * 1024 + 128).fill(0x61);
      jpeg.set([0xff, 0xd8, 0xff, 0xe0], 0);
      const boundary = "tapskeepaliveboundary";
      const prefix = Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="Photo.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`,
      );
      const suffix = Buffer.from(`\r\n--${boundary}--\r\n`);
      const multipart = Buffer.concat([prefix, Buffer.from(jpeg), suffix]);

      const uploaded = await agentRequest(agent, `${h.base}/v1/attachments?chatId=${h.chat.id}`, {
        method: "POST",
        headers: { "Content-Type": `multipart/form-data; boundary=${boundary}` },
        body: multipart,
      });
      expect(uploaded.status).toBe(201);
      const uploadedBody = JSON.parse(uploaded.body) as {
        attachment: { id: string; filename: string; mimeType: string; sizeBytes: number };
      };
      expect(uploadedBody.attachment.filename).toBe("Photo.jpg");
      expect(uploadedBody.attachment.mimeType).toBe("image/jpeg");
      expect(uploadedBody.attachment.sizeBytes).toBe(jpeg.length);

      const message = await agentRequest(agent, `${h.base}/v1/chats/${h.chat.id}/messages`, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "text/event-stream" },
        body: JSON.stringify({ text: "look", attachmentIds: [uploadedBody.attachment.id] }),
      });
      expect(message.reusedSocket).toBe(true);
      expect(message.status).toBe(200);
      expect(message.body).toContain("event: turn.completed");
      expect(message.body).not.toContain("event: turn.failed");
      expect(message.body).not.toContain('"status":"aborted"');
      const turn = h.db.query<{ status: string }, []>("SELECT status FROM turns").get();
      expect(turn?.status).toBe("completed");
    } finally {
      agent.destroy();
    }
  });

  test("createTurnStream calls onClose once on completion and on cancellation", async () => {
    let completedCloses = 0;
    const completed = createTurnStream({
      onClose: () => {
        completedCloses += 1;
      },
    });
    completed.emit({ type: "turn.completed", turnId: "turn-1" });
    expect(completedCloses).toBe(1);
    completed.dispose();
    expect(completedCloses).toBe(1);

    let failedCloses = 0;
    const failed = createTurnStream({
      onClose: () => {
        failedCloses += 1;
      },
    });
    failed.emit({
      type: "turn.failed",
      turnId: "turn-2",
      error: { code: "provider_rejected", message: "The provider's command failed." },
    });
    expect(failedCloses).toBe(1);
    failed.dispose();
    expect(failedCloses).toBe(1);

    let cancelCloses = 0;
    let cancels = 0;
    const canceled = createTurnStream({
      onCancel: () => {
        cancels += 1;
      },
      onClose: () => {
        cancelCloses += 1;
      },
    });
    expect(canceled.response.body).not.toBeNull();
    await canceled.response.body?.cancel();
    expect(cancels).toBe(1);
    expect(cancelCloses).toBe(1);
    canceled.dispose();
    expect(cancelCloses).toBe(1);
  });
});
