import { ProviderError } from "./types.ts";

export const ERROR_BODY_LIMIT_BYTES = 64 * 1024;
export const WRONG_KEY_PATTERN = /incorrect api key|invalid api key|valid api key|api key not valid|api_key_invalid/i;

export function statusError(status: number, bodyText?: string): ProviderError {
  if (
    status === 401 ||
    status === 403 ||
    (status === 400 && bodyText !== undefined && WRONG_KEY_PATTERN.test(bodyText))
  ) {
    return new ProviderError("provider_auth", `The provider rejected the credentials (HTTP ${status}).`, status);
  }
  if (status === 429) {
    return new ProviderError("provider_rate_limited", `The provider rate limit was exceeded (HTTP ${status}).`, status);
  }
  if (status >= 400 && status < 500) {
    return new ProviderError("provider_rejected", `The provider rejected the request (HTTP ${status}).`, status);
  }
  if (status >= 500 && status < 600) {
    return new ProviderError("provider_unavailable", `The provider is unavailable (HTTP ${status}).`, status);
  }
  return new ProviderError("provider_unreachable", `The provider returned an unexpected status (HTTP ${status}).`, status);
}

export function protocolError(): ProviderError {
  return new ProviderError("provider_protocol", "The provider sent malformed data.");
}

/** Reads at most `limit` bytes of a response body as text, ignoring anything after the limit. */
export async function readBodyPrefix(response: Response, limit: number): Promise<string | undefined> {
  if (response.body === null) return undefined;
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (total < limit) {
      const result = await reader.read();
      if (result.done) break;
      const value = result.value;
      const room = limit - total;
      if (value.byteLength > room) {
        chunks.push(value.subarray(0, room));
        total += room;
        break;
      }
      chunks.push(value);
      total += value.byteLength;
    }
  } finally {
    try {
      void reader.cancel().catch(() => {});
    } catch {
      // The stream is already closed.
    }
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return new TextDecoder().decode(bytes);
}
