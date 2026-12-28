import type { Server } from "bun";
import {
  MAX_SANDBOX_TAKEOVER_TTL_SECONDS,
  MIN_SANDBOX_TAKEOVER_TTL_SECONDS,
} from "../config/sandbox.ts";
import type { SandboxManager } from "../sandbox/manager.ts";
import { SandboxError } from "../sandbox/types.ts";
import { authorizeToken } from "./admin-auth.ts";
import { ApiError, notFound } from "./errors.ts";
import {
  expectObject,
  invalidRequest,
  MAX_BODY_BYTES,
  readBodyBytes,
  rejectUnknownFields,
} from "./validate.ts";

export interface SandboxRouteDeps {
  readonly sandbox: SandboxManager;
  readonly adminToken?: string | undefined;
}

async function readOptionalJsonObject(request: Request): Promise<Record<string, unknown>> {
  if (request.body === null) return {};
  const bytes = await readBodyBytes(request, MAX_BODY_BYTES, "Request body is too large.");
  if (bytes.byteLength === 0) return {};
  const text = new TextDecoder().decode(bytes).trim();
  if (text === "") return {};
  const contentType = request.headers.get("content-type") ?? "";
  const mime = (contentType.split(";", 1)[0] ?? "").trim().toLowerCase();
  if (mime !== "application/json") {
    throw new ApiError(415, "unsupported_media_type", "Content-Type must be application/json.");
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new ApiError(400, "invalid_json", "Request body is not valid JSON.");
  }
  return expectObject(parsed);
}

function mapSandboxError(error: SandboxError): ApiError {
  if (error.code === "sandbox_disabled") {
    return new ApiError(409, error.code, error.message);
  }
  if (
    error.code === "sandbox_unavailable" ||
    error.code === "seccomp_profile_missing" ||
    error.code === "sandbox_start_failed"
  ) {
    return new ApiError(503, error.code, error.message);
  }
  return new ApiError(500, error.code, error.message);
}

export async function getSandboxStatus(
  request: Request,
  deps: SandboxRouteDeps,
): Promise<Response> {
  authorizeToken(
    request,
    deps.adminToken,
    "This server needs an admin token to view the sandbox status.",
  );
  return Response.json(
    { sandbox: await deps.sandbox.status() },
    { headers: { "Cache-Control": "no-store" } },
  );
}

export async function createSandboxTakeover(
  request: Request,
  deps: SandboxRouteDeps,
): Promise<Response> {
  authorizeToken(
    request,
    deps.adminToken,
    "This server needs an admin token to start a sandbox takeover.",
  );
  const body = await readOptionalJsonObject(request);
  rejectUnknownFields(body, ["ttlSeconds"]);
  let ttlSeconds: number | undefined;
  const rawTtl = body["ttlSeconds"];
  if (rawTtl !== undefined) {
    if (
      typeof rawTtl !== "number" ||
      !Number.isInteger(rawTtl) ||
      rawTtl < MIN_SANDBOX_TAKEOVER_TTL_SECONDS ||
      rawTtl > MAX_SANDBOX_TAKEOVER_TTL_SECONDS
    ) {
      throw invalidRequest(
        `Field "ttlSeconds" must be an integer from ${MIN_SANDBOX_TAKEOVER_TTL_SECONDS} to ${MAX_SANDBOX_TAKEOVER_TTL_SECONDS}.`,
      );
    }
    ttlSeconds = rawTtl;
  }
  try {
    const takeover = await deps.sandbox.createTakeover(
      ttlSeconds === undefined ? undefined : { ttlSeconds },
      request.signal,
    );
    return Response.json(
      { takeover },
      { status: 201, headers: { "Cache-Control": "no-store" } },
    );
  } catch (error) {
    if (error instanceof SandboxError) throw mapSandboxError(error);
    throw error;
  }
}

export function deleteSandboxTakeover(
  request: Request,
  id: string,
  deps: SandboxRouteDeps,
): Response {
  authorizeToken(
    request,
    deps.adminToken,
    "This server needs an admin token to revoke a sandbox takeover.",
  );
  if (!deps.sandbox.revokeTakeover(id)) throw notFound();
  return new Response(null, {
    status: 204,
    headers: { "Cache-Control": "no-store" },
  });
}

export function proxySandboxTakeover(
  request: Request,
  id: string,
  subpath: string,
  deps: SandboxRouteDeps,
  server?: Server<undefined>,
): Response | undefined | Promise<Response | undefined> {
  return deps.sandbox.handleTakeoverProxy(id, subpath, request, server);
}
