import { createHash, timingSafeEqual } from "node:crypto";
import { ApiError } from "./errors.ts";

export type AdminSubject = "providers" | "connectors";

export interface AdminAuthOptions {
  readonly adminToken: string | undefined;
  readonly readonly: boolean;
  readonly subject: AdminSubject;
}

function readonlyMessage(subject: AdminSubject): string {
  return subject === "providers"
    ? "Provider settings are read-only on this server."
    : "Connector settings are read-only on this server.";
}

function missingTokenMessage(subject: AdminSubject): string {
  return subject === "providers"
    ? "This server needs an admin token to change providers."
    : "This server needs an admin token to change connectors.";
}

/**
 * Checks an admin token when one is set. Both bearer and X-Taps-Admin-Token
 * headers are accepted; missing or wrong tokens get 401 with WWW-Authenticate.
 */
export function authorizeToken(request: Request, adminToken: string | undefined, missingMessage: string): void {
  if (adminToken === undefined) return;
  const presented: string[] = [];
  const authorization = request.headers.get("authorization");
  if (authorization !== null) {
    const match = /^bearer[ \t]+(.+)$/i.exec(authorization.trim());
    if (match !== null) presented.push(match[1] ?? "");
  }
  const header = request.headers.get("x-taps-admin-token");
  if (header !== null) presented.push(header);
  if (presented.length === 0) {
    throw new ApiError(401, "admin_token_required", missingMessage, {
      "WWW-Authenticate": "Bearer",
    });
  }
  const expected = createHash("sha256").update(adminToken).digest();
  for (const value of presented) {
    const digest = createHash("sha256").update(value).digest();
    if (timingSafeEqual(digest, expected)) return;
  }
  throw new ApiError(401, "admin_token_invalid", "The admin token is not correct.", {
    "WWW-Authenticate": "Bearer",
  });
}

/**
 * Refuses read-only servers and checks an admin token when one is set.
 * Both bearer and X-Taps-Admin-Token headers are accepted.
 */
export function authorizeAdmin(request: Request, options: AdminAuthOptions): void {
  if (options.readonly) {
    throw new ApiError(403, "config_readonly", readonlyMessage(options.subject));
  }
  authorizeToken(request, options.adminToken, missingTokenMessage(options.subject));
}
