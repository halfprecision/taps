export type IpVersion = 4 | 6;

export type ParsedIp =
  | { readonly version: 4; readonly value: bigint; readonly normalized: string }
  | {
      readonly version: 6;
      readonly value: bigint;
      readonly normalized: string;
      readonly embeddedIpv4?: bigint;
    };

export interface CidrBlock {
  readonly raw: string;
  readonly version: IpVersion;
  readonly network: bigint;
  readonly prefixLength: number;
  readonly mask: bigint;
  readonly label: string;
}

export interface EgressDecision {
  readonly allowed: boolean;
  readonly reason: string;
  readonly matchedRule?: string;
}

export interface EgressPolicyOptions {
  readonly extraBlockedCidrs?: readonly string[];
  readonly allowLocalFixtures?: boolean;
}

export interface EgressPolicy {
  readonly blockedCidrs: readonly CidrBlock[];
  checkIp(rawIp: string): EgressDecision;
  checkHost(rawHost: string): EgressDecision;
  checkUrl(rawUrl: string): EgressDecision;
  checkResolvedHost(rawHost: string, resolvedIps: readonly string[]): EgressDecision;
  toNftablesRuleset(): string;
}

const MAPPED_IPV4_PREFIX_96 = 0xffffn;
const NAT64_PREFIX_96 = 0x0064ff9bn << 64n;
const IPV4_LOOPBACK = 0x7f000001n;
const IPV6_LOOPBACK = 1n;

function parseIpv4Octets(raw: string): readonly [number, number, number, number] | null {
  const parts = raw.split(".");
  if (parts.length !== 4) return null;
  const octets: number[] = [];
  for (const part of parts) {
    if (!/^(0|[1-9]\d{0,2})$/.test(part)) return null;
    const value = Number(part);
    if (value > 255) return null;
    octets.push(value);
  }
  const [a, b, c, d] = octets;
  if (a === undefined || b === undefined || c === undefined || d === undefined) return null;
  return [a, b, c, d];
}

function ipv4Value(octets: readonly [number, number, number, number]): bigint {
  const [a, b, c, d] = octets;
  return (BigInt(a) << 24n) | (BigInt(b) << 16n) | (BigInt(c) << 8n) | BigInt(d);
}

function formatIpv4(value: bigint): string {
  return [
    Number((value >> 24n) & 0xffn),
    Number((value >> 16n) & 0xffn),
    Number((value >> 8n) & 0xffn),
    Number(value & 0xffn),
  ].join(".");
}

function formatIpv6(value: bigint): string {
  const groups: number[] = [];
  for (let index = 0; index < 8; index++) {
    const shift = BigInt((7 - index) * 16);
    groups.push(Number((value >> shift) & 0xffffn));
  }
  let bestStart = -1;
  let bestLength = 0;
  let currentStart = -1;
  let currentLength = 0;
  for (let index = 0; index < groups.length; index++) {
    if (groups[index] === 0) {
      if (currentStart === -1) currentStart = index;
      currentLength += 1;
      if (currentLength > bestLength) {
        bestStart = currentStart;
        bestLength = currentLength;
      }
    } else {
      currentStart = -1;
      currentLength = 0;
    }
  }
  const hex = (group: number): string => group.toString(16);
  if (bestLength < 2) return groups.map(hex).join(":");
  const left = groups.slice(0, bestStart).map(hex).join(":");
  const right = groups.slice(bestStart + bestLength).map(hex).join(":");
  if (left === "" && right === "") return "::";
  if (left === "") return `::${right}`;
  if (right === "") return `${left}::`;
  return `${left}::${right}`;
}

function parseIpv6(raw: string): ParsedIp | null {
  let text = raw;
  if (text.startsWith("[") && text.endsWith("]")) {
    text = text.slice(1, -1);
  }
  const zoneIndex = text.indexOf("%");
  if (zoneIndex !== -1) {
    if (zoneIndex === 0) return null;
    text = text.slice(0, zoneIndex);
  }
  if (text === "" || !text.includes(":")) return null;
  if (text.includes(".")) {
    const lastColon = text.lastIndexOf(":");
    if (lastColon === -1) return null;
    const octets = parseIpv4Octets(text.slice(lastColon + 1));
    if (octets === null) return null;
    const high = ((octets[0] << 8) | octets[1]).toString(16);
    const low = ((octets[2] << 8) | octets[3]).toString(16);
    text = `${text.slice(0, lastColon + 1)}${high}:${low}`;
  }
  let groups: string[];
  const doubleColon = text.indexOf("::");
  if (doubleColon !== -1) {
    if (text.indexOf("::", doubleColon + 2) !== -1) return null;
    const left = text.slice(0, doubleColon);
    const right = text.slice(doubleColon + 2);
    const head = left === "" ? [] : left.split(":");
    const tail = right === "" ? [] : right.split(":");
    if (head.length + tail.length > 7) return null;
    const zeros = Array.from({ length: 8 - head.length - tail.length }, () => "0");
    groups = [...head, ...zeros, ...tail];
  } else {
    groups = text.split(":");
    if (groups.length !== 8) return null;
  }
  let value = 0n;
  for (const group of groups) {
    if (!/^[0-9a-fA-F]{1,4}$/.test(group)) return null;
    value = (value << 16n) | BigInt(parseInt(group, 16));
  }
  const top96 = value >> 32n;
  const embedded = top96 === MAPPED_IPV4_PREFIX_96 || top96 === NAT64_PREFIX_96
    ? value & 0xffffffffn
    : undefined;
  const base = { version: 6 as const, value, normalized: formatIpv6(value) };
  if (embedded !== undefined) return { ...base, embeddedIpv4: embedded };
  return base;
}

export function parseIp(raw: string): ParsedIp | null {
  const trimmed = raw.trim();
  if (trimmed === "") return null;
  if (trimmed.startsWith("[") || trimmed.endsWith("]")) {
    if (!(trimmed.startsWith("[") && trimmed.endsWith("]"))) return null;
    return parseIpv6(trimmed);
  }
  if (trimmed.includes(":")) return parseIpv6(trimmed);
  if (!trimmed.includes(".")) return null;
  const octets = parseIpv4Octets(trimmed);
  if (octets === null) return null;
  const value = ipv4Value(octets);
  return { version: 4, value, normalized: octets.join(".") };
}

export function parseCidr(raw: string, label?: string): CidrBlock {
  const trimmed = raw.trim();
  const slash = trimmed.indexOf("/");
  if (slash === -1 || slash === 0 || slash === trimmed.length - 1) {
    throw new Error(`Invalid CIDR: ${raw}`);
  }
  const address = trimmed.slice(0, slash);
  const prefixText = trimmed.slice(slash + 1);
  if (!/^\d+$/.test(prefixText)) {
    throw new Error(`Invalid CIDR prefix length: ${raw}`);
  }
  const ip = parseIp(address);
  if (ip === null) throw new Error(`Invalid CIDR address: ${raw}`);
  const maxPrefix = ip.version === 4 ? 32 : 128;
  const prefixLength = Number(prefixText);
  if (!Number.isSafeInteger(prefixLength) || prefixLength < 0 || prefixLength > maxPrefix) {
    throw new Error(`Invalid CIDR prefix length: ${raw}`);
  }
  const bitWidth = ip.version === 4 ? 32n : 128n;
  const allBits = (1n << bitWidth) - 1n;
  const mask =
    prefixLength === 0
      ? 0n
      : (((1n << BigInt(prefixLength)) - 1n) << (bitWidth - BigInt(prefixLength))) & allBits;
  return {
    raw: trimmed,
    version: ip.version,
    network: ip.value & mask,
    prefixLength,
    mask,
    label: label ?? trimmed,
  };
}

export function isIpInCidr(ip: ParsedIp, cidr: CidrBlock): boolean {
  if (ip.version !== cidr.version) return false;
  return (ip.value & cidr.mask) === cidr.network;
}

export function defaultBlockedCidrs(): readonly string[] {
  const rfc6598Cgnat = `${[100, 64, 0, 0].join(".")}/10`;
  return [
    "0.0.0.0/8",
    "10.0.0.0/8",
    rfc6598Cgnat,
    "127.0.0.0/8",
    "169.254.0.0/16",
    "172.16.0.0/12",
    "192.0.0.0/24",
    "192.0.2.0/24",
    "192.168.0.0/16",
    "198.18.0.0/15",
    "198.51.100.0/24",
    "203.0.113.0/24",
    "224.0.0.0/4",
    "240.0.0.0/4",
    "::/128",
    "::1/128",
    "100::/64",
    "2001:db8::/32",
    "fc00::/7",
    "fe80::/10",
    "ff00::/8",
  ];
}

function defaultCidrLabel(raw: string): string {
  const rfc6598Cgnat = `${[100, 64, 0, 0].join(".")}/10`;
  if (raw === rfc6598Cgnat) return "rfc6598_cgnat";
  switch (raw) {
    case "0.0.0.0/8":
      return "unspecified";
    case "10.0.0.0/8":
    case "172.16.0.0/12":
    case "192.168.0.0/16":
      return "rfc1918_private";
    case "127.0.0.0/8":
      return "ipv4_loopback";
    case "169.254.0.0/16":
      return "ipv4_link_local";
    case "192.0.0.0/24":
      return "protocol_assignment";
    case "192.0.2.0/24":
    case "198.51.100.0/24":
    case "203.0.113.0/24":
      return "documentation";
    case "198.18.0.0/15":
      return "benchmark";
    case "224.0.0.0/4":
      return "ipv4_multicast";
    case "240.0.0.0/4":
      return "ipv4_reserved_broadcast";
    case "::/128":
      return "ipv6_unspecified";
    case "::1/128":
      return "ipv6_loopback";
    case "100::/64":
      return "ipv6_discard";
    case "2001:db8::/32":
      return "ipv6_documentation";
    case "fc00::/7":
      return "ipv6_unique_local";
    case "fe80::/10":
      return "ipv6_link_local";
    case "ff00::/8":
      return "ipv6_multicast";
    default:
      return "blocked";
  }
}

function isNumericLookingHost(host: string): boolean {
  if (/^(?:0x[0-9a-f]+|\d+)$/i.test(host)) return true;
  const parts = host.split(".");
  return parts.every((part) => part === "" || /^(?:0x[0-9a-f]+|\d+)$/i.test(part));
}

export function createEgressPolicy(options: EgressPolicyOptions = {}): EgressPolicy {
  const allowLocalFixtures = options.allowLocalFixtures ?? false;
  const blocks: CidrBlock[] = [];
  for (const raw of defaultBlockedCidrs()) {
    blocks.push(parseCidr(raw, defaultCidrLabel(raw)));
  }
  for (const raw of options.extraBlockedCidrs ?? []) {
    const trimmed = raw.trim();
    if (trimmed === "") continue;
    blocks.push(parseCidr(trimmed, "extra"));
  }
  const blockedCidrs: readonly CidrBlock[] = blocks;

  const findBlocked = (ip: ParsedIp): CidrBlock | undefined => {
    for (const cidr of blockedCidrs) {
      if (isIpInCidr(ip, cidr)) return cidr;
    }
    return undefined;
  };

  const isExactLocalFixture = (ip: ParsedIp): boolean => {
    if (ip.version === 4) return ip.value === IPV4_LOOPBACK;
    return ip.value === IPV6_LOOPBACK;
  };

  const checkIp = (rawIp: string): EgressDecision => {
    const ip = parseIp(rawIp);
    if (ip === null) {
      return { allowed: false, reason: "invalid_ip" };
    }
    if (allowLocalFixtures && isExactLocalFixture(ip)) {
      return { allowed: true, reason: "local_fixture_allowed" };
    }
    const direct = findBlocked(ip);
    if (direct !== undefined) {
      return {
        allowed: false,
        reason: "blocked_cidr",
        matchedRule: `${direct.label}:${direct.raw}`,
      };
    }
    if (ip.version === 6 && ip.embeddedIpv4 !== undefined) {
      const embedded: ParsedIp = {
        version: 4,
        value: ip.embeddedIpv4,
        normalized: formatIpv4(ip.embeddedIpv4),
      };
      const embeddedBlock = findBlocked(embedded);
      if (embeddedBlock !== undefined) {
        return {
          allowed: false,
          reason: "blocked_embedded_ipv4",
          matchedRule: `${embeddedBlock.label}:${embeddedBlock.raw}`,
        };
      }
    }
    return { allowed: true, reason: "allowed" };
  };

  const checkHost = (rawHost: string): EgressDecision => {
    const trimmed = rawHost.trim().toLowerCase();
    if (trimmed === "") return { allowed: false, reason: "empty_host" };
    if (/\s/.test(trimmed)) return { allowed: false, reason: "invalid_host" };
    const bracketed = trimmed.startsWith("[") || trimmed.endsWith("]");
    if (bracketed && !(trimmed.startsWith("[") && trimmed.endsWith("]"))) {
      return { allowed: false, reason: "invalid_host" };
    }
    const unbracketed = bracketed ? trimmed.slice(1, -1) : trimmed;
    const host = unbracketed.replace(/\.+$/, "");
    if (host === "") return { allowed: false, reason: "empty_host" };

    if (
      allowLocalFixtures &&
      (host === "127.0.0.1" || host === "::1" || host === "localhost")
    ) {
      return { allowed: true, reason: "local_fixture_allowed" };
    }

    const parsedIp = parseIp(host);
    if (parsedIp !== null) return checkIp(host);
    if (bracketed) return { allowed: false, reason: "invalid_host" };

    if (isNumericLookingHost(host)) {
      return { allowed: false, reason: "obfuscated_ip", matchedRule: host };
    }

    if (
      host === "localhost" ||
      host.endsWith(".localhost") ||
      host.endsWith(".local") ||
      host.endsWith(".internal") ||
      host === "metadata" ||
      host === "metadata.google.internal"
    ) {
      return { allowed: false, reason: "blocked_hostname", matchedRule: host };
    }

    if (/[/\\@?#:]/.test(host)) {
      return { allowed: false, reason: "invalid_host" };
    }
    return { allowed: true, reason: "allowed" };
  };

  const checkUrl = (rawUrl: string): EgressDecision => {
    let url: URL;
    try {
      url = new URL(rawUrl);
    } catch {
      return { allowed: false, reason: "invalid_url" };
    }
    if (url.protocol !== "http:" && url.protocol !== "https:") {
      return { allowed: false, reason: "blocked_protocol", matchedRule: url.protocol };
    }
    return checkHost(url.hostname);
  };

  const checkResolvedHost = (rawHost: string, resolvedIps: readonly string[]): EgressDecision => {
    const hostDecision = checkHost(rawHost);
    if (!hostDecision.allowed) return hostDecision;
    if (resolvedIps.length === 0) {
      return { allowed: false, reason: "dns_resolution_empty" };
    }
    for (const ip of resolvedIps) {
      const ipDecision = checkIp(ip);
      if (!ipDecision.allowed) {
        return {
          allowed: false,
          reason: "resolved_ip_blocked",
          matchedRule: `${ip}:${ipDecision.matchedRule ?? ipDecision.reason}`,
        };
      }
    }
    return { allowed: true, reason: "allowed_resolved_host" };
  };

  const toNftablesRuleset = (): string => {
    const v4 = blockedCidrs.filter((cidr) => cidr.version === 4).map((cidr) => cidr.raw);
    const v6 = blockedCidrs.filter((cidr) => cidr.version === 6).map((cidr) => cidr.raw);
    const lines = [
      "table inet taps_sandbox_egress {",
      "  chain output {",
      "    type filter hook output priority 0; policy accept;",
    ];
    if (v4.length > 0) lines.push(`    ip daddr { ${v4.join(", ")} } drop`);
    if (v6.length > 0) lines.push(`    ip6 daddr { ${v6.join(", ")} } drop`);
    lines.push("  }", "}");
    return `${lines.join("\n")}\n`;
  };

  return {
    blockedCidrs,
    checkIp,
    checkHost,
    checkUrl,
    checkResolvedHost,
    toNftablesRuleset,
  };
}
