import { createApp } from "./app.ts";
import { ConfigError, attachmentsDirectory, loadConfig, maxAttachmentBytes } from "./config/config.ts";
import { openDatabase, schemaVersion } from "./db/database.ts";
import { stopAllCommands } from "./providers/cli/process.ts";
import { createDrivers } from "./providers/create.ts";
import { ProviderRegistry } from "./providers/registry.ts";
import { AttachmentFiles } from "./store/attachment-files.ts";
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
  const attachments = new AttachmentFiles(attachmentsDirectory(config), maxAttachmentBytes(config));
  const app = createApp({
    db,
    providers: new ProviderRegistry(createDrivers(config)),
    attachments,
    web: config.web,
    sandbox: config.sandbox,
    providerManagement: {
      adminToken: config.adminToken,
      readonly: config.configReadonly === true,
      allowCli: config.allowCliProviders === true,
    },
    taskConcurrency: config.taskConcurrency,
    connectors: {
      config: config.connectors,
      allowStdio: config.allowStdioMcp === true,
      ...(config.mcpCallTimeoutSeconds === undefined
        ? {}
        : { limits: { callTimeoutMs: config.mcpCallTimeoutSeconds * 1000 } }),
    },
  });
  app.recoverInterruptedTurns();
  app.recoverTasks();
  app.startConnectors();
  app.startMemory();
  const server = startServer(config, config.port, app);
  console.log(`Taps server listening on http://${config.host}:${server.port} (schema v${schemaVersion(db)})`);

  let shuttingDown = false;
  const shutdown = (): void => {
    if (shuttingDown) return;
    shuttingDown = true;
    void (async () => {
      await app.shutdown();
      await stopAllCommands();
      await server.stop(true);
      db.close();
      process.exit(0);
    })();
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

main();
