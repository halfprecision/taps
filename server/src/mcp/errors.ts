export type McpErrorCode =
  | "unreachable"
  | "auth"
  | "timeout"
  | "too_large"
  | "protocol"
  | "closed"
  | "session_expired"
  | "rpc"
  | "aborted";

const SAFE_MESSAGES: Readonly<Record<McpErrorCode, string>> = {
  unreachable: "The connector could not be reached.",
  auth: "The connector refused the credentials.",
  timeout: "The connector did not answer in time.",
  too_large: "The connector's response was too large.",
  protocol: "The connector sent an invalid response.",
  closed: "The connection to the connector was closed.",
  session_expired: "The connector's session has expired.",
  rpc: "The connector answered with an error.",
  aborted: "The call was stopped.",
};

/** JSON text passed to a model: well-formed and cut at a code point boundary. */
export function wellFormedSlice(text: string, max: number): string {
  const normalized = text.toWellFormed();
  if (normalized.length <= max) return normalized;
  let end = max;
  const last = normalized.charCodeAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end -= 1;
  return normalized.slice(0, end);
}

export interface McpErrorOptions {
  readonly rpcCode?: number;
  readonly detail?: string;
}

/**
 * A failure while talking to an MCP server. The message is always a fixed safe
 * sentence: never a URL, response body, header, stderr or path.
 */
export class McpError extends Error {
  override readonly name = "McpError";
  readonly code: McpErrorCode;
  readonly rpcCode?: number;
  readonly detail?: string;

  constructor(code: McpErrorCode, options: McpErrorOptions = {}) {
    super(SAFE_MESSAGES[code]);
    this.code = code;
    if (options.rpcCode !== undefined) this.rpcCode = options.rpcCode;
    if (options.detail !== undefined) this.detail = options.detail;
  }
}

export function rpcError(code: number, message: string): McpError {
  return new McpError("rpc", { rpcCode: code, detail: wellFormedSlice(message, 1000) });
}
