import { Database } from "bun:sqlite";
import { existsSync } from "node:fs";
import { loadConfig } from "../config/config.ts";
import { createHotBackup } from "../db/backup.ts";

const USAGE = "Usage: bun run backup -- <output-path> [--overwrite]";

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function main(): void {
  const rawArgs = process.argv.slice(2);
  const args = rawArgs[0] === "--" ? rawArgs.slice(1) : rawArgs;
  let outputPath: string | undefined;
  let overwrite = false;
  for (const arg of args) {
    if (arg === "--overwrite") {
      overwrite = true;
      continue;
    }
    if (arg.startsWith("-")) fail(`Unknown option: ${arg}\n${USAGE}`);
    if (outputPath !== undefined) fail(`Unexpected argument: ${arg}\n${USAGE}`);
    outputPath = arg;
  }
  if (outputPath === undefined) fail(USAGE);

  const dbPath = loadConfig().databasePath;
  if (dbPath === ":memory:") fail("Cannot back up an in-memory database.");
  if (!existsSync(dbPath)) fail(`Source database does not exist: ${dbPath}`);

  const db = new Database(dbPath, { create: false, strict: true });
  try {
    db.run("PRAGMA busy_timeout = 5000");
    const meta = createHotBackup(db, outputPath, { overwrite });
    console.log(`Backup created: ${meta.path}`);
    console.log(`Schema version: ${meta.schemaVersion}`);
    console.log(`Size: ${meta.sizeBytes} bytes`);
    console.log(`SHA-256: ${meta.sha256}`);
  } finally {
    db.close();
  }
}

try {
  main();
} catch (error) {
  console.error(`Backup failed: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
}
