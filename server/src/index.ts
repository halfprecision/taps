import { ConfigError, loadConfig } from "./config/config.ts";
import { openDatabase, schemaVersion } from "./db/database.ts";
import { startServer } from "./server.ts";

function main(): void {
  let config;
  try {
    config = loadConfig();
  } catch (error) {
    if (error instanceof ConfigError) {
      console.error(`Configuration error: ${error.message}`);
      process.exit(1);
    }
    throw error;
  }

  const db = openDatabase(config.databasePath);
  const server = startServer(config);
  console.log(`Taps server listening on http://${config.host}:${server.port} (schema v${schemaVersion(db)})`);

  const shutdown = (): void => {
    void server.stop(true);
    db.close();
    process.exit(0);
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

main();
