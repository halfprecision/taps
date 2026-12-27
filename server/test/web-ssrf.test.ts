import { describe, expect, test } from "bun:test";
import { gzipSync } from "node:zlib";
import type { WebConfig } from "../src/config/web.ts";
import { WebHttpError, webHttpFetch, type PinnedHttpRequest, type PinnedHttpRawResponse, type PinnedTransport } from "../src/web/http.ts";
import { WebService } from "../src/web/service.ts";
import {
  isIpLiteral,
  isPublicIp,
  isPublicIpv4Octets,
  parseIpv4Octets,
  parseIpv6Groups,
  resolveAndValidateHost,
  SsrfError,
  validatePublicUrl,
} from "../src/web/ssrf.ts";

const CGNAT_LOW = [100, 64, 0, 1].join(".");
const CGNAT_HIGH = [100, 127, 255, 254].join(".");
const MAPPED_CGNAT = `::ffff:${((100 << 8) | 64).toString(16)}:0001`;
const PUBLIC_V4 = "93.184.216.34";
const PUBLIC_V6 = "2606:2800:220:1:248:1893:25c8:1946";

function rawResponse(
  status: number,
  headers: Readonly<Record<string, string>> = {},
  body = "",
): PinnedHttpRawResponse {
  return { status, headers, body: Buffer.from(body), truncated: false };
}

describe("SSRF URL validation", () => {
  test("blocks non-http schemes, user info and reserved hostnames", () => {
    const blocked = [
      "file:///etc/passwd",
      "ftp://example.com/file",
      "data:text/html,hello",
      "javascript:alert(1)",
      "gopher://example.com/_test",
      "http://user:pass@example.com/",
      "http://user@example.com/",
      "http://localhost/",
      "http://localhost./",
      "http://sub.localhost/",
      "http://foo.local/",
      "http://bar.internal/",
      "http://metadata.google.internal/computeMetadata/v1/",
      "http://metadata.goog/",
      "http://example.com/a b",
      " http://example.com/",
      "",
    ];
    for (const url of blocked) {
      expect(validatePublicUrl(url).ok, url).toBe(false);
    }
    expect(validatePublicUrl(`https://example.com/${"a".repeat(2049)}`).ok).toBe(false);
    expect(validatePublicUrl("https://example.com/path?q=1").ok).toBe(true);
    expect(isIpLiteral("127.0.0.1")).toBe(true);
    expect(isIpLiteral("[::1]")).toBe(true);
    expect(isIpLiteral("example.com")).toBe(false);
  });

  test("blocks non-public IPv4 ranges including CGNAT", () => {
    const blocked = [
      "127.0.0.1",
      "127.255.255.254",
      "10.0.0.1",
      "172.16.0.1",
      "172.31.255.254",
      "192.168.1.1",
      CGNAT_LOW,
      CGNAT_HIGH,
      "169.254.169.254",
      "0.0.0.0",
      "224.0.0.1",
      "240.0.0.1",
      "255.255.255.255",
    ];
    for (const ip of blocked) {
      expect(isPublicIp(ip), ip).toBe(false);
      expect(validatePublicUrl(`http://${ip}/`).ok, ip).toBe(false);
    }
    expect(isPublicIp(PUBLIC_V4)).toBe(true);
    expect(isPublicIp("1.1.1.1")).toBe(true);
    expect(validatePublicUrl(`http://${PUBLIC_V4}/`).ok).toBe(true);
    expect(isPublicIpv4Octets(93, 184, 216, 34)).toBe(true);
    expect(isPublicIpv4Octets(100, 64, 0, 1)).toBe(false);
    expect(isPublicIpv4Octets(100, 127, 255, 254)).toBe(false);
    expect(isPublicIpv4Octets(100, 63, 0, 1)).toBe(true);
    expect(isPublicIpv4Octets(100, 128, 0, 1)).toBe(true);
  });

  test("parses and rejects alternative IPv4 notations", () => {
    expect(parseIpv4Octets("2130706433")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("0x7f000001")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("017700000001")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("0177.0.0.1")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("0x7f.0.0.1")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("127.1")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("127.0.1")).toEqual([127, 0, 0, 1]);
    expect(parseIpv4Octets("93.184.216.34")).toEqual([93, 184, 216, 34]);
    for (const bad of [
      "",
      " 127.0.0.1",
      "127.0.0.1 ",
      "-1",
      "256.0.0.1",
      "127.0.0.1x",
      "1.2.3.4.5",
      "08",
      "0x",
      "127..0.1",
    ]) {
      expect(parseIpv4Octets(bad), bad).toBeNull();
    }
    for (const alt of ["2130706433", "0x7f000001", "017700000001", "0177.0.0.1", "0x7f.0.0.1", "127.1"]) {
      expect(isPublicIp(alt), alt).toBe(false);
      expect(validatePublicUrl(`http://${alt}/`).ok, alt).toBe(false);
      expect(parseIpv6Groups(alt)).toBeNull();
    }
  });

  test("blocks non-public and special IPv6 addresses", () => {
    const blocked = [
      "::1",
      "::",
      "fc00::1",
      "fd12::1",
      "fe80::1",
      "fe80::1%eth0",
      "ff02::1",
      "::ffff:127.0.0.1",
      "::ffff:7f00:1",
      "::ffff:169.254.169.254",
      MAPPED_CGNAT,
      "::ffff:8.8.8.8",
      "64:ff9b::127.0.0.1",
      "2002:7f00:0001::",
      "2001:0000:4136:e378::",
      "2001:db8::1",
      "2001:2::1",
      "2001:10::1",
    ];
    for (const ip of blocked) {
      expect(isPublicIp(ip), ip).toBe(false);
      const url = `http://[${ip.replace(/%eth0$/, "")}]/`;
      if (!ip.includes("%")) expect(validatePublicUrl(url).ok, ip).toBe(false);
    }
    expect(isPublicIp(PUBLIC_V6)).toBe(true);
    expect(validatePublicUrl(`http://[${PUBLIC_V6}]/`).ok).toBe(true);
    expect(parseIpv6Groups(`[${PUBLIC_V6}]`)).not.toBeNull();
    expect(parseIpv6Groups("[::1]")).toEqual([0, 0, 0, 0, 0, 0, 0, 1]);
    expect(parseIpv6Groups("::ffff:127.0.0.1")).toEqual([0, 0, 0, 0, 0, 0xffff, 0x7f00, 1]);
    expect(parseIpv6Groups("64:ff9b::169.254.169.254")).toEqual([0x64, 0xff9b, 0, 0, 0, 0, 0xa9fe, 0xa9fe]);
    for (const bad of ["", "1::2::3", ":::", "12345::1", "::1%eth0", "1:2:3:4:5:6:7:8:9", "::1]"]) {
      expect(parseIpv6Groups(bad), bad).toBeNull();
    }
  });
});

describe("SSRF host resolution", () => {
  test("rejects multi-record DNS answers when any address is private", async () => {
    const lookup = async (): Promise<readonly { address: string; family: number }[]> => [
      { address: PUBLIC_V4, family: 4 },
      { address: "10.0.0.5", family: 4 },
    ];
    await expect(resolveAndValidateHost("mixed.example", lookup)).rejects.toBeInstanceOf(SsrfError);
    await expect(resolveAndValidateHost("empty.example", async () => [])).rejects.toThrow(
      "Host could not be resolved.",
    );
    await expect(
      resolveAndValidateHost("badfamily.example", async () => [{ address: PUBLIC_V4, family: 9 }]),
    ).rejects.toBeInstanceOf(SsrfError);
  });

  test("selects IPv4 first and validates literal hosts without DNS", async () => {
    const lookup = async (): Promise<readonly { address: string; family: number }[]> => [
      { address: PUBLIC_V6, family: 6 },
      { address: PUBLIC_V4, family: 4 },
    ];
    expect(await resolveAndValidateHost("example.com", lookup)).toEqual({
      address: PUBLIC_V4,
      family: 4,
    });
    expect(await resolveAndValidateHost("0x5db8d822", async () => [])).toEqual({
      address: PUBLIC_V4,
      family: 4,
    });
    expect(await resolveAndValidateHost(`[${PUBLIC_V6}]`, async () => [])).toEqual({
      address: PUBLIC_V6,
      family: 6,
    });
    await expect(resolveAndValidateHost("127.0.0.1", async () => [])).rejects.toThrow(
      "Access to private or non-public IP addresses is blocked.",
    );
    await expect(resolveAndValidateHost("[::1]", async () => [])).rejects.toBeInstanceOf(SsrfError);
  });
});

describe("pinned HTTP client", () => {
  test("validates every redirect hop before connecting", async () => {
    const targets = [
      "http://127.0.0.1/",
      "http://169.254.169.254/latest/meta-data/",
      "http://[::ffff:127.0.0.1]/",
      "http://private.example/",
    ];
    const lookup = async (hostname: string): Promise<readonly { address: string; family: number }[]> => {
      if (hostname === "public.example") return [{ address: PUBLIC_V4, family: 4 }];
      if (hostname === "private.example") return [{ address: "10.0.0.5", family: 4 }];
      throw new Error("unexpected lookup");
    };
    for (const target of targets) {
      for (const status of [301, 302, 307]) {
        const seen: PinnedHttpRequest[] = [];
        const transport: PinnedTransport = async (request) => {
          seen.push(request);
          return rawResponse(status, { location: target });
        };
        await expect(
          webHttpFetch({
            url: "https://public.example/start",
            lookup,
            transport,
            timeoutMs: 1000,
          }),
          `${status} ${target}`,
        ).rejects.toBeInstanceOf(SsrfError);
        expect(seen).toHaveLength(1);
      }
    }
  });

  test("pins DNS answers, preserves headers and restores method/header safety on redirects", async () => {
    const seen: PinnedHttpRequest[] = [];
    const lookup = async (): Promise<readonly { address: string; family: number }[]> => [
      { address: PUBLIC_V4, family: 4 },
    ];
    const transport: PinnedTransport = async (request) => {
      seen.push(request);
      if (seen.length === 1) {
        return rawResponse(303, { location: "https://other.example/done" });
      }
      return rawResponse(200, { "content-type": "text/plain" }, "ok");
    };
    const response = await webHttpFetch({
      url: "https://public.example/start",
      method: "POST",
      headers: {
        Authorization: "Bearer secret-token",
        Cookie: "session=abc",
        "X-Subscription-Token": "sub-key",
        "X-Custom": "kept",
      },
      body: "payload",
      lookup,
      transport,
      timeoutMs: 1000,
    });
    expect(response.status).toBe(200);
    expect(response.body.toString("utf8")).toBe("ok");
    expect(seen).toHaveLength(2);
    expect(seen[0]?.pinned).toEqual({ address: PUBLIC_V4, family: 4 });
    expect(seen[1]?.pinned).toEqual({ address: PUBLIC_V4, family: 4 });
    expect(seen[1]?.method).toBe("GET");
    expect(seen[1]?.body).toBeUndefined();
    const headers = seen[1]?.headers ?? {};
    expect(headers["Authorization"]).toBeUndefined();
    expect(headers["Cookie"]).toBeUndefined();
    expect(headers["X-Subscription-Token"]).toBeUndefined();
    expect(headers["X-Custom"]).toBe("kept");
  });

  test("enforces max redirects, byte cap propagation, timeout and abort", async () => {
    const lookup = async (): Promise<readonly { address: string; family: number }[]> => [
      { address: PUBLIC_V4, family: 4 },
    ];
    const loopTransport: PinnedTransport = async () =>
      rawResponse(302, { location: "https://public.example/next" });
    await expect(
      webHttpFetch({
        url: "https://public.example/start",
        lookup,
        transport: loopTransport,
        maxRedirects: 2,
        timeoutMs: 1000,
      }),
    ).rejects.toThrow("Too many redirects.");

    const truncatedTransport: PinnedTransport = async () => ({
      status: 200,
      headers: { "content-type": "text/plain" },
      body: Buffer.from("abc"),
      truncated: true,
    });
    const truncated = await webHttpFetch({
      url: "https://public.example/",
      lookup,
      transport: truncatedTransport,
      timeoutMs: 1000,
    });
    expect(truncated.truncated).toBe(true);
    expect(truncated.body.toString("utf8")).toBe("abc");

    const neverTransport: PinnedTransport = () => new Promise(() => {});
    await expect(
      webHttpFetch({
        url: "https://public.example/",
        lookup,
        transport: neverTransport,
        timeoutMs: 30,
      }),
    ).rejects.toThrow("timed out");

    const controller = new AbortController();
    const abortPromise = webHttpFetch({
      url: "https://public.example/",
      lookup,
      transport: neverTransport,
      timeoutMs: 1000,
      signal: controller.signal,
    });
    controller.abort();
    await expect(abortPromise).rejects.toThrow("aborted");
  });

  test("real transport enforces response and gzip bomb byte caps, Host and private-network rules", async () => {
    const payload = "a".repeat(4096);
    const compressed = gzipSync(Buffer.from(payload));
    let seenHost = "";
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch(request) {
        seenHost = request.headers.get("host") ?? "";
        const pathname = new URL(request.url).pathname;
        if (pathname === "/gzip") {
          return new Response(new Uint8Array(compressed), {
            headers: { "Content-Encoding": "gzip", "Content-Type": "text/plain" },
          });
        }
        if (pathname === "/redirect") {
          return new Response("no", { status: 302, headers: { location: "/gzip" } });
        }
        return new Response(payload, { headers: { "Content-Type": "text/plain" } });
      },
    });
    try {
      const hostUrl = `http://127.0.0.1:${server.port}`;
      const plain = await webHttpFetch({
        url: `${hostUrl}/plain`,
        allowPrivateNetwork: true,
        maxBytes: 100,
        timeoutMs: 2000,
      });
      expect(plain.status).toBe(200);
      expect(plain.truncated).toBe(true);
      expect(plain.body.length).toBe(100);
      expect(seenHost).toBe(`127.0.0.1:${server.port}`);

      const bomb = await webHttpFetch({
        url: `${hostUrl}/gzip`,
        allowPrivateNetwork: true,
        maxBytes: 128,
        timeoutMs: 2000,
      });
      expect(bomb.truncated).toBe(true);
      expect(bomb.body.length).toBe(128);
      expect(bomb.body.toString("utf8")).toBe("a".repeat(128));

      await expect(
        webHttpFetch({
          url: `${hostUrl}/redirect`,
          allowPrivateNetwork: true,
          timeoutMs: 2000,
        }),
      ).rejects.toBeInstanceOf(WebHttpError);
    } finally {
      await server.stop(true);
    }
  });

  test("owner-configured SearXNG private network exception never weakens web_fetch", async () => {
    const config: WebConfig = {
      searchProvider: "searxng",
      searxngUrl: "http://127.0.0.1:8080",
      timeoutSeconds: 5,
    };
    let called = false;
    const service = new WebService({
      config,
      transport: async () => {
        called = true;
        return rawResponse(200, { "content-type": "application/json" }, '{"results":[]}');
      },
    });
    const signal = new AbortController().signal;
    await expect(service.fetchPage("http://127.0.0.1:8080/", 1000, signal)).rejects.toBeInstanceOf(
      SsrfError,
    );
    await expect(service.fetchPage(`http://${CGNAT_LOW}/`, 1000, signal)).rejects.toBeInstanceOf(
      SsrfError,
    );
    expect(called).toBe(false);

    const results = await service.search("query", 3, signal);
    expect(called).toBe(true);
    expect(results.provider).toBe("searxng");
    expect(results.results).toEqual([]);
  });
});
