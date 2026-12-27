import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import { Database } from "bun:sqlite";
import { createHash } from "node:crypto";
import {
  copyFileSync,
  existsSync,
  linkSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
  symlinkSync,
  truncateSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createApp, type App } from "../src/app.ts";
import { createBackupResponse } from "../src/api/backup.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import {
  BackupError,
  createHotBackup,
  formatBackupTimestamp,
  getDatabaseStatus,
  restoreBackupFile,
  sha256File,
  verifyBackupFile,
  type BackupErrorCode,
  type DatabaseStatus,
  type RestoreStep,
} from "../src/db/backup.ts";
import { openDatabase, SCHEMA_VERSION } from "../src/db/database.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";

const SERVER_DIR = join(import.meta.dir, "..");
const NOW_ISO = "2026-01-01T00:00:00.000Z";

const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "taps-backup-test-"));
  tempDirs.push(dir);
  return dir;
}

function insertBotAndChat(db: Database, suffix: string): { botId: string; chatId: string } {
  const botId = `bot_${suffix}`;
  const chatId = `chat_${suffix}`;
  db.run(
    "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, '', 'mock', 'm', ?, ?)",
    [botId, `Bot ${suffix}`, NOW_ISO, NOW_ISO],
  );
  db.run(
    "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
    [chatId, botId, `Chat ${suffix}`, NOW_ISO, NOW_ISO],
  );
  return { botId, chatId };
}

function makeSeededBackup(
  dir: string,
  suffix: string,
  title: string,
): { backupPath: string; botId: string; chatId: string } {
  const sourcePath = join(dir, `source-${suffix}.sqlite`);
  const db = openDatabase(sourcePath);
  try {
    const ids = insertBotAndChat(db, suffix);
    db.run("UPDATE chats SET title = ? WHERE id = ?", [title, ids.chatId]);
    const backupPath = join(dir, `backup-${suffix}.sqlite`);
    createHotBackup(db, backupPath);
    return { backupPath, ...ids };
  } finally {
    db.close();
  }
}

function makeTargetDb(dir: string, suffix: string, title: string): string {
  const targetPath = join(dir, `target-${suffix}.sqlite`);
  const db = openDatabase(targetPath);
  try {
    const ids = insertBotAndChat(db, suffix);
    db.run("UPDATE chats SET title = ? WHERE id = ?", [title, ids.chatId]);
  } finally {
    db.close();
  }
  return targetPath;
}

interface WalOnlyTarget {
  readonly targetPath: string;
  close(): void;
}

function makeWalOnlyTarget(dir: string, suffix: string, oldTitle: string, walTitle: string): WalOnlyTarget {
  const targetPath = join(dir, `target-${suffix}.sqlite`);
  const setup = openDatabase(targetPath);
  let chatId: string;
  try {
    const ids = insertBotAndChat(setup, suffix);
    chatId = ids.chatId;
    setup.run("UPDATE chats SET title = ? WHERE id = ?", [oldTitle, chatId]);
  } finally {
    setup.close();
  }
  const reader = new Database(targetPath, { strict: true });
  reader.run("PRAGMA busy_timeout = 1000");
  reader.run("BEGIN");
  reader.query<{ count: number }, []>("SELECT COUNT(*) AS count FROM chats").get();
  const writer = openDatabase(targetPath);
  try {
    writer.run("UPDATE chats SET title = ? WHERE id = ?", [walTitle, chatId]);
  } finally {
    writer.close();
  }
  return { targetPath, close: () => reader.close() };
}

function restoreWorkDirs(dir: string): string[] {
  return readdirSync(dir).filter((name) => name.includes(".restore-"));
}

function preRestoreFiles(dir: string): string[] {
  return readdirSync(dir).filter((name) => name.includes(".pre-restore-"));
}

function expectBackupError(fn: () => unknown, code: BackupErrorCode): BackupError {
  let caught: unknown;
  try {
    fn();
  } catch (error) {
    caught = error;
  }
  expect(caught).toBeInstanceOf(BackupError);
  const error = caught as BackupError;
  expect(error.code).toBe(code);
  return error;
}

function chatTitles(db: Database): string[] {
  return db
    .query<{ title: string }, []>("SELECT title FROM chats ORDER BY title")
    .all()
    .map((row) => row.title);
}

interface HttpHarness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly dir: string;
  readonly dbPath: string;
  close(): Promise<void>;
}

const harnesses: HttpHarness[] = [];

async function startHttpHarness(
  options: { adminToken?: string; readonly?: boolean } = {},
): Promise<HttpHarness> {
  const dir = makeTempDir();
  const dbPath = join(dir, "taps.sqlite");
  const db = openDatabase(dbPath);
  const app = createApp({
    db,
    providers: new ProviderRegistry([]),
    providerManagement: {
      ...(options.adminToken === undefined ? {} : { adminToken: options.adminToken }),
      ...(options.readonly === undefined ? {} : { readonly: options.readonly }),
    },
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  let closed = false;
  const close = async (): Promise<void> => {
    if (closed) return;
    closed = true;
    await app.shutdown().catch(() => {});
    await server.stop(true);
    try {
      db.close();
    } catch {
      // Already closed.
    }
  };
  const harness: HttpHarness = {
    db,
    app,
    server,
    base: `http://127.0.0.1:${server.port}`,
    dir,
    dbPath,
    close,
  };
  harnesses.push(harness);
  return harness;
}

function cliEnv(dbPath: string): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value === undefined) continue;
    if (key.startsWith("TAPS_")) continue;
    env[key] = value;
  }
  env["TAPS_DB_PATH"] = dbPath;
  return env;
}

function runCli(script: string, args: readonly string[], dbPath: string) {
  return Bun.spawnSync([process.execPath, "run", join(SERVER_DIR, "src", "cli", script), ...args], {
    cwd: SERVER_DIR,
    env: cliEnv(dbPath),
    stdout: "pipe",
    stderr: "pipe",
  });
}

afterEach(async () => {
  for (const harness of harnesses.splice(0)) await harness.close();
  for (const dir of tempDirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

describe("createHotBackup", () => {
  test("snapshots WAL-mode committed writes without blocking a live writer or reader", () => {
    const dir = makeTempDir();
    const dbPath = join(dir, "taps.sqlite");
    const db = openDatabase(dbPath);
    try {
      insertBotAndChat(db, "one");
      const writer = new Database(dbPath, { strict: true });
      const reader = new Database(dbPath, { readonly: true, strict: true });
      try {
        writer.run("PRAGMA busy_timeout = 1000");
        reader.run("PRAGMA busy_timeout = 1000");
        writer.run("BEGIN IMMEDIATE");
        writer.run(
          "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
          ["chat_uncommitted", "bot_one", "Uncommitted", NOW_ISO, NOW_ISO],
        );
        reader.run("BEGIN");
        reader.query<{ count: number }, []>("SELECT COUNT(*) AS count FROM chats").get();

        const firstPath = join(dir, "first.sqlite");
        const first = createHotBackup(db, firstPath);
        expect(first.schemaVersion).toBe(SCHEMA_VERSION);
        const firstSnap = new Database(firstPath, { readonly: true, strict: true });
        try {
          expect(chatTitles(firstSnap)).toEqual(["Chat one"]);
        } finally {
          firstSnap.close();
        }

        writer.run("ROLLBACK");
        writer.run("BEGIN IMMEDIATE");
        writer.run(
          "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
          ["chat_live", "bot_one", "Live commit", NOW_ISO, NOW_ISO],
        );
        writer.run("COMMIT");

        const secondPath = join(dir, "second.sqlite");
        createHotBackup(db, secondPath);
        const secondSnap = new Database(secondPath, { readonly: true, strict: true });
        try {
          expect(chatTitles(secondSnap)).toEqual(["Chat one", "Live commit"]);
        } finally {
          secondSnap.close();
        }
        reader.run("COMMIT");
      } finally {
        try {
          writer.close();
        } finally {
          reader.close();
        }
      }
    } finally {
      db.close();
    }
  });

  test("writes 0600 files with matching SHA-256, protects existing files and supports overwrite", () => {
    const dir = makeTempDir();
    const db = openDatabase(join(dir, "taps.sqlite"));
    try {
      const ids = insertBotAndChat(db, "overwrite");
      const outDir = join(dir, "nested");
      const outPath = join(outDir, "backup.sqlite");
      const fixed = new Date("2026-12-27T19:55:00.000Z");
      const meta = createHotBackup(db, outPath, { now: () => fixed });

      expect(meta.path).toBe(outPath);
      expect(meta.createdAt).toBe(fixed.toISOString());
      expect(meta.schemaVersion).toBe(SCHEMA_VERSION);
      expect(meta.sizeBytes).toBe(statSync(outPath).size);
      expect(meta.sha256).toBe(createHash("sha256").update(readFileSync(outPath)).digest("hex"));
      expect(meta.sha256).toBe(sha256File(outPath));
      expect(statSync(outPath).mode & 0o777).toBe(0o600);
      expect(formatBackupTimestamp(new Date(meta.createdAt))).toBe("20261227T195500Z");

      const firstBytes = readFileSync(outPath);
      expectBackupError(() => createHotBackup(db, outPath), "file_exists");
      expect(readFileSync(outPath).equals(firstBytes)).toBe(true);

      db.run("UPDATE chats SET title = ? WHERE id = ?", ["Changed title", ids.chatId]);
      const overwritten = createHotBackup(db, outPath, { overwrite: true });
      expect(overwritten.sha256).not.toBe(meta.sha256);
      const snap = new Database(outPath, { readonly: true, strict: true });
      try {
        expect(chatTitles(snap)).toEqual(["Changed title"]);
      } finally {
        snap.close();
      }
      expect(readdirSync(outDir)).toEqual(["backup.sqlite"]);
    } finally {
      db.close();
    }
  });

  test("removes temporary files when snapshot verification fails", () => {
    const dir = makeTempDir();
    const db = openDatabase(join(dir, "taps.sqlite"));
    try {
      db.run("PRAGMA foreign_keys = OFF");
      db.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_orphan", "bot_missing", "Orphan", NOW_ISO, NOW_ISO],
      );
      const outDir = join(dir, "out");
      const outPath = join(outDir, "backup.sqlite");
      const error = expectBackupError(() => createHotBackup(db, outPath), "foreign_key_violation");
      expect(error.message).toContain("foreign key");
      expect(existsSync(outPath)).toBe(false);
      expect(readdirSync(outDir)).toEqual([]);
    } finally {
      db.close();
    }
  });

  test("refuses the live database, its sidecars, links and occupied destinations", () => {
    const root = makeTempDir();
    const dataDir = join(root, "data");
    mkdirSync(dataDir, { recursive: true });
    const sourcePath = join(dataDir, "taps.sqlite");
    const db = openDatabase(sourcePath);
    try {
      insertBotAndChat(db, "dest");
      const linkDir = join(root, "data-link");
      symlinkSync(dataDir, linkDir);
      const symlinkPath = join(root, "symlink.sqlite");
      symlinkSync(sourcePath, symlinkPath);
      const hardLinkPath = join(root, "hardlink.sqlite");
      linkSync(sourcePath, hardLinkPath);

      const destinations = [
        sourcePath,
        `${sourcePath}-wal`,
        `${sourcePath}-shm`,
        `${sourcePath}-journal`,
        symlinkPath,
        hardLinkPath,
        join(linkDir, "taps.sqlite"),
      ];
      for (const destination of destinations) {
        expectBackupError(() => createHotBackup(db, destination), "invalid_destination");
        expectBackupError(() => createHotBackup(db, destination, { overwrite: true }), "invalid_destination");
      }

      const snap = new Database(sourcePath, { readonly: true, strict: true });
      try {
        expect(chatTitles(snap)).toEqual(["Chat dest"]);
      } finally {
        snap.close();
      }

      const destPath = join(root, "existing.sqlite");
      createHotBackup(db, destPath);
      const destBytes = readFileSync(destPath);
      writeFileSync(`${destPath}-wal`, Buffer.from("non-empty wal"));
      expectBackupError(() => createHotBackup(db, destPath, { overwrite: true }), "invalid_destination");
      expect(readFileSync(destPath).equals(destBytes)).toBe(true);

      const journalDest = join(root, "journal-existing.sqlite");
      createHotBackup(db, journalDest);
      const journalDestBytes = readFileSync(journalDest);
      writeFileSync(`${journalDest}-journal`, Buffer.from("non-empty journal"));
      expectBackupError(() => createHotBackup(db, journalDest, { overwrite: true }), "invalid_destination");
      expect(readFileSync(journalDest).equals(journalDestBytes)).toBe(true);
    } finally {
      db.close();
    }
  });
});

describe("verifyBackupFile", () => {
  test("accepts a valid Taps backup and returns its metadata", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "valid", "Valid title");
    const result = verifyBackupFile(backupPath);
    expect(result.ok).toBe(true);
    expect(result.path).toBe(backupPath);
    expect(result.schemaVersion).toBe(SCHEMA_VERSION);
    expect(result.sizeBytes).toBe(statSync(backupPath).size);
    expect(result.sha256).toBe(sha256File(backupPath));
    expect(result.integrityCheck).toBe("ok");
    expect(result.foreignKeyViolations).toBe(0);
    expect(result.tables).toContain("schema_migrations");
    expect(result.tables).toContain("managed_providers");
  });

  test("rejects a missing file", () => {
    const dir = makeTempDir();
    expectBackupError(() => verifyBackupFile(join(dir, "missing.sqlite")), "file_not_found");
  });

  test("rejects random non-SQLite bytes", () => {
    const dir = makeTempDir();
    const path = join(dir, "random.bin");
    writeFileSync(path, Buffer.from("this is definitely not a sqlite database".repeat(20)));
    expectBackupError(() => verifyBackupFile(path), "invalid_sqlite");
  });

  test("rejects a corrupt SQLite file", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "corrupt", "Corrupt title");
    const corruptPath = join(dir, "corrupt.sqlite");
    copyFileSync(backupPath, corruptPath);
    truncateSync(corruptPath, 150);
    expectBackupError(() => verifyBackupFile(corruptPath), "corrupt_database");
  });

  test("rejects a valid SQLite database that is missing Taps tables", () => {
    const dir = makeTempDir();
    const path = join(dir, "foreign.sqlite");
    const db = new Database(path, { create: true, strict: true });
    db.run("CREATE TABLE only_one (id INTEGER PRIMARY KEY)");
    db.close();
    expectBackupError(() => verifyBackupFile(path), "missing_tables");
  });

  test("rejects a backup with a foreign key violation", () => {
    const dir = makeTempDir();
    const sourcePath = join(dir, "source.sqlite");
    const outPath = join(dir, "fk.sqlite");
    const db = openDatabase(sourcePath);
    try {
      db.run("PRAGMA foreign_keys = OFF");
      db.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_orphan", "bot_missing", "Orphan", NOW_ISO, NOW_ISO],
      );
      db.query("VACUUM INTO ?").run(outPath);
    } finally {
      db.close();
    }
    expectBackupError(() => verifyBackupFile(outPath), "foreign_key_violation");
  });

  test("rejects a future schema version unless it is explicitly supported", () => {
    const dir = makeTempDir();
    const sourcePath = join(dir, "source.sqlite");
    const outPath = join(dir, "future.sqlite");
    const db = openDatabase(sourcePath);
    try {
      db.run("INSERT INTO schema_migrations (version) VALUES (?)", [SCHEMA_VERSION + 1]);
      db.query("VACUUM INTO ?").run(outPath);
    } finally {
      db.close();
    }
    const error = expectBackupError(() => verifyBackupFile(outPath), "unsupported_schema");
    expect(error.message).toContain("newer than supported version");
    const explicitlySupported = verifyBackupFile(outPath, SCHEMA_VERSION + 1);
    expect(explicitlySupported.schemaVersion).toBe(SCHEMA_VERSION + 1);
  });

  test("rejects a backup with a non-empty WAL or journal beside it", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "incomplete", "Incomplete title");
    writeFileSync(`${backupPath}-wal`, Buffer.from("non-empty wal"));
    const error = expectBackupError(() => verifyBackupFile(backupPath), "incomplete_backup");
    expect(error.message).toContain("not a self-contained snapshot");
    expect(error.message).toContain(`TAPS_DB_PATH=${backupPath} bun run backup -- <new-file>`);

    const journalBackup = makeSeededBackup(dir, "incomplete-journal", "Incomplete journal title");
    writeFileSync(`${journalBackup.backupPath}-journal`, Buffer.from("non-empty journal"));
    expectBackupError(() => verifyBackupFile(journalBackup.backupPath), "incomplete_backup");
  });
});

describe("restoreBackupFile", () => {
  test("swaps atomically with a timestamped 0600 safety backup and cleans stale sidecars", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "new", "Restored title");
    const targetPath = makeTargetDb(dir, "old", "Old title");
    writeFileSync(`${targetPath}-wal`, "");
    writeFileSync(`${targetPath}-shm`, "");
    const fixed = new Date("2026-12-27T20:15:30.000Z");

    const result = restoreBackupFile(backupPath, targetPath, { now: () => fixed });
    const expectedSafety = `${targetPath}.pre-restore-20261227T201530Z.sqlite`;
    expect(result.targetPath).toBe(targetPath);
    expect(result.backupPath).toBe(backupPath);
    expect(result.safetyBackupPath).toBe(expectedSafety);
    expect(result.schemaVersion).toBe(SCHEMA_VERSION);
    expect(result.sha256).toBe(sha256File(backupPath));
    expect(result.sizeBytes).toBe(statSync(backupPath).size);
    expect(existsSync(expectedSafety)).toBe(true);
    expect(statSync(expectedSafety).mode & 0o777).toBe(0o600);
    expect(statSync(targetPath).mode & 0o777).toBe(0o600);
    expect(existsSync(`${targetPath}-wal`)).toBe(false);
    expect(existsSync(`${targetPath}-shm`)).toBe(false);
    expect(readdirSync(dir).some((name) => name.includes(".restore-"))).toBe(false);

    const safety = new Database(expectedSafety, { readonly: true, strict: true });
    try {
      expect(chatTitles(safety)).toEqual(["Old title"]);
    } finally {
      safety.close();
    }
    expect(verifyBackupFile(expectedSafety).ok).toBe(true);

    const restored = new Database(targetPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(restored)).toEqual(["Restored title"]);
    } finally {
      restored.close();
    }
    expect(verifyBackupFile(targetPath).sha256).toBe(result.sha256);
  });

  test("verifies the backup before touching the target", () => {
    const dir = makeTempDir();
    const targetPath = makeTargetDb(dir, "untouched", "Untouched title");
    const bytesBefore = readFileSync(targetPath);
    const badBackup = join(dir, "bad.sqlite");
    writeFileSync(badBackup, Buffer.from("not a sqlite file".repeat(50)));

    expectBackupError(() => restoreBackupFile(badBackup, targetPath), "invalid_sqlite");
    expect(readFileSync(targetPath).equals(bytesBefore)).toBe(true);
    expect(readdirSync(dir).some((name) => name.includes(".pre-restore-"))).toBe(false);
    expect(readdirSync(dir).some((name) => name.includes(".restore-"))).toBe(false);
  });

  test("refuses a locked target without force and succeeds once unlocked", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "new", "Restored after unlock");
    const targetPath = makeTargetDb(dir, "old", "Old locked title");
    const held = openDatabase(targetPath);
    try {
      held.run("BEGIN IMMEDIATE");
      held.run("UPDATE chats SET title = ?", ["Locked writer title"]);
      const error = expectBackupError(() => restoreBackupFile(backupPath, targetPath), "database_locked");
      expect(error.message).toContain("Stop the Taps server before restoring");
      expect(error.message).toContain("--force");
      expect(chatTitles(held)).toEqual(["Locked writer title"]);
      held.run("ROLLBACK");
    } finally {
      held.close();
    }

    restoreBackupFile(backupPath, targetPath);
    const restored = new Database(targetPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(restored)).toEqual(["Restored after unlock"]);
    } finally {
      restored.close();
    }
  });

  test("restores with force while another connection holds a write transaction", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "new", "Forced restore");
    const targetPath = makeTargetDb(dir, "old", "Old forced title");
    const held = openDatabase(targetPath);
    try {
      held.run("BEGIN IMMEDIATE");
      held.run("UPDATE chats SET title = ?", ["Blocked writer title"]);
      const result = restoreBackupFile(backupPath, targetPath, { force: true });
      expect(result.safetyBackupPath).not.toBeNull();
      expect(existsSync(result.safetyBackupPath ?? "")).toBe(true);
      held.run("ROLLBACK");
    } finally {
      held.close();
    }
    const restored = new Database(targetPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(restored)).toEqual(["Forced restore"]);
    } finally {
      restored.close();
    }
  });

  test("restores when the target database does not exist yet", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "new", "Fresh restore");
    const targetPath = join(dir, "missing-parent", "taps.sqlite");
    expect(existsSync(targetPath)).toBe(false);
    const result = restoreBackupFile(backupPath, targetPath);
    expect(result.safetyBackupPath).toBeNull();
    expect(existsSync(targetPath)).toBe(true);
    expect(statSync(targetPath).mode & 0o777).toBe(0o600);
    const restored = new Database(targetPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(restored)).toEqual(["Fresh restore"]);
    } finally {
      restored.close();
    }
  });

  test("adds a suffix when the safety backup path already exists", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "new", "Suffixed safety");
    const targetPath = makeTargetDb(dir, "old", "Old suffixed title");
    const fixed = new Date("2026-12-27T21:00:00.000Z");
    const baseSafety = `${targetPath}.pre-restore-20261227T210000Z.sqlite`;
    writeFileSync(baseSafety, Buffer.from("preexisting file"));

    const result = restoreBackupFile(backupPath, targetPath, { now: () => fixed });
    expect(result.safetyBackupPath).not.toBeNull();
    expect(result.safetyBackupPath).not.toBe(baseSafety);
    expect(result.safetyBackupPath?.startsWith(`${baseSafety}-`)).toBe(true);
    expect(existsSync(result.safetyBackupPath ?? "")).toBe(true);
  });

  test("staging failure leaves WAL-only rows and the WAL intact", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "stagefail", "Should not restore");
    const target = makeWalOnlyTarget(dir, "stagefail", "Old stage title", "WAL only stage title");
    try {
      const walPath = `${target.targetPath}-wal`;
      expect(existsSync(walPath)).toBe(true);
      const originalWal = readFileSync(walPath);
      const error = expectBackupError(
        () =>
          restoreBackupFile(backupPath, target.targetPath, {
            force: true,
            now: () => {
              writeFileSync(backupPath, Buffer.concat([readFileSync(backupPath), Buffer.from("tampered")]));
              return new Date("2026-12-27T20:00:00.000Z");
            },
          }),
        "restore_failed",
      );
      expect(error.message).toContain("checksum mismatch");
      expect(existsSync(walPath)).toBe(true);
      expect(readFileSync(walPath).equals(originalWal)).toBe(true);
      const fresh = new Database(target.targetPath, { readonly: true, strict: true });
      try {
        expect(chatTitles(fresh)).toEqual(["WAL only stage title"]);
      } finally {
        fresh.close();
      }
      expect(restoreWorkDirs(dir)).toEqual([]);
      expect(preRestoreFiles(dir).length).toBe(1);
    } finally {
      target.close();
    }
  });

  test(
    "rolls back every restore step failure and keeps the WAL-only rows",
    () => {
    const steps: RestoreStep[] = ["stage", "preserve_original", "move_sidecars", "publish", "finish"];
    for (const step of steps) {
      const dir = makeTempDir();
      const { backupPath } = makeSeededBackup(dir, `rollback-${step}`, "Rolled back title");
      const target = makeWalOnlyTarget(dir, `rollback-${step}`, `Old ${step}`, `WAL only ${step}`);
      try {
        const walPath = `${target.targetPath}-wal`;
        const originalWal = readFileSync(walPath);
        expectBackupError(
          () =>
            restoreBackupFile(backupPath, target.targetPath, {
              force: true,
              beforeStep: (current) => {
                if (current === step) throw new Error(`injected failure at ${step}`);
              },
            }),
          "restore_failed",
        );
        expect(existsSync(walPath)).toBe(true);
        expect(readFileSync(walPath).equals(originalWal)).toBe(true);
        const fresh = new Database(target.targetPath, { readonly: true, strict: true });
        try {
          expect(chatTitles(fresh)).toEqual([`WAL only ${step}`]);
        } finally {
          fresh.close();
        }
        expect(restoreWorkDirs(dir)).toEqual([]);
        expect(preRestoreFiles(dir).length).toBe(1);
      } finally {
        target.close();
      }
    }
    },
    15000,
  );

  test("keeps the original inode until the publish step and replaces it after success", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "inode", "Inode restored title");
    const targetPath = makeTargetDb(dir, "inode", "Inode old title");
    const originalInode = statSync(targetPath).ino;
    const publishInodes: number[] = [];
    let targetExistedAtPublish = false;
    restoreBackupFile(backupPath, targetPath, {
      beforeStep: (step) => {
        if (step !== "publish") return;
        targetExistedAtPublish = existsSync(targetPath);
        publishInodes.push(statSync(targetPath).ino);
      },
    });
    expect(targetExistedAtPublish).toBe(true);
    expect(publishInodes).toEqual([originalInode]);
    expect(statSync(targetPath).ino).not.toBe(originalInode);
  });

  test("keeps byte-identical raw safety sidecars for a corrupt or zero-length main file", () => {
    {
      const dir = makeTempDir();
      const { backupPath } = makeSeededBackup(dir, "rawcorrupt", "Raw corrupt restored");
      const targetPath = join(dir, "corrupt-target.sqlite");
      const originalMain = Buffer.from("this is a corrupt database file ".repeat(8));
      const originalWal = Buffer.from("original corrupt wal bytes");
      const originalJournal = Buffer.from("original corrupt journal bytes");
      writeFileSync(targetPath, originalMain);
      writeFileSync(`${targetPath}-wal`, originalWal);
      writeFileSync(`${targetPath}-journal`, originalJournal);

      const result = restoreBackupFile(backupPath, targetPath);
      const safetyPath = result.safetyBackupPath ?? "";
      expect(safetyPath).not.toBe("");
      expect(readFileSync(safetyPath).equals(originalMain)).toBe(true);
      expect(readFileSync(`${safetyPath}-wal`).equals(originalWal)).toBe(true);
      expect(readFileSync(`${safetyPath}-journal`).equals(originalJournal)).toBe(true);
      for (const file of [safetyPath, `${safetyPath}-wal`, `${safetyPath}-journal`]) {
        expect(statSync(file).mode & 0o777).toBe(0o600);
      }
      const restored = new Database(targetPath, { readonly: true, strict: true });
      try {
        expect(chatTitles(restored)).toEqual(["Raw corrupt restored"]);
      } finally {
        restored.close();
      }
    }
    {
      const dir = makeTempDir();
      const { backupPath } = makeSeededBackup(dir, "rawzero", "Raw zero restored");
      const targetPath = join(dir, "zero-target.sqlite");
      const originalMain = Buffer.alloc(0);
      const originalWal = Buffer.from("original zero-length wal bytes");
      writeFileSync(targetPath, originalMain);
      writeFileSync(`${targetPath}-wal`, originalWal);

      const result = restoreBackupFile(backupPath, targetPath);
      const safetyPath = result.safetyBackupPath ?? "";
      expect(safetyPath).not.toBe("");
      expect(readFileSync(safetyPath).equals(originalMain)).toBe(true);
      expect(readFileSync(`${safetyPath}-wal`).equals(originalWal)).toBe(true);
      expect(existsSync(`${safetyPath}-journal`)).toBe(false);
      for (const file of [safetyPath, `${safetyPath}-wal`]) {
        expect(statSync(file).mode & 0o777).toBe(0o600);
      }
      const restored = new Database(targetPath, { readonly: true, strict: true });
      try {
        expect(chatTitles(restored)).toEqual(["Raw zero restored"]);
      } finally {
        restored.close();
      }
    }
  });

  test("writes a raw safety set with committed rows when the target is locked with force", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "lockedraw", "Forced locked restored");
    const targetPath = join(dir, "locked-target.sqlite");
    const setup = openDatabase(targetPath);
    let chatId: string;
    try {
      const ids = insertBotAndChat(setup, "lockedraw");
      chatId = ids.chatId;
      setup.run("UPDATE chats SET title = ? WHERE id = ?", ["Old locked title", chatId]);
    } finally {
      setup.close();
    }
    const holder = openDatabase(targetPath);
    try {
      holder.run("PRAGMA locking_mode = EXCLUSIVE");
      holder.run("BEGIN IMMEDIATE");
      holder.run("UPDATE chats SET title = ? WHERE id = ?", ["Committed WAL locked title", chatId]);
      holder.run("COMMIT");

      const result = restoreBackupFile(backupPath, targetPath, { force: true });
      const safetyPath = result.safetyBackupPath ?? "";
      expect(safetyPath).not.toBe("");
      expect(existsSync(`${safetyPath}-wal`)).toBe(true);
      expect(statSync(safetyPath).mode & 0o777).toBe(0o600);
      expect(statSync(`${safetyPath}-wal`).mode & 0o777).toBe(0o600);
      const safety = new Database(safetyPath, { strict: true });
      try {
        expect(chatTitles(safety)).toEqual(["Committed WAL locked title"]);
      } finally {
        safety.close();
      }
    } finally {
      holder.close();
    }
  });

  test("safety backup publish failure leaves no safety files, no work directory and the target intact", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "safetyfail", "Never restored");
    const target = makeWalOnlyTarget(dir, "safetyfail", "Old safety title", "WAL only safety title");
    try {
      const walPath = `${target.targetPath}-wal`;
      const originalTarget = readFileSync(target.targetPath);
      const originalWal = readFileSync(walPath);
      expectBackupError(
        () =>
          restoreBackupFile(backupPath, target.targetPath, {
            force: true,
            beforeStep: (step) => {
              if (step === "safety_publish_main") throw new Error("injected safety failure");
            },
          }),
        "restore_failed",
      );
      expect(preRestoreFiles(dir)).toEqual([]);
      expect(restoreWorkDirs(dir)).toEqual([]);
      expect(readFileSync(target.targetPath).equals(originalTarget)).toBe(true);
      expect(existsSync(walPath)).toBe(true);
      expect(readFileSync(walPath).equals(originalWal)).toBe(true);
      const fresh = new Database(target.targetPath, { readonly: true, strict: true });
      try {
        expect(chatTitles(fresh)).toEqual(["WAL only safety title"]);
      } finally {
        fresh.close();
      }
    } finally {
      target.close();
    }
  });

  test("a failed restore keeps the WAL of a zero-length main file", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "zerofail", "Never restored");
    const targetPath = join(dir, "zero-target.sqlite");
    const wal = Buffer.from("wal bytes beside an empty database");
    writeFileSync(targetPath, "");
    writeFileSync(`${targetPath}-wal`, wal);
    expectBackupError(
      () =>
        restoreBackupFile(backupPath, targetPath, {
          beforeStep: (step) => {
            if (step === "safety_publish_main") throw new Error("injected safety failure");
          },
        }),
      "restore_failed",
    );
    expect(statSync(targetPath).size).toBe(0);
    expect(readFileSync(`${targetPath}-wal`).equals(wal)).toBe(true);
    expect(preRestoreFiles(dir)).toEqual([]);
    expect(restoreWorkDirs(dir)).toEqual([]);
  });

  test("keeps the originals and names their folder when the target cannot be rolled back", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "undofail", "Never restored");
    const target = makeWalOnlyTarget(dir, "undofail", "Old undo title", "WAL only undo title");
    try {
      const error = expectBackupError(
        () =>
          restoreBackupFile(backupPath, target.targetPath, {
            force: true,
            beforeStep: (step) => {
              if (step !== "finish") return;
              // A directory at the target path makes the rollback rename fail.
              rmSync(target.targetPath);
              mkdirSync(target.targetPath);
              throw new Error("injected finish failure");
            },
          }),
        "restore_failed",
      );
      const workDirs = restoreWorkDirs(dir);
      expect(workDirs.length).toBe(1);
      const workDir = join(dir, workDirs[0] ?? "");
      expect(error.message).toContain(workDir);
      expect(existsSync(join(workDir, "old.sqlite"))).toBe(true);
      expect(statSync(join(workDir, "moved-wal")).size).toBeGreaterThan(0);
      expect(existsSync(`${target.targetPath}-wal`)).toBe(false);
      expect(preRestoreFiles(dir).length).toBe(1);
    } finally {
      target.close();
    }
  });

  test("refuses an incomplete backup before touching the target", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "restoreincomplete", "Incomplete restore title");
    const targetPath = makeTargetDb(dir, "restoreincomplete", "Untouched incomplete title");
    const bytesBefore = readFileSync(targetPath);
    writeFileSync(`${backupPath}-wal`, Buffer.from("non-empty wal"));
    expectBackupError(() => restoreBackupFile(backupPath, targetPath), "incomplete_backup");
    expect(readFileSync(targetPath).equals(bytesBefore)).toBe(true);
    expect(preRestoreFiles(dir)).toEqual([]);
    expect(restoreWorkDirs(dir)).toEqual([]);
  });

  test("keeps private permissions with umask 0", () => {
    const previousUmask = process.umask(0);
    try {
      const dir = makeTempDir();
      const { backupPath } = makeSeededBackup(dir, "private", "Private restored title");
      const targetPath = makeTargetDb(dir, "private", "Private old title");
      const hotDir = join(dir, "fresh", "nested");
      const hotPath = join(hotDir, "hot.sqlite");
      const sourceDb = openDatabase(join(dir, "hot-source.sqlite"));
      try {
        insertBotAndChat(sourceDb, "hot");
        createHotBackup(sourceDb, hotPath);
      } finally {
        sourceDb.close();
      }
      expect(statSync(hotPath).mode & 0o777).toBe(0o600);
      expect(statSync(hotDir).mode & 0o777).toBe(0o700);

      const seen = new Set<RestoreStep>();
      restoreBackupFile(backupPath, targetPath, {
        now: () => new Date("2026-12-27T22:00:00.000Z"),
        beforeStep: (step) => {
          if (step !== "stage" && step !== "publish") return;
          seen.add(step);
          const workDirs = restoreWorkDirs(dir);
          expect(workDirs.length).toBe(1);
          expect(statSync(join(dir, workDirs[0] ?? "")).mode & 0o777).toBe(0o700);
          const safetyFiles = preRestoreFiles(dir);
          expect(safetyFiles.length).toBe(1);
          expect(statSync(join(dir, safetyFiles[0] ?? "")).mode & 0o777).toBe(0o600);
          expect(statSync(targetPath).mode & 0o777).toBe(0o600);
          expect(statSync(hotPath).mode & 0o777).toBe(0o600);
        },
      });
      expect(seen.has("stage")).toBe(true);
      expect(seen.has("publish")).toBe(true);
      expect(statSync(targetPath).mode & 0o777).toBe(0o600);
      expect(restoreWorkDirs(dir)).toEqual([]);
    } finally {
      process.umask(previousUmask);
    }
  });

  test("restores a symlinked target while keeping the symlink and replacing the real file", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "symlink", "Restored via symlink");
    const realTarget = join(dir, "real-target.sqlite");
    const setup = openDatabase(realTarget);
    let originalInode: number;
    try {
      const ids = insertBotAndChat(setup, "symlink");
      setup.run("UPDATE chats SET title = ? WHERE id = ?", ["Old symlink title", ids.chatId]);
      originalInode = statSync(realTarget).ino;
    } finally {
      setup.close();
    }
    const symlinkPath = join(dir, "current.sqlite");
    symlinkSync(realTarget, symlinkPath);
    const result = restoreBackupFile(backupPath, symlinkPath);
    expect(result.targetPath).toBe(realTarget);
    expect(lstatSync(symlinkPath).isSymbolicLink()).toBe(true);
    expect(statSync(realTarget).ino).not.toBe(originalInode);
    const restored = new Database(symlinkPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(restored)).toEqual(["Restored via symlink"]);
    } finally {
      restored.close();
    }
    expect(result.safetyBackupPath?.startsWith(`${realTarget}.pre-restore-`)).toBe(true);
    expect(restoreWorkDirs(dir)).toEqual([]);
  });
});

describe("getDatabaseStatus", () => {
  test("returns zero file sizes for an in-memory database", () => {
    const db = openDatabase(":memory:");
    try {
      const status = getDatabaseStatus(db);
      expect(status.schemaVersion).toBe(SCHEMA_VERSION);
      expect(status.dbSizeBytes).toBe(0);
      expect(status.walSizeBytes).toBe(0);
      expect(status.integrityOk).toBe(true);
    } finally {
      db.close();
    }
  });
});

describe("HTTP admin backup endpoints", () => {
  test("requires the admin token when configured", async () => {
    const adminToken = ["taps", "admin", "test", "token"].join("-");
    const wrongToken = ["taps", "admin", "wrong", "token"].join("-");
    const h = await startHttpHarness({ adminToken });

    let response = await fetch(`${h.base}/v1/admin/backup/status`);
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toBe("Bearer");
    expect(await response.json()).toMatchObject({ error: "admin_token_required" });

    response = await fetch(`${h.base}/v1/admin/backup`, { method: "POST" });
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toBe("Bearer");
    expect(await response.json()).toMatchObject({ error: "admin_token_required" });

    response = await fetch(`${h.base}/v1/admin/backup/status`, {
      headers: { Authorization: `Bearer ${wrongToken}` },
    });
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toBe("Bearer");
    expect(await response.json()).toMatchObject({ error: "admin_token_invalid" });

    response = await fetch(`${h.base}/v1/admin/backup`, {
      method: "POST",
      headers: { "X-Taps-Admin-Token": wrongToken },
    });
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toBe("Bearer");
    expect(await response.json()).toMatchObject({ error: "admin_token_invalid" });

    response = await fetch(`${h.base}/v1/admin/backup/status`, {
      headers: { Authorization: `Bearer ${adminToken}` },
    });
    expect(response.status).toBe(200);
    await response.arrayBuffer();

    response = await fetch(`${h.base}/v1/admin/backup/status`, {
      headers: { "X-Taps-Admin-Token": adminToken },
    });
    expect(response.status).toBe(200);
    await response.arrayBuffer();

    response = await fetch(`${h.base}/v1/admin/backup`, {
      method: "POST",
      headers: { Authorization: `Bearer ${adminToken}` },
    });
    expect(response.status).toBe(200);
    await response.arrayBuffer();
  });

  test("allows access without an admin token and on read-only servers", async () => {
    const h = await startHttpHarness();
    let response = await fetch(`${h.base}/v1/admin/backup/status`);
    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toBe("no-store");
    await response.arrayBuffer();

    response = await fetch(`${h.base}/v1/admin/backup`, { method: "POST" });
    expect(response.status).toBe(200);
    await response.arrayBuffer();

    const readonly = await startHttpHarness({ readonly: true });
    response = await fetch(`${readonly.base}/v1/admin/backup/status`);
    expect(response.status).toBe(200);
    await response.arrayBuffer();

    response = await fetch(`${readonly.base}/v1/admin/backup`, { method: "POST" });
    expect(response.status).toBe(200);
    await response.arrayBuffer();
  });

  test("GET status reports exact counts, sizes and never leaks secrets or message text", async () => {
    const h = await startHttpHarness();
    const { botId, chatId } = insertBotAndChat(h.db, "status");
    const secretMessage = ["private", "message", "text", "123"].join("-");
    const secretPage = ["private", "page", "body", "456"].join("-");
    const secretApiKey = ["provider", "api", "key", "789"].join("-");

    h.db.run(
      "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, 'completed', 'mock', 'm', ?, ?)",
      ["turn_status", chatId, NOW_ISO, NOW_ISO],
    );
    h.db.run(
      "INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at) VALUES (?, ?, ?, 1, 'user', 'visible', 'complete', ?, ?)",
      ["msg_status_1", chatId, "turn_status", NOW_ISO, NOW_ISO],
    );
    h.db.run(
      "INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at) VALUES (?, ?, ?, 2, 'assistant', 'visible', 'complete', ?, ?)",
      ["msg_status_2", chatId, "turn_status", NOW_ISO, NOW_ISO],
    );
    h.db.run(
      "INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, 0, 'text', ?)",
      ["msg_status_1", JSON.stringify({ text: secretMessage })],
    );
    h.db.run(
      "INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at) VALUES (?, ?, ?, ?, '', 'markdown', ?, 1, ?, ?)",
      ["page_status", botId, chatId, "Status page", secretPage, NOW_ISO, NOW_ISO],
    );
    h.db.run(
      "INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'queued', ?, ?)",
      ["task_status", botId, chatId, "Status task", "Do it", NOW_ISO, NOW_ISO],
    );
    h.db.run(
      "INSERT INTO memory_nodes (id, bot_id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
      ["mem_status", botId, "Status memory", "Memory body", NOW_ISO, NOW_ISO],
    );
    h.db.run(
      "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, 'chat-completions', ?, ?, ?, ?, 1, ?, ?)",
      ["prov_status", "Status provider", "http://127.0.0.1:9", secretApiKey, "model", NOW_ISO, NOW_ISO],
    );

    const expectedDbSize = statSync(h.dbPath).size;
    const walPath = `${h.dbPath}-wal`;
    const expectedWalSize = existsSync(walPath) ? statSync(walPath).size : 0;

    const response = await fetch(`${h.base}/v1/admin/backup/status`);
    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toBe("no-store");
    const text = await response.text();
    expect(text).not.toContain(secretMessage);
    expect(text).not.toContain(secretPage);
    expect(text).not.toContain(secretApiKey);
    const status = JSON.parse(text) as DatabaseStatus;
    expect(status.schemaVersion).toBe(SCHEMA_VERSION);
    expect(status.dbSizeBytes).toBe(expectedDbSize);
    expect(status.walSizeBytes).toBe(expectedWalSize);
    expect(status.integrityOk).toBe(true);
    expect(status.tables).toEqual({
      chats: 1,
      messages: 2,
      pages: 1,
      tasks: 1,
      memory: 1,
      providers: 1,
    });
  });

  test("POST backup streams a verified snapshot with metadata headers and committed writes", async () => {
    const h = await startHttpHarness();
    const { chatId } = insertBotAndChat(h.db, "snapshot");
    h.db.run("UPDATE chats SET title = ? WHERE id = ?", ["Committed snapshot title", chatId]);

    const response = await fetch(`${h.base}/v1/admin/backup`, { method: "POST" });
    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(response.headers.get("content-type")).toBe("application/vnd.sqlite3");
    expect(response.headers.get("content-disposition")).toMatch(
      /^attachment; filename="taps-backup-\d{8}T\d{6}Z\.sqlite"$/,
    );
    expect(response.headers.get("x-taps-schema-version")).toBe(String(SCHEMA_VERSION));

    const bytes = new Uint8Array(await response.arrayBuffer());
    const sha256 = createHash("sha256").update(bytes).digest("hex");
    expect(response.headers.get("x-taps-backup-sha256")).toBe(sha256);
    expect(bytes.length).toBeGreaterThan(100);

    const downloadedPath = join(h.dir, "downloaded.sqlite");
    writeFileSync(downloadedPath, bytes);
    const verified = verifyBackupFile(downloadedPath);
    expect(verified.sha256).toBe(sha256);
    expect(verified.schemaVersion).toBe(SCHEMA_VERSION);
    const snap = new Database(downloadedPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(snap)).toEqual(["Committed snapshot title"]);
    } finally {
      snap.close();
    }
  });

  test("cleans isolated temporary snapshots after normal completion", async () => {
    const root = makeTempDir();
    const tempRoot = join(root, "temp");
    mkdirSync(tempRoot, { recursive: true });
    const db = openDatabase(join(root, "taps.sqlite"));
    try {
      insertBotAndChat(db, "cleanup");
      const response = await createBackupResponse(
        new Request("http://localhost/v1/admin/backup", { method: "POST" }),
        { db, tempRootDir: tempRoot, now: () => new Date("2026-12-27T19:55:00.000Z") },
      );
      expect(response.status).toBe(200);
      const body = await response.arrayBuffer();
      expect(response.headers.get("content-length")).toBe(String(body.byteLength));
      expect(readdirSync(tempRoot)).toEqual([]);
    } finally {
      db.close();
    }
  });

  test("cleans isolated temporary snapshots after early client cancellation", async () => {
    const root = makeTempDir();
    const tempRoot = join(root, "temp");
    mkdirSync(tempRoot, { recursive: true });
    const db = openDatabase(join(root, "taps.sqlite"));
    try {
      insertBotAndChat(db, "cancel");
      const response = await createBackupResponse(
        new Request("http://localhost/v1/admin/backup", { method: "POST" }),
        { db, tempRootDir: tempRoot, now: () => new Date("2026-12-27T19:55:00.000Z") },
      );
      expect(response.status).toBe(200);
      const reader = response.body?.getReader();
      if (reader === undefined) throw new Error("Expected a response body stream.");
      const first = await reader.read();
      expect(first.done).toBe(false);
      expect(readdirSync(tempRoot).length).toBe(1);
      await reader.cancel();
      expect(readdirSync(tempRoot)).toEqual([]);
    } finally {
      db.close();
    }
  });

  test("rejects wrong HTTP methods with 405", async () => {
    const h = await startHttpHarness();
    let response = await fetch(`${h.base}/v1/admin/backup`);
    expect(response.status).toBe(405);
    expect(response.headers.get("allow")).toBe("POST");
    await response.arrayBuffer();

    response = await fetch(`${h.base}/v1/admin/backup`, { method: "DELETE" });
    expect(response.status).toBe(405);
    expect(response.headers.get("allow")).toBe("POST");
    await response.arrayBuffer();

    response = await fetch(`${h.base}/v1/admin/backup/status`, { method: "POST" });
    expect(response.status).toBe(405);
    expect(response.headers.get("allow")).toBe("GET");
    await response.arrayBuffer();
  });

  test("sets Cache-Control: no-store on auth, method and server error responses", async () => {
    const adminToken = ["taps", "admin", "cache", "token"].join("-");
    const wrongToken = ["taps", "admin", "wrong", "cache", "token"].join("-");
    const h = await startHttpHarness({ adminToken });

    const unauthorized: Array<{ path: string; init?: RequestInit }> = [
      { path: "/v1/admin/backup/status" },
      { path: "/v1/admin/backup", init: { method: "POST" } },
      {
        path: "/v1/admin/backup/status",
        init: { headers: { Authorization: `Bearer ${wrongToken}` } },
      },
      {
        path: "/v1/admin/backup",
        init: { method: "POST", headers: { "X-Taps-Admin-Token": wrongToken } },
      },
    ];
    for (const entry of unauthorized) {
      const response = await fetch(`${h.base}${entry.path}`, entry.init);
      expect(response.status).toBe(401);
      expect(response.headers.get("cache-control")).toBe("no-store");
      await response.arrayBuffer();
    }

    let response = await fetch(`${h.base}/v1/admin/backup`);
    expect(response.status).toBe(405);
    expect(response.headers.get("cache-control")).toBe("no-store");
    await response.arrayBuffer();

    response = await fetch(`${h.base}/v1/admin/backup/status`, { method: "POST" });
    expect(response.status).toBe(405);
    expect(response.headers.get("cache-control")).toBe("no-store");
    await response.arrayBuffer();

    const closed = await startHttpHarness();
    closed.db.close();
    response = await fetch(`${closed.base}/v1/admin/backup/status`);
    expect(response.status).toBe(500);
    expect(response.headers.get("cache-control")).toBe("no-store");
    await response.arrayBuffer();

    response = await fetch(`${closed.base}/v1/admin/backup`, { method: "POST" });
    expect(response.status).toBe(500);
    expect(response.headers.get("cache-control")).toBe("no-store");
    await response.arrayBuffer();
  });
});

describe("backup CLI", () => {
  test("backup creates a verified backup, prints metadata and refuses a missing source", () => {
    const dir = makeTempDir();
    const dbPath = join(dir, "taps.sqlite");
    const db = openDatabase(dbPath);
    try {
      const ids = insertBotAndChat(db, "cli");
      db.run("UPDATE chats SET title = ? WHERE id = ?", ["CLI backup title", ids.chatId]);
    } finally {
      db.close();
    }

    const outPath = join(dir, "cli-backup.sqlite");
    const result = runCli("backup.ts", ["--", outPath], dbPath);
    expect(result.exitCode).toBe(0);
    const stdout = result.stdout.toString();
    expect(stdout).toContain(`Schema version: ${SCHEMA_VERSION}`);
    expect(stdout).toMatch(/SHA-256: [0-9a-f]{64}/);
    expect(existsSync(outPath)).toBe(true);
    expect(statSync(outPath).mode & 0o777).toBe(0o600);
    const verified = verifyBackupFile(outPath);
    expect(stdout).toContain(verified.sha256);
    expect(verified.schemaVersion).toBe(SCHEMA_VERSION);

    const rewrite = runCli("backup.ts", ["--", outPath], dbPath);
    expect(rewrite.exitCode).toBe(1);
    expect(rewrite.stderr.toString()).toContain("already exists");
    const overwrite = runCli("backup.ts", ["--", outPath, "--overwrite"], dbPath);
    expect(overwrite.exitCode).toBe(0);

    const missingDb = join(dir, "missing.sqlite");
    const missingOut = join(dir, "should-not-exist.sqlite");
    const missing = runCli("backup.ts", ["--", missingOut], missingDb);
    expect(missing.exitCode).toBe(1);
    expect(missing.stderr.toString()).toContain("does not exist");
    expect(existsSync(missingDb)).toBe(false);
    expect(existsSync(missingOut)).toBe(false);
  });

  test("backup:verify succeeds on a valid backup and fails on an invalid file", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "verify", "Verify CLI title");
    const ok = runCli("backup-verify.ts", ["--", backupPath], join(dir, "unused.sqlite"));
    expect(ok.exitCode).toBe(0);
    const stdout = ok.stdout.toString();
    expect(stdout).toContain("OK");
    expect(stdout).toContain(`Schema version: ${SCHEMA_VERSION}`);
    expect(stdout).toContain(verifyBackupFile(backupPath).sha256);
    expect(stdout).toContain("Integrity: ok");
    expect(stdout).toContain("Foreign keys: 0 violations");

    const badPath = join(dir, "bad.sqlite");
    writeFileSync(badPath, Buffer.from("not a sqlite file".repeat(50)));
    const failed = runCli("backup-verify.ts", ["--", badPath], join(dir, "unused.sqlite"));
    expect(failed.exitCode).toBe(1);
    expect(failed.stderr.toString()).toContain("Verification failed");
  });

  test("restore restores with a safety backup and refuses a locked database without --force", () => {
    const dir = makeTempDir();
    const { backupPath } = makeSeededBackup(dir, "new", "Restored by CLI");
    const targetPath = makeTargetDb(dir, "old", "Old CLI title");

    const restored = runCli("restore.ts", ["--", backupPath], targetPath);
    expect(restored.exitCode).toBe(0);
    const stdout = restored.stdout.toString();
    expect(stdout).toContain(`Restored: ${targetPath}`);
    expect(stdout).toContain(`Schema version: ${SCHEMA_VERSION}`);
    const safetyLine = stdout.split("\n").find((line) => line.startsWith("Safety backup: "));
    expect(safetyLine).toBeDefined();
    const safetyPath = safetyLine?.slice("Safety backup: ".length) ?? "";
    expect(existsSync(safetyPath)).toBe(true);
    expect(statSync(safetyPath).mode & 0o777).toBe(0o600);

    const target = new Database(targetPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(target)).toEqual(["Restored by CLI"]);
    } finally {
      target.close();
    }
    const safety = new Database(safetyPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(safety)).toEqual(["Old CLI title"]);
    } finally {
      safety.close();
    }

    const second = makeSeededBackup(dir, "second", "Second CLI restore");
    const held = openDatabase(targetPath);
    try {
      held.run("BEGIN IMMEDIATE");
      held.run("UPDATE chats SET title = ?", ["Locked CLI writer"]);
      const locked = runCli("restore.ts", ["--", second.backupPath], targetPath);
      expect(locked.exitCode).toBe(1);
      const stderr = locked.stderr.toString();
      expect(stderr).toContain("currently in use by another process");
      expect(stderr).toContain("--force");
      held.run("ROLLBACK");
    } finally {
      held.close();
    }
    const unchanged = new Database(targetPath, { readonly: true, strict: true });
    try {
      expect(chatTitles(unchanged)).toEqual(["Restored by CLI"]);
    } finally {
      unchanged.close();
    }
  });
});
