import type { Database } from "bun:sqlite";
import { closeSync, mkdtempSync, openSync, readSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  createHotBackup,
  formatBackupTimestamp,
  getDatabaseStatus,
  type BackupMetadata,
} from "../db/backup.ts";
import { authorizeToken } from "./admin-auth.ts";
import { ApiError } from "./errors.ts";

export interface BackupRouteDeps {
  readonly db: Database;
  readonly adminToken?: string | undefined;
  readonly tempRootDir?: string | undefined;
  readonly now?: (() => Date) | undefined;
}

const STREAM_CHUNK_BYTES = 64 * 1024;

export function getBackupStatusResponse(request: Request, deps: BackupRouteDeps): Response {
  authorizeToken(request, deps.adminToken, "This server needs an admin token to view backup status.");
  return Response.json(getDatabaseStatus(deps.db), { headers: { "Cache-Control": "no-store" } });
}

export async function createBackupResponse(request: Request, deps: BackupRouteDeps): Promise<Response> {
  authorizeToken(request, deps.adminToken, "This server needs an admin token to create a database backup.");
  const tempDir = mkdtempSync(join(deps.tempRootDir ?? tmpdir(), "taps-backup-"));
  const snapshotPath = join(tempDir, "snapshot.sqlite");

  let meta: BackupMetadata;
  try {
    meta = createHotBackup(deps.db, snapshotPath, { now: deps.now });
  } catch {
    rmSync(tempDir, { recursive: true, force: true });
    throw new ApiError(500, "backup_failed", "Failed to create database backup.");
  }

  const filename = `taps-backup-${formatBackupTimestamp(new Date(meta.createdAt))}.sqlite`;
  let fd: number | null = null;
  let cleaned = false;

  function cleanup(): void {
    if (cleaned) return;
    cleaned = true;
    request.signal.removeEventListener("abort", onAbort);
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close errors while cleaning up.
      }
      fd = null;
    }
    rmSync(tempDir, { recursive: true, force: true });
  }

  function onAbort(): void {
    cleanup();
  }

  try {
    fd = openSync(snapshotPath, "r");
  } catch {
    cleanup();
    throw new ApiError(500, "backup_failed", "Failed to create database backup.");
  }

  if (request.signal.aborted) {
    cleanup();
  } else {
    request.signal.addEventListener("abort", onAbort, { once: true });
  }

  const stream = new ReadableStream<Uint8Array>({
    pull(controller) {
      try {
        if (fd === null) {
          cleanup();
          controller.close();
          return;
        }
        const chunk = Buffer.alloc(STREAM_CHUNK_BYTES);
        const bytesRead = readSync(fd, chunk, 0, chunk.length, null);
        if (bytesRead === 0) {
          cleanup();
          controller.close();
          return;
        }
        controller.enqueue(new Uint8Array(chunk.buffer, chunk.byteOffset, bytesRead));
      } catch (error) {
        cleanup();
        controller.error(error);
      }
    },
    cancel() {
      cleanup();
    },
  });

  return new Response(stream, {
    headers: {
      "Content-Type": "application/vnd.sqlite3",
      "Content-Disposition": `attachment; filename="${filename}"`,
      "Content-Length": String(meta.sizeBytes),
      "Cache-Control": "no-store",
      "X-Taps-Schema-Version": String(meta.schemaVersion),
      "X-Taps-Backup-SHA256": meta.sha256,
    },
  });
}
