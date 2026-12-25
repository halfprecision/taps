export interface HealthStatus {
  readonly status: "ok";
  readonly version: string;
  readonly uptimeSeconds: number;
}

export const SERVER_VERSION = "0.0.1";

const startedAt = Date.now();

export function healthStatus(now: number = Date.now()): HealthStatus {
  return {
    status: "ok",
    version: SERVER_VERSION,
    uptimeSeconds: Math.max(0, Math.floor((now - startedAt) / 1000)),
  };
}

export function healthResponse(): Response {
  return Response.json(healthStatus());
}
