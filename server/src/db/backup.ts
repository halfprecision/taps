import { Database } from "bun:sqlite";
import { createHash, randomUUID } from "node:crypto";
import {
  chmodSync,
  closeSync,
  constants,
  copyFileSync,
  existsSync,
  fsyncSync,
  linkSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
} from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { schemaVersion, SCHEMA_VERSION } from "./database.ts";

export type BackupErrorCode =
  | "file_exists"
  | "file_not_found"
  | "invalid_destination"
  | "incomplete_backup"
  | "invalid_sqlite"
  | "corrupt_database"
  | "foreign_key_violation"
  | "missing_tables"
  | "unsupported_schema"
  | "database_locked"
  | "in_memory_not_supported"
  | "backup_failed"
  | "restore_failed";

export class BackupError extends Error {
  override readonly name = "BackupError";
  readonly code: BackupErrorCode;

  constructor(code: BackupErrorCode, message: string, options?: { cause?: unknown }) {
    super(message, options);
    this.code = code;
  }
}

export interface BackupMetadata {
  readonly path: string;
  readonly schemaVersion: number;
  readonly sizeBytes: number;
  readonly sha256: string;
  readonly createdAt: string;
}

export interface CreateHotBackupOptions {
  readonly overwrite?: boolean | undefined;
  readonly now?: (() => Date) | undefined;
}

export interface BackupVerificationResult {
  readonly ok: true;
  readonly path: string;
  readonly schemaVersion: number;
  readonly sizeBytes: number;
  readonly sha256: string;
  readonly integrityCheck: "ok";
  readonly foreignKeyViolations: 0;
  readonly tables: readonly string[];
}

export type RestoreStep =
  | "safety_publish_main"
  | "stage"
  | "preserve_original"
  | "move_sidecars"
  | "publish"
  | "finish";

export interface RestoreBackupOptions {
  readonly force?: boolean | undefined;
  readonly maxSupportedSchemaVersion?: number | undefined;
  readonly now?: (() => Date) | undefined;
  /** Fault injection for tests: called just before each restore step. */
  readonly beforeStep?: ((step: RestoreStep) => void) | undefined;
}

export interface RestoreBackupResult {
  readonly targetPath: string;
  readonly backupPath: string;
  readonly safetyBackupPath: string | null;
  readonly schemaVersion: number;
  readonly sha256: string;
  readonly sizeBytes: number;
}

export interface DatabaseTableCounts {
  readonly chats: number;
  readonly messages: number;
  readonly pages: number;
  readonly tasks: number;
  readonly memory: number;
  readonly providers: number;
}

export interface DatabaseStatus {
  readonly schemaVersion: number;
  readonly dbSizeBytes: number;
  readonly walSizeBytes: number;
  readonly integrityOk: boolean;
  readonly tables: DatabaseTableCounts;
}

export const SQLITE_MAGIC = Buffer.from("SQLite format 3\0", "ascii");

export const REQUIRED_TAPS_TABLES = [
  "schema_migrations",
  "bots",
  "chats",
  "turns",
  "messages",
  "message_blocks",
  "memory_nodes",
  "tasks",
  "pages",
  "managed_providers",
] as const;

const HASH_CHUNK_BYTES = 64 * 1024;
const MIN_SQLITE_FILE_BYTES = 100;
const TARGET_SIDECARS = ["-wal", "-shm", "-journal"] as const;
const CAPTURED_SIDECARS = ["-wal", "-journal"] as const;

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function hasErrno(error: unknown, code: string): boolean {
  return error instanceof Error && "code" in error && (error as { code?: unknown }).code === code;
}

function isHardLinkUnsupported(error: unknown): boolean {
  return (
    hasErrno(error, "EPERM") ||
    hasErrno(error, "EOPNOTSUPP") ||
    hasErrno(error, "ENOTSUP") ||
    hasErrno(error, "EXDEV") ||
    hasErrno(error, "ENOSYS")
  );
}

function describeRows(rows: readonly unknown[]): string {
  if (rows.length === 0) return "no result";
  return rows.map((row) => JSON.stringify(row)).join(", ");
}

/** Canonical path: realpath of the deepest existing ancestor plus the remaining segments. */
function canonicalPath(input: string): string {
  const absolute = resolve(input);
  const missing: string[] = [];
  let current = absolute;
  for (;;) {
    try {
      const real = realpathSync(current);
      return missing.length === 0 ? real : join(real, ...missing.reverse());
    } catch {
      const parent = dirname(current);
      if (parent === current) return absolute;
      missing.push(basename(current));
      current = parent;
    }
  }
}

function fileSizeIfPresent(filePath: string): number {
  try {
    return statSync(filePath).size;
  } catch {
    return 0;
  }
}

function fsyncFile(filePath: string): void {
  const fd = openSync(filePath, "r+");
  try {
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
}

function fsyncDirBestEffort(dirPath: string): void {
  let fd: number | null = null;
  try {
    fd = openSync(dirPath, "r");
    fsyncSync(fd);
  } catch {
    // Directory fsync is best effort and not supported on every platform.
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close errors.
      }
    }
  }
}

/** Publishes a private 0600 file at a new path, never replacing an existing one. */
function publishExclusive(stagedPath: string, destination: string): void {
  try {
    linkSync(stagedPath, destination);
    return;
  } catch (error) {
    if (!isHardLinkUnsupported(error)) throw error;
  }
  try {
    copyFileSync(stagedPath, destination, constants.COPYFILE_EXCL);
    chmodSync(destination, 0o600);
    fsyncFile(destination);
  } catch (error) {
    if (!hasErrno(error, "EEXIST")) rmSync(destination, { force: true });
    throw error;
  }
}

/** Compact UTC timestamp such as `20261227T195500Z`. */
export function formatBackupTimestamp(date: Date): string {
  const iso = date.toISOString();
  return `${iso.slice(0, 4)}${iso.slice(5, 7)}${iso.slice(8, 10)}T${iso.slice(11, 13)}${iso.slice(14, 16)}${iso.slice(17, 19)}Z`;
}

/** Streams a file through SHA-256 without loading it all into memory. */
export function sha256File(filePath: string): string {
  const hash = createHash("sha256");
  const buffer = Buffer.alloc(HASH_CHUNK_BYTES);
  const fd = openSync(filePath, "r");
  try {
    for (;;) {
      const bytesRead = readSync(fd, buffer, 0, buffer.length, null);
      if (bytesRead === 0) break;
      hash.update(buffer.subarray(0, bytesRead));
    }
  } finally {
    closeSync(fd);
  }
  return hash.digest("hex");
}

function sourceDatabasePaths(db: Database): string[] | null {
  const filename = db.filename;
  if (filename === "" || filename === ":memory:") return null;
  const resolved = resolve(filename);
  return [resolved, `${resolved}-wal`, `${resolved}-shm`, `${resolved}-journal`];
}

function assertValidDestination(db: Database, resolvedOut: string, overwrite: boolean): void {
  const sourcePaths = sourceDatabasePaths(db);
  if (sourcePaths !== null) {
    const sourceCanonical = new Set(sourcePaths.map((path) => canonicalPath(path)));
    if (sourceCanonical.has(canonicalPath(resolvedOut))) {
      throw new BackupError(
        "invalid_destination",
        `Backup destination refers to the source database or one of its sidecar files: ${resolvedOut}`,
      );
    }
    let destinationIdentity: { dev: number; ino: number } | null = null;
    try {
      const stat = statSync(resolvedOut);
      destinationIdentity = { dev: stat.dev, ino: stat.ino };
    } catch {
      // A new destination has no inode yet.
    }
    if (destinationIdentity !== null) {
      for (const sourcePath of sourcePaths) {
        try {
          const stat = statSync(sourcePath);
          if (stat.dev === destinationIdentity.dev && stat.ino === destinationIdentity.ino) {
            throw new BackupError(
              "invalid_destination",
              `Backup destination refers to the source database or one of its sidecar files: ${resolvedOut}`,
            );
          }
        } catch (error) {
          if (error instanceof BackupError) throw error;
          // A missing sidecar cannot match the destination.
        }
      }
    }
  }
  if (overwrite) {
    for (const suffix of CAPTURED_SIDECARS) {
      const sidecar = `${resolvedOut}${suffix}`;
      if (fileSizeIfPresent(sidecar) > 0) {
        throw new BackupError(
          "invalid_destination",
          `Refusing to overwrite ${resolvedOut}: ${sidecar} is non-empty, so the destination is a database in use.`,
        );
      }
    }
  }
}

export function createHotBackup(db: Database, outPath: string, options?: CreateHotBackupOptions): BackupMetadata {
  const resolvedOut = resolve(outPath);
  const overwrite = options?.overwrite === true;
  assertValidDestination(db, resolvedOut, overwrite);
  if (existsSync(resolvedOut) && !overwrite) {
    throw new BackupError("file_exists", `Backup destination already exists: ${resolvedOut}`);
  }

  let privateDir: string | null = null;
  try {
    const outDir = dirname(resolvedOut);
    const outName = basename(resolvedOut);
    mkdirSync(outDir, { recursive: true, mode: 0o700 });
    privateDir = mkdtempSync(join(outDir, `.${outName}.tmp-`));
    chmodSync(privateDir, 0o700);
    const tempPath = join(privateDir, outName);

    db.query("VACUUM INTO ?").run(tempPath);
    chmodSync(tempPath, 0o600);

    let snap: Database | null = null;
    let version = 0;
    try {
      snap = new Database(tempPath, { readonly: true, strict: true });
      const integrity = snap.query<{ integrity_check: string }, []>("PRAGMA integrity_check").all();
      if (integrity.length !== 1 || integrity[0]?.integrity_check?.toLowerCase() !== "ok") {
        throw new BackupError(
          "corrupt_database",
          `Backup snapshot failed integrity check: ${describeRows(integrity)}.`,
        );
      }
      const violations = snap.query<Record<string, unknown>, []>("PRAGMA foreign_key_check").all();
      if (violations.length > 0) {
        throw new BackupError(
          "foreign_key_violation",
          `Backup snapshot has ${violations.length} foreign key violation(s).`,
        );
      }
      version = schemaVersion(snap);
    } finally {
      snap?.close();
    }

    const sizeBytes = statSync(tempPath).size;
    const sha256 = sha256File(tempPath);
    fsyncFile(tempPath);

    if (overwrite) {
      renameSync(tempPath, resolvedOut);
    } else {
      try {
        publishExclusive(tempPath, resolvedOut);
      } catch (error) {
        if (hasErrno(error, "EEXIST")) {
          throw new BackupError("file_exists", `Backup destination already exists: ${resolvedOut}`);
        }
        throw error;
      }
    }
    fsyncDirBestEffort(outDir);

    return {
      path: resolvedOut,
      schemaVersion: version,
      sizeBytes,
      sha256,
      createdAt: (options?.now?.() ?? new Date()).toISOString(),
    };
  } catch (error) {
    if (error instanceof BackupError) throw error;
    throw new BackupError("backup_failed", `Hot backup failed: ${errorMessage(error)}`, { cause: error });
  } finally {
    if (privateDir !== null) rmSync(privateDir, { recursive: true, force: true });
  }
}

function assertSelfContainedBackup(resolved: string): void {
  for (const suffix of CAPTURED_SIDECARS) {
    const sidecar = `${resolved}${suffix}`;
    if (fileSizeIfPresent(sidecar) > 0) {
      throw new BackupError(
        "incomplete_backup",
        `Backup is not a self-contained snapshot: ${sidecar} is non-empty. Make one with: TAPS_DB_PATH=${resolved} bun run backup -- <new-file>`,
      );
    }
  }
}

export function verifyBackupFile(
  filePath: string,
  maxSupportedSchemaVersion: number = SCHEMA_VERSION,
): BackupVerificationResult {
  const resolved = resolve(filePath);
  let stat: ReturnType<typeof statSync>;
  try {
    stat = statSync(resolved);
  } catch (error) {
    if (hasErrno(error, "ENOENT")) {
      throw new BackupError("file_not_found", `Backup file not found: ${resolved}`);
    }
    throw new BackupError("invalid_sqlite", `Cannot read backup file: ${errorMessage(error)}`, { cause: error });
  }
  if (!stat.isFile() || stat.size < MIN_SQLITE_FILE_BYTES) {
    throw new BackupError("invalid_sqlite", `File is not a valid SQLite database: ${resolved}`);
  }
  assertSelfContainedBackup(resolved);

  const header = Buffer.alloc(SQLITE_MAGIC.length);
  const headerFd = openSync(resolved, "r");
  try {
    const bytesRead = readSync(headerFd, header, 0, header.length, 0);
    if (bytesRead < SQLITE_MAGIC.length || !header.equals(SQLITE_MAGIC)) {
      throw new BackupError("invalid_sqlite", "File does not have a valid SQLite 3 header.");
    }
  } finally {
    closeSync(headerFd);
  }

  let snap: Database | null = null;
  let version = 0;
  let tables: string[] = [];
  try {
    snap = new Database(resolved, { readonly: true, strict: true });
    const integrity = snap.query<{ integrity_check: string }, []>("PRAGMA integrity_check").all();
    if (integrity.length !== 1 || integrity[0]?.integrity_check?.toLowerCase() !== "ok") {
      throw new BackupError("corrupt_database", `SQLite integrity check failed: ${describeRows(integrity)}.`);
    }
    const violations = snap.query<Record<string, unknown>, []>("PRAGMA foreign_key_check").all();
    if (violations.length > 0) {
      throw new BackupError(
        "foreign_key_violation",
        `Backup database has ${violations.length} foreign key violation(s).`,
      );
    }
    const tableRows = snap
      .query<{ name: string }, []>("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
      .all();
    tables = tableRows.map((row) => row.name);
    const present = new Set(tables);
    const missing = REQUIRED_TAPS_TABLES.filter((name) => !present.has(name));
    if (missing.length > 0) {
      throw new BackupError("missing_tables", `Backup database is missing required tables: ${missing.join(", ")}.`);
    }
    version = schemaVersion(snap);
    if (version < 1) {
      throw new BackupError("missing_tables", "Backup database has no recorded schema migrations.");
    }
    if (version > maxSupportedSchemaVersion) {
      throw new BackupError(
        "unsupported_schema",
        `Backup schema version ${version} is newer than supported version ${maxSupportedSchemaVersion}.`,
      );
    }
  } catch (error) {
    if (error instanceof BackupError) throw error;
    throw new BackupError("corrupt_database", `Unable to verify SQLite database: ${errorMessage(error)}`, {
      cause: error,
    });
  } finally {
    snap?.close();
  }

  const sizeBytes = statSync(resolved).size;
  const sha256 = sha256File(resolved);
  return {
    ok: true,
    path: resolved,
    schemaVersion: version,
    sizeBytes,
    sha256,
    integrityCheck: "ok",
    foreignKeyViolations: 0,
    tables,
  };
}

function lockCheck(targetPath: string): void {
  let db: Database | null = null;
  try {
    db = new Database(targetPath, { create: false, strict: true });
    db.run("PRAGMA busy_timeout = 100");
    db.run("PRAGMA locking_mode = EXCLUSIVE");
    db.run("BEGIN EXCLUSIVE");
    db.run("ROLLBACK");
  } catch (error) {
    const message = errorMessage(error);
    if (/locked|busy/i.test(message)) {
      throw new BackupError(
        "database_locked",
        "Target database is currently in use by another process. Stop the Taps server before restoring, or pass --force only if no writer is active.",
      );
    }
    // A corrupt target must not block disaster recovery.
  } finally {
    try {
      db?.close();
    } catch {
      // Ignore close errors after a failed lock attempt.
    }
  }
}

function resolveExistingTarget(input: string): string {
  const absolute = resolve(input);
  try {
    return realpathSync(absolute);
  } catch {
    return absolute;
  }
}

function isSameFile(a: string, b: string): boolean {
  if (canonicalPath(a) === canonicalPath(b)) return true;
  try {
    const statA = statSync(a);
    const statB = statSync(b);
    return statA.dev === statB.dev && statA.ino === statB.ino;
  } catch {
    return false;
  }
}

function pickSafetyBackupPath(targetPath: string, now: Date): string {
  const basePath = `${targetPath}.pre-restore-${formatBackupTimestamp(now)}.sqlite`;
  const isOccupied = (candidate: string): boolean =>
    existsSync(candidate) ||
    existsSync(`${candidate}-wal`) ||
    existsSync(`${candidate}-journal`);
  let candidate = basePath;
  while (isOccupied(candidate)) {
    candidate = `${basePath}-${randomUUID().slice(0, 8)}`;
  }
  return candidate;
}

function hasUsableSqliteMain(targetPath: string): boolean {
  try {
    const stat = statSync(targetPath);
    if (!stat.isFile() || stat.size < MIN_SQLITE_FILE_BYTES) return false;
    const header = Buffer.alloc(SQLITE_MAGIC.length);
    const fd = openSync(targetPath, "r");
    try {
      const bytesRead = readSync(fd, header, 0, header.length, 0);
      return bytesRead === header.length && header.equals(SQLITE_MAGIC);
    } finally {
      closeSync(fd);
    }
  } catch {
    return false;
  }
}

function createRestoreWorkDir(targetPath: string, targetDir: string): string {
  let workDir: string | null = null;
  try {
    mkdirSync(targetDir, { recursive: true, mode: 0o700 });
    workDir = mkdtempSync(join(targetDir, `.${basename(targetPath)}.restore-`));
    chmodSync(workDir, 0o700);
    return workDir;
  } catch (error) {
    if (workDir !== null) {
      try {
        rmSync(workDir, { recursive: true, force: true });
      } catch {
        // Ignore cleanup errors while reporting the setup failure.
      }
    }
    throw new BackupError("restore_failed", `Failed to prepare restore workspace: ${errorMessage(error)}`, {
      cause: error,
    });
  }
}

function tryVacuumSafety(targetPath: string, stagedPath: string): { ok: boolean; error: unknown } {
  if (!hasUsableSqliteMain(targetPath)) {
    return { ok: false, error: new Error("Target database file is not a readable SQLite database.") };
  }
  let db: Database | null = null;
  try {
    db = new Database(targetPath, { create: false, strict: true });
    db.run("PRAGMA busy_timeout = 1000");
    try {
      db.run("PRAGMA wal_checkpoint(TRUNCATE)");
    } catch {
      // Best effort: the checkpoint is not required for VACUUM INTO.
    }
    db.query("VACUUM INTO ?").run(stagedPath);
    db.close();
    db = null;
    return { ok: true, error: null };
  } catch (error) {
    try {
      db?.close();
    } catch {
      // Ignore close errors after a failed safety snapshot.
    }
    rmSync(stagedPath, { force: true });
    return { ok: false, error };
  }
}

export function restoreBackupFile(
  backupPath: string,
  targetDbPath: string,
  options?: RestoreBackupOptions,
): RestoreBackupResult {
  if (targetDbPath === ":memory:") {
    throw new BackupError("in_memory_not_supported", "Cannot restore into an in-memory database.");
  }
  const resolvedBackup = resolve(backupPath);
  const targetPath = resolveExistingTarget(targetDbPath);
  if (isSameFile(resolvedBackup, targetPath)) {
    throw new BackupError("restore_failed", "Backup path and target database path must be different.");
  }

  const verified = verifyBackupFile(resolvedBackup, options?.maxSupportedSchemaVersion ?? SCHEMA_VERSION);
  const now = options?.now?.() ?? new Date();
  const targetDir = dirname(targetPath);
  const existedBefore = existsSync(targetPath);
  const workDir = createRestoreWorkDir(targetPath, targetDir);

  const removeWorkDir = (): void => {
    try {
      rmSync(workDir, { recursive: true, force: true });
    } catch {
      // Failing to remove a finished work directory must not hide the result.
    }
  };

  // Capture sidecars before opening the target with SQLite: opening can delete or replay them.
  const capturedSidecars = new Map<string, string>();
  try {
    for (const suffix of CAPTURED_SIDECARS) {
      const source = `${targetPath}${suffix}`;
      if (fileSizeIfPresent(source) > 0) {
        const dest = join(workDir, `captured${suffix}`);
        copyFileSync(source, dest);
        chmodSync(dest, 0o600);
        fsyncFile(dest);
        capturedSidecars.set(suffix, dest);
      }
    }
  } catch (error) {
    removeWorkDir();
    throw new BackupError("restore_failed", `Failed to capture database sidecars: ${errorMessage(error)}`, {
      cause: error,
    });
  }

  // SQLite deletes the WAL of an empty main file, so only open one that has a valid header.
  if (existedBefore && options?.force !== true && hasUsableSqliteMain(targetPath)) {
    try {
      lockCheck(targetPath);
    } catch (error) {
      removeWorkDir();
      throw error;
    }
  }

  let safetyBackupPath: string | null = null;
  if (existedBefore) {
    const publishedSafety: string[] = [];
    try {
      const safetyPath = pickSafetyBackupPath(targetPath, now);
      const vacuumStaged = join(workDir, "safety-vacuum.sqlite");
      const vacuum = tryVacuumSafety(targetPath, vacuumStaged);
      if (vacuum.ok) {
        chmodSync(vacuumStaged, 0o600);
        fsyncFile(vacuumStaged);
        options?.beforeStep?.("safety_publish_main");
        publishExclusive(vacuumStaged, safetyPath);
        publishedSafety.push(safetyPath);
      } else {
        const rawMain = join(workDir, "safety-main.sqlite");
        copyFileSync(targetPath, rawMain);
        chmodSync(rawMain, 0o600);
        fsyncFile(rawMain);
        const rawSidecars: Array<{ suffix: string; path: string }> = [];
        for (const suffix of CAPTURED_SIDECARS) {
          const current = `${targetPath}${suffix}`;
          const source =
            fileSizeIfPresent(current) > 0 ? current : (capturedSidecars.get(suffix) ?? null);
          if (source === null) continue;
          const dest = join(workDir, `safety${suffix}`);
          copyFileSync(source, dest);
          chmodSync(dest, 0o600);
          fsyncFile(dest);
          rawSidecars.push({ suffix, path: dest });
        }
        for (const sidecar of rawSidecars) {
          const dest = `${safetyPath}${sidecar.suffix}`;
          publishExclusive(sidecar.path, dest);
          publishedSafety.push(dest);
        }
        options?.beforeStep?.("safety_publish_main");
        publishExclusive(rawMain, safetyPath);
        publishedSafety.push(safetyPath);
      }
      safetyBackupPath = safetyPath;
    } catch (error) {
      for (const file of publishedSafety) rmSync(file, { force: true });
      removeWorkDir();
      throw new BackupError("restore_failed", `Failed to create pre-restore safety backup: ${errorMessage(error)}`, {
        cause: error,
      });
    }
  }

  let originalPreserved = false;
  let published = false;
  const movedSidecars: Array<{ suffix: string; workPath: string }> = [];
  try {
    options?.beforeStep?.("stage");
    const stagedPath = join(workDir, "staged.sqlite");
    copyFileSync(resolvedBackup, stagedPath);
    chmodSync(stagedPath, 0o600);
    const stagedSha = sha256File(stagedPath);
    if (stagedSha !== verified.sha256) {
      throw new Error(`Restored copy checksum mismatch: expected ${verified.sha256}, got ${stagedSha}.`);
    }
    fsyncFile(stagedPath);

    options?.beforeStep?.("preserve_original");
    if (existedBefore) {
      const oldPath = join(workDir, "old.sqlite");
      try {
        linkSync(targetPath, oldPath);
      } catch (error) {
        if (!isHardLinkUnsupported(error)) throw error;
        copyFileSync(targetPath, oldPath);
        chmodSync(oldPath, 0o600);
        fsyncFile(oldPath);
      }
      originalPreserved = true;
    }

    options?.beforeStep?.("move_sidecars");
    for (const suffix of TARGET_SIDECARS) {
      const source = `${targetPath}${suffix}`;
      if (!existsSync(source)) continue;
      const dest = join(workDir, `moved${suffix}`);
      renameSync(source, dest);
      movedSidecars.push({ suffix, workPath: dest });
    }

    fsyncDirBestEffort(targetDir);

    options?.beforeStep?.("publish");
    renameSync(stagedPath, targetPath);
    published = true;

    options?.beforeStep?.("finish");
    for (const suffix of TARGET_SIDECARS) {
      rmSync(`${targetPath}${suffix}`, { force: true });
    }
    fsyncDirBestEffort(targetDir);
  } catch (error) {
    let undoFailed = false;
    let targetUndone = true;
    if (published) {
      try {
        if (existedBefore && originalPreserved) {
          renameSync(join(workDir, "old.sqlite"), targetPath);
        } else {
          rmSync(targetPath, { force: true });
        }
      } catch {
        targetUndone = false;
        undoFailed = true;
      }
    }
    // An old WAL beside the new database would corrupt it, so sidecars only return to the original.
    for (let index = movedSidecars.length - 1; targetUndone && index >= 0; index -= 1) {
      const moved = movedSidecars[index];
      if (moved === undefined) continue;
      try {
        renameSync(moved.workPath, `${targetPath}${moved.suffix}`);
      } catch {
        undoFailed = true;
      }
    }
    let undoNote = "";
    if (!undoFailed) {
      removeWorkDir();
    } else {
      undoNote = ` Some undo steps failed; original files remain in ${workDir}.`;
    }
    throw new BackupError("restore_failed", `Failed to restore backup: ${errorMessage(error)}${undoNote}`, {
      cause: error,
    });
  }

  removeWorkDir();

  return {
    targetPath,
    backupPath: resolvedBackup,
    safetyBackupPath,
    schemaVersion: verified.schemaVersion,
    sha256: verified.sha256,
    sizeBytes: verified.sizeBytes,
  };
}

function countRows(db: Database, table: string): number {
  const row = db.query<{ count: number }, []>(`SELECT COUNT(*) AS count FROM ${table}`).get();
  return row?.count ?? 0;
}

export function getDatabaseStatus(db: Database): DatabaseStatus {
  const version = schemaVersion(db);
  const dbPath = db.filename;
  const hasFile = dbPath !== "" && dbPath !== ":memory:";
  const dbSizeBytes = hasFile && existsSync(dbPath) ? statSync(dbPath).size : 0;
  const walPath = `${dbPath}-wal`;
  const walSizeBytes = hasFile && existsSync(walPath) ? statSync(walPath).size : 0;
  const integrityRows = db.query<{ integrity_check: string }, []>("PRAGMA integrity_check").all();
  const integrityOk =
    integrityRows.length === 1 && integrityRows[0]?.integrity_check?.toLowerCase() === "ok";
  return {
    schemaVersion: version,
    dbSizeBytes,
    walSizeBytes,
    integrityOk,
    tables: {
      chats: countRows(db, "chats"),
      messages: countRows(db, "messages"),
      pages: countRows(db, "pages"),
      tasks: countRows(db, "tasks"),
      memory: countRows(db, "memory_nodes"),
      providers: countRows(db, "managed_providers"),
    },
  };
}
