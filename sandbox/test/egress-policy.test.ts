import { describe, expect, test } from "bun:test";
import {
  createEgressPolicy,
  defaultBlockedCidrs,
  isIpInCidr,
  parseCidr,
  parseIp,
} from "../controller/egress-policy.ts";

const CGNAT_FIRST = [100, 64, 0, 1].join(".");
const CGNAT_LAST = [100, 127, 255, 254].join(".");
const CGNAT_CIDR = `${[100, 64, 0, 0].join(".")}/10`;
const PUBLIC_V4 = "93.184.216.34";
const PUBLIC_V6 = "2606:2800:220:1:248:1893:25c8:1946";

describe("default blocklist and parsing helpers", () => {
  test("defaultBlockedCidrs includes IPv4, CGNAT, and IPv6 ranges", () => {
    const cidrs = defaultBlockedCidrs();
    expect(cidrs).toContain(CGNAT_CIDR);
    expect(cidrs).toContain("10.0.0.0/8");
    expect(cidrs).toContain("127.0.0.0/8");
    expect(cidrs).toContain("169.254.0.0/16");
    expect(cidrs).toContain("172.16.0.0/12");
    expect(cidrs).toContain("192.168.0.0/16");
    expect(cidrs).toContain("::1/128");
    expect(cidrs).toContain("fc00::/7");
    expect(cidrs).toContain("fe80::/10");
    expect(cidrs).toContain("ff00::/8");
  });

  test("parseIp handles IPv4, IPv6, brackets, zones, and embedded IPv4", () => {
    const v4 = parseIp("93.184.216.34");
    expect(v4?.version).toBe(4);
    expect(v4?.normalized).toBe("93.184.216.34");

    const bracketed = parseIp("[::1]");
    expect(bracketed?.version).toBe(6);
    expect(bracketed?.normalized).toBe("::1");

    const zoned = parseIp("fe80::1%eth0");
    expect(zoned?.version).toBe(6);
    expect(zoned?.normalized).toBe("fe80::1");

    const mappedDotted = parseIp("::ffff:127.0.0.1");
    expect(mappedDotted?.version).toBe(6);
    expect(mappedDotted?.version === 6 ? mappedDotted.embeddedIpv4 : undefined).toBe(0x7f000001n);

    const mappedHex = parseIp("::ffff:7f00:1");
    expect(mappedHex?.version === 6 ? mappedHex.embeddedIpv4 : undefined).toBe(0x7f000001n);

    const nat64 = parseIp("64:ff9b::0a00:0001");
    expect(nat64?.version === 6 ? nat64.embeddedIpv4 : undefined).toBe(0x0a000001n);

    expect(parseIp("not-an-ip")).toBeNull();
    expect(parseIp("0177.0.0.1")).toBeNull();
    expect(parseIp("1.2.3")).toBeNull();
  });

  test("parseCidr and isIpInCidr match network membership", () => {
    const cidr = parseCidr("93.184.216.0/24", "test");
    expect(cidr.version).toBe(4);
    expect(cidr.prefixLength).toBe(24);
    expect(cidr.label).toBe("test");
    const ip = parseIp("93.184.216.34");
    expect(ip).not.toBeNull();
    if (ip !== null) expect(isIpInCidr(ip, cidr)).toBe(true);
    const outside = parseIp("93.184.217.1");
    if (outside !== null) expect(isIpInCidr(outside, cidr)).toBe(false);
    expect(() => parseCidr("93.184.216.0/33")).toThrow();
    expect(() => parseCidr("not-a-cidr")).toThrow();
  });
});

describe("default egress policy", () => {
  const policy = createEgressPolicy();

  test("blocks private, loopback, link-local, CGNAT, multicast, and reserved IPv4", () => {
    const blocked = [
      "0.0.0.0",
      "10.0.0.1",
      "172.16.0.1",
      "172.31.255.254",
      "192.168.1.1",
      "127.0.0.1",
      "127.1.2.3",
      "169.254.169.254",
      CGNAT_FIRST,
      CGNAT_LAST,
      "192.0.0.1",
      "192.0.2.1",
      "198.18.0.1",
      "198.51.100.1",
      "203.0.113.1",
      "224.0.0.1",
      "255.255.255.255",
    ];
    for (const ip of blocked) {
      const decision = policy.checkIp(ip);
      expect(decision.allowed).toBe(false);
      expect(decision.reason).toBe("blocked_cidr");
      expect(decision.matchedRule).toBeDefined();
    }
  });

  test("allows public IPv4 including addresses just outside CGNAT", () => {
    for (const ip of [PUBLIC_V4, "1.1.1.1", [100, 63, 255, 255].join("."), [100, 128, 0, 1].join(".")]) {
      const decision = policy.checkIp(ip);
      expect(decision.allowed).toBe(true);
    }
  });

  test("blocks IPv6 loopback, unspecified, ULA, link-local, multicast, and documentation", () => {
    for (const ip of [
      "::1",
      "::",
      "fc00::1",
      "fd00::1",
      "fe80::1",
      "fe80::1%eth0",
      "ff02::1",
      "2001:db8::1",
      "100::1",
    ]) {
      const decision = policy.checkIp(ip);
      expect(decision.allowed).toBe(false);
    }
  });

  test("blocks IPv4-mapped IPv6 addresses in dotted, hex, and full forms", () => {
    const blocked = [
      "::ffff:127.0.0.1",
      "::ffff:169.254.169.254",
      "::ffff:10.0.0.1",
      "::ffff:7f00:1",
      "::ffff:a9fe:a9fe",
      "::ffff:0a00:0001",
      "0:0:0:0:0:ffff:0a00:0001",
      `::ffff:${CGNAT_FIRST}`,
      "::ffff:6440:1",
    ];
    for (const ip of blocked) {
      const decision = policy.checkIp(ip);
      expect(decision.allowed).toBe(false);
      expect(decision.reason).toBe("blocked_embedded_ipv4");
    }
    expect(policy.checkIp("::ffff:93.184.216.34").allowed).toBe(true);
  });

  test("blocks NAT64 well-known prefix addresses embedding blocked IPv4", () => {
    const blocked = [
      "64:ff9b::127.0.0.1",
      "64:ff9b::a9fe:a9fe",
      "64:ff9b::0a00:0001",
      `64:ff9b::${CGNAT_FIRST}`,
    ];
    for (const ip of blocked) {
      const decision = policy.checkIp(ip);
      expect(decision.allowed).toBe(false);
      expect(decision.reason).toBe("blocked_embedded_ipv4");
    }
    expect(policy.checkIp("64:ff9b::93.184.216.34").allowed).toBe(true);
  });

  test("allows public IPv6", () => {
    expect(policy.checkIp(PUBLIC_V6).allowed).toBe(true);
    expect(policy.checkIp("2606:4700:4700::1111").allowed).toBe(true);
  });

  test("fails closed on unparseable IP strings", () => {
    expect(policy.checkIp("").allowed).toBe(false);
    expect(policy.checkIp("example.com").allowed).toBe(false);
    expect(policy.checkIp("999.1.1.1").allowed).toBe(false);
    expect(policy.checkIp("1::2::3").allowed).toBe(false);
  });

  test("checkHost rejects obfuscated numeric forms and local hostnames", () => {
    for (const host of [
      "0x7f000001",
      "2130706433",
      "0177.0.0.1",
      "127.1",
      "localhost",
      "foo.localhost",
      "printer.local",
      "service.internal",
      "metadata",
      "metadata.google.internal",
      "127.0.0.1",
      "[::1]",
      "169.254.169.254",
    ]) {
      expect(policy.checkHost(host).allowed).toBe(false);
    }
    expect(policy.checkHost("EXAMPLE.COM.").allowed).toBe(true);
    expect(policy.checkHost("sub.example.org").allowed).toBe(true);
  });

  test("checkHost rejects empty and malformed hosts", () => {
    expect(policy.checkHost("").allowed).toBe(false);
    expect(policy.checkHost("   ").allowed).toBe(false);
    expect(policy.checkHost("bad host").allowed).toBe(false);
    expect(policy.checkHost("[127.0.0.1]").allowed).toBe(false);
    expect(policy.checkHost("[not-ipv6]").allowed).toBe(false);
  });

  test("checkUrl allows only http and https URLs to allowed hosts", () => {
    expect(policy.checkUrl("https://example.com/path").allowed).toBe(true);
    expect(policy.checkUrl("http://example.com:8080/").allowed).toBe(true);
    expect(policy.checkUrl("file:///etc/passwd").allowed).toBe(false);
    expect(policy.checkUrl("ftp://example.com/file").allowed).toBe(false);
    expect(policy.checkUrl("javascript:alert(1)").allowed).toBe(false);
    expect(policy.checkUrl("not a url").allowed).toBe(false);
    expect(policy.checkUrl("http://127.0.0.1/").allowed).toBe(false);
    expect(policy.checkUrl("http://169.254.169.254/latest/meta-data").allowed).toBe(false);
    expect(policy.checkUrl("http://2130706433/").allowed).toBe(false);
    expect(policy.checkUrl(`http://${CGNAT_FIRST}/`).allowed).toBe(false);
    expect(policy.checkUrl("http://[::1]:3000/").allowed).toBe(false);
  });

  test("checkResolvedHost fails closed on empty or mixed resolutions", () => {
    expect(policy.checkResolvedHost("example.com", []).allowed).toBe(false);
    expect(policy.checkResolvedHost("example.com", [PUBLIC_V4, "10.0.0.1"]).allowed).toBe(false);
    expect(policy.checkResolvedHost("example.com", ["10.0.0.1", PUBLIC_V4]).allowed).toBe(false);
    expect(policy.checkResolvedHost("example.com", [PUBLIC_V4, PUBLIC_V6]).allowed).toBe(true);
    expect(policy.checkResolvedHost("localhost", [PUBLIC_V4]).allowed).toBe(false);
    expect(policy.checkResolvedHost("example.com", [CGNAT_FIRST]).allowed).toBe(false);
    expect(policy.checkResolvedHost("example.com", ["::ffff:7f00:1"]).allowed).toBe(false);
  });

  test("allowLocalFixtures only permits exact loopback fixtures", () => {
    const local = createEgressPolicy({ allowLocalFixtures: true });
    expect(local.checkIp("127.0.0.1").allowed).toBe(true);
    expect(local.checkIp("::1").allowed).toBe(true);
    expect(local.checkIp("127.0.0.2").allowed).toBe(false);
    expect(local.checkHost("127.0.0.1").allowed).toBe(true);
    expect(local.checkHost("localhost").allowed).toBe(true);
    expect(local.checkHost("[::1]").allowed).toBe(true);
    expect(local.checkHost("foo.localhost").allowed).toBe(false);
    expect(local.checkUrl("http://127.0.0.1:8080/fixture").allowed).toBe(true);
    expect(local.checkUrl("http://localhost:8080/fixture").allowed).toBe(true);
    expect(local.checkIp("10.0.0.1").allowed).toBe(false);
    expect(local.checkIp("169.254.169.254").allowed).toBe(false);
    expect(local.checkIp(CGNAT_FIRST).allowed).toBe(false);
    expect(local.checkIp("::ffff:127.0.0.1").allowed).toBe(false);
    expect(local.checkUrl("http://169.254.169.254/").allowed).toBe(false);
    expect(local.checkHost("metadata.google.internal").allowed).toBe(false);
  });

  test("extraBlockedCidrs are enforced and invalid CIDRs throw", () => {
    const extra = createEgressPolicy({ extraBlockedCidrs: ["93.184.216.0/24", "2606:4700::/32"] });
    const v4Decision = extra.checkIp(PUBLIC_V4);
    expect(v4Decision.allowed).toBe(false);
    expect(v4Decision.matchedRule).toContain("extra");
    expect(extra.checkIp("2606:4700:4700::1111").allowed).toBe(false);
    expect(extra.checkIp("1.1.1.1").allowed).toBe(true);
    expect(() => createEgressPolicy({ extraBlockedCidrs: ["not-a-cidr"] })).toThrow();
  });

  test("toNftablesRuleset emits IPv4 and IPv6 drop rules", () => {
    const ruleset = policy.toNftablesRuleset();
    expect(ruleset).toContain("table inet taps_sandbox_egress {");
    expect(ruleset).toContain("chain output {");
    expect(ruleset).toContain("ip daddr {");
    expect(ruleset).toContain("ip6 daddr {");
    expect(ruleset).toContain(CGNAT_CIDR);
    expect(ruleset).toContain("10.0.0.0/8");
    expect(ruleset).toContain("fc00::/7");
    expect(ruleset).toContain("drop");
    expect(ruleset.trimEnd().endsWith("}")).toBe(true);
  });
});
