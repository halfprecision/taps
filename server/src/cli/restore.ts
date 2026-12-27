import { loadConfig } from "../config/config.ts";
import { restoreBackupFile } from "../db/backup.ts";

const USAGE = "Usage: bun run restore -- <backup-path> [--force]";

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function main(): void {
  const rawArgs = process.argv.slice(2);
  const args = rawArgs[0] === "--" ? rawArgs.slice(1) : rawArgs;
  let backupPath: string | undefined;
  let force = false;
  for (const arg of args) {
    if (arg === "--force") {
      force = true;
      continue;
    }
    if (arg.startsWith("-")) fail(`Unknown option: ${arg}\n${USAGE}`);
    if (backupPath !== undefined) fail(`Unexpected argument: ${arg}\n${USAGE}`);
    backupPath = arg;
  }
  if (backupPath === undefined) fail(USAGE);

  const targetPath = loadConfig().databasePath;
  const result = restoreBackupFile(backupPath, targetPath, { force });
  console.log(`Restored: ${result.targetPath}`);
  console.log(`Schema version: ${result.schemaVersion}`);
  console.log(`SHA-256: ${result.sha256}`);
  if (result.safetyBackupPath !== null) {
    console.log(`Safety backup: ${result.safetyBackupPath}`);
  }
}

try {
  main();
} catch (error) {
  console.error(`Restore failed: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
}
