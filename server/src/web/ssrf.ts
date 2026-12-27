import { promises as dns } from "node:dns";

export class SsrfError extends Error {
  override readonly name = "SsrfError";
}

export type DnsAddress = { readonly address: string; readonly family: number };
export type DnsLookupFn = (hostname: string) => Promise<readonly DnsAddress[]>;

export interface ValidatedHost {
  readonly address: string;
  readonly family: 4 | 6;
}

const MAX_IPV4 = 0xffffffff;

function digitValue(c: string, base: number): number {
  const code = c.charCodeAt(0);
  let value: number;
  if (code >= 48 && code <= 57) value = code - 48;
  else if (code >= 65 && code <= 70) value = code - 55;
  else if (code >= 97 && code <= 102) value = code - 87;
  else return -1;
  return value < base ? value : -1;
}

function parseIpv4Part(part: string): number | null {
  if (part.length === 0) return null;
  let base = 10;
  let digits = part;
  if (part.startsWith("0x") || part.startsWith("0X")) {
    base = 16;
    digits = part.slice(2);
    if (digits.length === 0) return null;
  } else if (part.length > 1 && part[0] === "0") {
    base = 8;
    digits = part.slice(1);
    if (digits.length === 0) return null;
  }
  let value = 0;
  for (const c of digits) {
    const d = digitValue(c, base);
    if (d < 0) return null;
    value = value * base + d;
    if (value > MAX_IPV4) return null;
  }
  return value;
}

/**
 * Parses standard dotted-quad IPv4 and the alternative inet_aton forms:
 * a single integer, two- or three-part shorthand, and octal or hex parts.
 */
export function parseIpv4Octets(raw: string): readonly [number, number, number, number] | null {
  if (raw.length === 0 || /\s/.test(raw) || raw.includes("%") || raw.includes("/")) return null;
  const parts = raw.split(".");
  if (parts.length < 1 || parts.length > 4) return null;
  const values: number[] = [];
  for (const part of parts) {
    const parsed = parseIpv4Part(part);
    if (parsed === null) return null;
    values.push(parsed);
  }
  const count = values.length;
  for (let i = 0; i < count - 1; i += 1) {
    const value = values[i];
    if (value === undefined || value > 0xff) return null;
  }
  const last = values[count - 1];
  if (last === undefined) return null;
  const maxLast = count === 4 ? 0xff : count === 3 ? 0xffff : count === 2 ? 0xffffff : MAX_IPV4;
  if (last > maxLast) return null;
  let value = last;
  for (let i = count - 2; i >= 0; i -= 1) {
    const part = values[i];
    if (part === undefined) return null;
    value += part * 2 ** (8 * (3 - i));
  }
  return [(value >>> 24) & 0xff, (value >>> 16) & 0xff, (value >>> 8) & 0xff, value & 0xff];
}

/** True only for globally routable IPv4 addresses. */
export function isPublicIpv4Octets(a: number, b: number, c: number, _d: number): boolean {
  if (a === 0) return false;
  if (a === 10) return false;
  if (a === 100 && b >= 64 && b <= 127) return false;
  if (a === 127) return false;
  if (a === 169 && b === 254) return false;
  if (a === 172 && b >= 16 && b <= 31) return false;
  if (a === 192 && b === 0 && c === 0) return false;
  if (a === 192 && b === 0 && c === 2) return false;
  if (a === 192 && b === 88 && c === 99) return false;
  if (a === 192 && b === 168) return false;
  if (a === 198 && (b === 18 || b === 19)) return false;
  if (a === 198 && b === 51 && c === 100) return false;
  if (a === 203 && b === 0 && c === 113) return false;
  if (a >= 224 && a <= 239) return false;
  if (a >= 240) return false;
  return true;
}

type Ipv6Groups = readonly [number, number, number, number, number, number, number, number];

function parseIpv6TokenList(part: string, allowIpv4: boolean): number[] | null {
  if (part === "") return [];
  const tokens = part.split(":");
  const groups: number[] = [];
  for (let i = 0; i < tokens.length; i += 1) {
    const token = tokens[i];
    if (token === undefined || token === "") return null;
    if (i === tokens.length - 1 && allowIpv4 && token.includes(".")) {
      const ipv4 = parseIpv4Octets(token);
      if (ipv4 === null) return null;
      groups.push((ipv4[0] << 8) | ipv4[1], (ipv4[2] << 8) | ipv4[3]);
      continue;
    }
    if (!/^[0-9a-fA-F]{1,4}$/.test(token)) return null;
    groups.push(Number.parseInt(token, 16));
  }
  return groups;
}

/** Parses an IPv6 literal with optional brackets and an embedded IPv4 suffix. */
export function parseIpv6Groups(raw: string): Ipv6Groups | null {
  let text = raw;
  if (text.startsWith("[") || text.endsWith("]")) {
    if (!(text.startsWith("[") && text.endsWith("]"))) return null;
    text = text.slice(1, -1);
  }
  if (text.length === 0 || text.includes("%") || /\s/.test(text)) return null;
  const firstDouble = text.indexOf("::");
  if (firstDouble !== -1 && text.indexOf("::", firstDouble + 2) !== -1) return null;

  let groups: number[];
  if (firstDouble !== -1) {
    const left = parseIpv6TokenList(text.slice(0, firstDouble), false);
    const right = parseIpv6TokenList(text.slice(firstDouble + 2), true);
    if (left === null || right === null) return null;
    const total = left.length + right.length;
    // "::" must compress at least one zero group.
    if (total > 7) return null;
    const zeros = Array.from({ length: 8 - total }, () => 0);
    groups = [...left, ...zeros, ...right];
  } else {
    const all = parseIpv6TokenList(text, true);
    if (all === null || all.length !== 8) return null;
    groups = all;
  }
  if (groups.length !== 8) return null;
  const [g0, g1, g2, g3, g4, g5, g6, g7] = groups as [
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
  ];
  return [g0, g1, g2, g3, g4, g5, g6, g7];
}

/** Allowlist-first: only global unicast 2000::/3 minus special-purpose blocks. */
export function isPublicIpv6Groups(g: Ipv6Groups): boolean {
  if ((g[0] & 0xe000) !== 0x2000) return false;
  if (g[0] === 0x2001) {
    if (g[1] === 0x0000) return false;
    if (g[1] === 0x0002 && g[2] === 0x0000) return false;
    if ((g[1] & 0xfff0) === 0x0010 || (g[1] & 0xfff0) === 0x0020) return false;
    if (g[1] === 0x0db8) return false;
  }
  if (g[0] === 0x2002) return false;
  return true;
}

export function isPublicIp(raw: string): boolean {
  if (typeof raw !== "string" || raw.length === 0 || /\s/.test(raw) || raw.includes("%")) return false;
  const v4 = parseIpv4Octets(raw);
  if (v4 !== null) return isPublicIpv4Octets(v4[0], v4[1], v4[2], v4[3]);
  const v6 = parseIpv6Groups(raw);
  if (v6 !== null) return isPublicIpv6Groups(v6);
  return false;
}

export function isIpLiteral(hostname: string): boolean {
  let host = hostname;
  if (host.startsWith("[") && host.endsWith("]")) host = host.slice(1, -1);
  if (host.length === 0) return false;
  return parseIpv4Octets(host) !== null || parseIpv6Groups(host) !== null;
}

function isBlockedHostname(host: string): boolean {
  if (host === "localhost" || host === "localhost.localdomain") return true;
  if (host.endsWith(".localhost")) return true;
  if (host.endsWith(".local") || host.endsWith(".internal") || host.endsWith(".home.arpa")) return true;
  if (host === "metadata.google.internal" || host === "metadata.goog") return true;
  return false;
}

export type PublicUrlResult =
  | { readonly ok: true; readonly url: URL }
  | { readonly ok: false; readonly reason: string };

/** True when a string has a control character (C0 or DEL) or any whitespace. */
export function hasControlOrWhitespace(value: string): boolean {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f || (code >= 0x80 && code <= 0x9f) || /\s/.test(value[i] ?? "")) {
      return true;
    }
  }
  return false;
}

export function validatePublicUrl(rawUrl: string): PublicUrlResult {
  if (typeof rawUrl !== "string" || rawUrl.length === 0) {
    return { ok: false, reason: "URL must not be empty." };
  }
  if (rawUrl.length > 2048) return { ok: false, reason: "URL is too long." };
  if (hasControlOrWhitespace(rawUrl)) {
    return { ok: false, reason: "URL must not contain control characters or whitespace." };
  }
  let url: URL;
  try {
    url = new URL(rawUrl);
  } catch {
    return { ok: false, reason: "URL is not valid." };
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    return { ok: false, reason: "Only http and https URLs are allowed." };
  }
  if (url.username !== "" || url.password !== "") {
    return { ok: false, reason: "URLs with user info are not allowed." };
  }
  if (url.hostname === "") return { ok: false, reason: "URL must include a hostname." };
  if (url.hostname.includes("%")) return { ok: false, reason: "URL hostname is not allowed." };
  let host = url.hostname.toLowerCase();
  if (host.startsWith("[") && host.endsWith("]")) host = host.slice(1, -1);
  host = host.replace(/\.+$/, "");
  if (host === "") return { ok: false, reason: "URL must include a hostname." };
  if (isBlockedHostname(host)) {
    return { ok: false, reason: "Access to local or internal hostnames is blocked." };
  }
  if (isIpLiteral(host)) {
    if (!isPublicIp(host)) {
      return { ok: false, reason: "Access to private or non-public IP addresses is blocked." };
    }
  }
  return { ok: true, url };
}

export const defaultDnsLookup: DnsLookupFn = async (hostname) => {
  const results = await dns.lookup(hostname, { all: true, verbatim: true });
  return results.map((entry) => ({ address: entry.address, family: entry.family }));
};

function privateBlockedError(): SsrfError {
  return new SsrfError("Access to private or non-public IP addresses is blocked.");
}

/**
 * Resolves a hostname and requires every returned address to be public.
 * A literal public IP is accepted without a DNS lookup and pinned as given.
 */
export async function resolveAndValidateHost(
  hostname: string,
  lookupFn: DnsLookupFn = defaultDnsLookup,
): Promise<ValidatedHost> {
  let host = hostname;
  if (host.startsWith("[") && host.endsWith("]")) host = host.slice(1, -1);
  host = host.replace(/\.+$/, "");
  if (host === "") throw new SsrfError("Host could not be resolved.");
  if (isIpLiteral(host)) {
    if (!isPublicIp(host)) throw privateBlockedError();
    const v4 = parseIpv4Octets(host);
    if (v4 !== null) {
      return { address: `${v4[0]}.${v4[1]}.${v4[2]}.${v4[3]}`, family: 4 };
    }
    if (parseIpv6Groups(host) !== null) return { address: host.toLowerCase(), family: 6 };
    throw new SsrfError("Host could not be resolved.");
  }
  let entries: readonly DnsAddress[];
  try {
    entries = await lookupFn(host);
  } catch {
    throw new SsrfError("Host could not be resolved.");
  }
  if (!Array.isArray(entries) || entries.length === 0) {
    throw new SsrfError("Host could not be resolved.");
  }
  for (const entry of entries) {
    if (entry === null || typeof entry !== "object") throw privateBlockedError();
    if (entry.family !== 4 && entry.family !== 6) throw privateBlockedError();
    if (typeof entry.address !== "string" || !isPublicIp(entry.address)) throw privateBlockedError();
  }
  const chosen = entries.find((entry) => entry.family === 4) ?? entries[0];
  if (chosen === undefined) throw new SsrfError("Host could not be resolved.");
  if (chosen.family === 4) {
    const octets = parseIpv4Octets(chosen.address);
    if (octets === null) throw privateBlockedError();
    return {
      address: `${octets[0]}.${octets[1]}.${octets[2]}.${octets[3]}`,
      family: 4,
    };
  }
  return { address: chosen.address, family: 6 };
}
