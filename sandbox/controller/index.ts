import { ControlServer } from "./control-server.ts";
import { EgressProxy } from "./egress-proxy.ts";
import { createEgressPolicy } from "./egress-policy.ts";
import { IdleWatchdog } from "./idle-watchdog.ts";
import { parseSandboxConfig } from "./sandbox-config.ts";

async function main(): Promise<void> {
  const config = parseSandboxConfig(process.env);
  const policy = createEgressPolicy({
    extraBlockedCidrs: config.egressExtraBlockedCidrs,
    allowLocalFixtures: config.egressAllowLocalFixtures,
  });

  let controlServer: ControlServer | null = null;
  let egressProxy: EgressProxy | null = null;

  const watchdog = new IdleWatchdog({
    timeoutMs: config.idleTimeoutSeconds * 1000,
    checkIntervalMs: config.idleCheckIntervalMs,
    onShutdown: async (reason) => {
      console.error(`taps-sandbox controller shutting down (${reason})`);
      if (egressProxy !== null) {
        await egressProxy.stop();
        egressProxy = null;
      }
      if (controlServer !== null) {
        await controlServer.stop();
        controlServer = null;
      }
      if (reason !== "signal" && config.supervisorPid !== null) {
        try {
          process.kill(config.supervisorPid, "SIGTERM");
        } catch (error) {
          const code = (error as { code?: string }).code;
          if (code !== "ESRCH") throw error;
        }
      }
      process.exit(0);
    },
  });

  controlServer = new ControlServer({
    host: config.controlHost,
    port: config.controlPort,
    watchdog,
    egressPolicy: policy,
  });

  if (config.egressProxyEnabled) {
    egressProxy = new EgressProxy({
      host: config.controlHost,
      port: config.egressProxyPort,
      policy,
      onActivity: (source) => {
        watchdog.recordActivity(source);
      },
    });
  }

  const controlInfo = controlServer.start();
  console.error(`taps-sandbox control server listening on ${controlInfo.url}`);
  if (egressProxy !== null) {
    const proxyInfo = await egressProxy.start();
    console.error(
      `taps-sandbox egress proxy listening on http://${proxyInfo.host}:${proxyInfo.port}`,
    );
  }

  process.on("SIGTERM", () => {
    void watchdog.shutdown("signal").catch(() => undefined);
  });
  process.on("SIGINT", () => {
    void watchdog.shutdown("signal").catch(() => undefined);
  });

  watchdog.start();
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
});
