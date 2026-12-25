import { createApp } from "./app.ts";
import { ConfigError, loadConfig } from "./config/config.ts";
import { openDatabase, schemaVersion } from "./db/database.ts";
import { ChatCompletionsDriver } from "./providers/chat-completions.ts";
import { ProviderRegistry } from "./providers/registry.ts";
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
  const drivers = config.chatApi === undefined ? [] : [new ChatCompletionsDriver(config.chatApi)];
  const app = createApp({ db, providers: new ProviderRegistry(drivers) });
  app.recoverInterruptedTurns();
  const server = startServer(config, config.port, app);
  console.log(`Taps server listening on http://${config.host}:${server.port} (schema v${schemaVersion(db)})`);

  let shuttingDown = false;
  const shutdown = (): void => {
    if (shuttingDown) return;
    shuttingDown = true;
    void (async () => {
      await app.shutdown();
      await server.stop(true);
      db.close();
      process.exit(0);
    })();
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

main();
