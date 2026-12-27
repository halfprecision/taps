import { verifyBackupFile } from "../db/backup.ts";
import { SCHEMA_VERSION } from "../db/database.ts";

const USAGE = "Usage: bun run backup:verify -- <backup-path>";

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function main(): void {
  const rawArgs = process.argv.slice(2);
  const args = rawArgs[0] === "--" ? rawArgs.slice(1) : rawArgs;
  let backupPath: string | undefined;
  for (const arg of args) {
    if (arg.startsWith("-")) fail(`Unknown option: ${arg}\n${USAGE}`);
    if (backupPath !== undefined) fail(`Unexpected argument: ${arg}\n${USAGE}`);
    backupPath = arg;
  }
  if (backupPath === undefined) fail(USAGE);

  const result = verifyBackupFile(backupPath, SCHEMA_VERSION);
  console.log("OK");
  console.log(`Path: ${result.path}`);
  console.log(`Schema version: ${result.schemaVersion}`);
  console.log(`Size: ${result.sizeBytes} bytes`);
  console.log(`SHA-256: ${result.sha256}`);
  console.log(`Integrity: ${result.integrityCheck}`);
  console.log(`Foreign keys: ${result.foreignKeyViolations} violations`);
  console.log(`Tables: ${result.tables.length}`);
}

try {
  main();
} catch (error) {
  console.error(`Verification failed: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
}
