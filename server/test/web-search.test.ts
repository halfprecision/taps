import { describe, expect, test } from "bun:test";
import { ConfigError, loadConfig } from "../src/config/config.ts";
import {
  DEFAULT_WEB_CONFIG,
  DEFAULT_WEB_MAX_REDIRECTS,
  DEFAULT_WEB_MAX_RESPONSE_BYTES,
  DEFAULT_WEB_TIMEOUT_SECONDS,
  readWebConfig,
  resolveActiveSearchProvider,
  toPublicWebConfig,
  type WebConfig,
} from "../src/config/web.ts";
import {
  DEFAULT_SEARCH_COUNT,
  executeWebSearch,
  MAX_SEARCH_COUNT,
  parseBraveSearchJson,
  parseDuckDuckGoHtml,
  parseSearxngSearchJson,
  parseTavilySearchJson,
  type WebSearchHttpFetch,
} from "../src/web/search.ts";
import type { WebHttpOptions, WebHttpResponse } from "../src/web/http.ts";
import { parseWebToolArguments } from "../src/turns/web-tools.ts";

function expectConfigError(fn: () => unknown, fragment: string): ConfigError {
  try {
    fn();
  } catch (error) {
    expect(error).toBeInstanceOf(ConfigError);
    expect((error as ConfigError).message).toContain(fragment);
    return error as ConfigError;
  }
  throw new Error("expected ConfigError");
}

function response(
  body: string,
  status = 200,
  headers: Readonly<Record<string, string>> = {},
): WebHttpResponse {
  return {
    status,
    finalUrl: "https://example.com/",
    contentType: headers["content-type"] ?? "application/json",
    headers,
    body: Buffer.from(body),
    truncated: false,
  };
}

const signal = new AbortController().signal;

describe("web config", () => {
  test("defaults to auto and DuckDuckGo with a 15 second timeout", () => {
    expect(DEFAULT_WEB_TIMEOUT_SECONDS).toBe(15);
    expect(DEFAULT_WEB_MAX_RESPONSE_BYTES).toBe(2 * 1024 * 1024);
    expect(DEFAULT_WEB_MAX_REDIRECTS).toBe(5);
    expect(readWebConfig({})).toEqual(DEFAULT_WEB_CONFIG);
    expect(resolveActiveSearchProvider(DEFAULT_WEB_CONFIG)).toBe("duckduckgo");
    const loaded = loadConfig({});
    expect(loaded.web).toEqual(DEFAULT_WEB_CONFIG);
  });

  test("auto picks SearXNG, then Brave, then Tavily, then DuckDuckGo", () => {
    expect(
      resolveActiveSearchProvider({
        searchProvider: "auto",
        searxngUrl: "https://search.example",
        braveApiKey: "b",
        tavilyApiKey: "t",
        timeoutSeconds: 15,
      }),
    ).toBe("searxng");
    expect(
      resolveActiveSearchProvider({
        searchProvider: "auto",
        braveApiKey: "b",
        tavilyApiKey: "t",
        timeoutSeconds: 15,
      }),
    ).toBe("brave");
    expect(
      resolveActiveSearchProvider({
        searchProvider: "auto",
        tavilyApiKey: "t",
        timeoutSeconds: 15,
      }),
    ).toBe("tavily");
    expect(resolveActiveSearchProvider({ searchProvider: "auto", timeoutSeconds: 15 })).toBe(
      "duckduckgo",
    );
  });

  test("reads explicit providers, keys, trimmed URL and timeout", () => {
    const brave = readWebConfig({
      TAPS_WEB_SEARCH_PROVIDER: "  BrAvE ",
      TAPS_BRAVE_SEARCH_API_KEY: "  brave-key  ",
      TAPS_WEB_TIMEOUT_SECONDS: " 30 ",
    });
    expect(brave).toEqual({
      searchProvider: "brave",
      braveApiKey: "brave-key",
      timeoutSeconds: 30,
    });

    const tavily = readWebConfig({
      TAPS_WEB_SEARCH_PROVIDER: "tavily",
      TAPS_TAVILY_API_KEY: "tavily-key",
      TAPS_BRAVE_SEARCH_API_KEY: "   ",
      TAPS_WEB_TIMEOUT_SECONDS: "",
    });
    expect(tavily).toEqual({
      searchProvider: "tavily",
      tavilyApiKey: "tavily-key",
      timeoutSeconds: 15,
    });
    expect("braveApiKey" in tavily).toBe(false);

    const searxng = readWebConfig({
      TAPS_WEB_SEARCH_PROVIDER: "searxng",
      TAPS_SEARXNG_URL: "  https://search.example/searx///  ",
      TAPS_WEB_TIMEOUT_SECONDS: "1",
    });
    expect(searxng).toEqual({
      searchProvider: "searxng",
      searxngUrl: "https://search.example/searx",
      timeoutSeconds: 1,
    });
    expect(readWebConfig({ TAPS_WEB_TIMEOUT_SECONDS: "60" }).timeoutSeconds).toBe(60);
  });

  test("validates provider, keys, URL and timeout without echoing secrets", () => {
    const error = expectConfigError(
      () => readWebConfig({ TAPS_WEB_SEARCH_PROVIDER: "google" }),
      "TAPS_WEB_SEARCH_PROVIDER",
    );
    expect(error.message).not.toContain("google");

    expectConfigError(
      () => readWebConfig({ TAPS_WEB_SEARCH_PROVIDER: "brave" }),
      "TAPS_WEB_SEARCH_PROVIDER=brave requires TAPS_BRAVE_SEARCH_API_KEY to be set.",
    );
    expectConfigError(
      () => readWebConfig({ TAPS_WEB_SEARCH_PROVIDER: "tavily" }),
      "TAPS_WEB_SEARCH_PROVIDER=tavily requires TAPS_TAVILY_API_KEY to be set.",
    );
    expectConfigError(
      () => readWebConfig({ TAPS_WEB_SEARCH_PROVIDER: "searxng" }),
      "TAPS_WEB_SEARCH_PROVIDER=searxng requires TAPS_SEARXNG_URL to be set.",
    );

    for (const value of [
      "not a url",
      "ftp://search.example",
      "https://user:pass@search.example",
      "https://search.example/?a=1",
    ]) {
      const urlError = expectConfigError(
        () => readWebConfig({ TAPS_SEARXNG_URL: value }),
        "TAPS_SEARXNG_URL",
      );
      expect(urlError.message).not.toContain("search.example");
      expect(urlError.message).not.toContain("pass");
    }

    for (const value of ["0", "61", "abc", "15.5", "-2"]) {
      expectConfigError(
        () => readWebConfig({ TAPS_WEB_TIMEOUT_SECONDS: value }),
        "TAPS_WEB_TIMEOUT_SECONDS",
      );
    }

    const planted = "test-brave-000000";
    const tavilyPlanted = "test-tavily-000000";
    const timeoutError = expectConfigError(
      () =>
        readWebConfig({
          TAPS_BRAVE_SEARCH_API_KEY: planted,
          TAPS_TAVILY_API_KEY: tavilyPlanted,
          TAPS_WEB_TIMEOUT_SECONDS: "999",
        }),
      "TAPS_WEB_TIMEOUT_SECONDS",
    );
    expect(timeoutError.message).not.toContain(planted);
    expect(timeoutError.message).not.toContain(tavilyPlanted);
  });

  test("public config exposes provider availability and sources without keys", () => {
    const config: WebConfig = {
      searchProvider: "auto",
      braveApiKey: "secret-brave",
      tavilyApiKey: "secret-tavily",
      searxngUrl: "http://10.0.0.9:8080",
      timeoutSeconds: 20,
    };
    const publicConfig = toPublicWebConfig(config);
    expect(publicConfig).toEqual({
      search: {
        activeProvider: "searxng",
        configuredProvider: "auto",
        provider: "auto",
        providers: {
          duckduckgo: { configured: true, requiresKey: false },
          brave: { configured: true, requiresKey: true },
          tavily: { configured: true, requiresKey: true },
          searxng: { configured: true, requiresKey: false },
        },
        timeoutSeconds: 20,
        hasBraveApiKey: true,
        hasTavilyApiKey: true,
        braveApiKeySource: "env",
        tavilyApiKeySource: "env",
        searxngUrl: "http://10.0.0.9:8080",
        searxngUrlSource: "env",
        canManage: false,
        requiresAdminToken: false,
      },
      fetch: {
        enabled: true,
        timeoutSeconds: 20,
        maxResponseBytes: 2 * 1024 * 1024,
        maxRedirects: 5,
      },
    });
    const serialized = JSON.stringify(publicConfig);
    expect(serialized).not.toContain("secret-brave");
    expect(serialized).not.toContain("secret-tavily");
  });
});

describe("DuckDuckGo HTML parser", () => {
  test("parses standard results, unwraps uddg links, decodes entities and drops ads", () => {
    const html = `
      <div class="result">
        <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage%3Fa%3D1&amp;rut=abc">Example &amp; Title</a>
        <a class="result__snippet" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage">Snippet <b>one</b> &mdash; here</a>
      </div>
      <div class="result">
        <a class="result__a" href="https://duckduckgo.com/y.js?ad=1">Ad title</a>
        <a class="result__snippet">Buy now</a>
      </div>
      <div class="result">
        <a class="result__a" href="https://other.example/direct">Direct result</a>
        <div class="result__snippet">Second snippet</div>
      </div>`;
    const parsed = parseDuckDuckGoHtml(html, 5);
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.results).toEqual([
      {
        title: "Example & Title",
        url: "https://example.com/page?a=1",
        snippet: "Snippet one — here",
      },
      { title: "Direct result", url: "https://other.example/direct", snippet: "Second snippet" },
    ]);
    const limited = parseDuckDuckGoHtml(html, 1);
    expect(limited.ok).toBe(true);
    if (limited.ok) expect(limited.results).toHaveLength(1);
  });

  test("supports Lite table results and caps text length", () => {
    const html = `
      <table>
        <tr>
          <td><a rel="nofollow" href="https://lite.example/a" class='result-link'>${"T".repeat(400)}</a></td>
          <td class='result-snippet'>${"S".repeat(600)}</td>
        </tr>
      </table>`;
    const parsed = parseDuckDuckGoHtml(html, 5);
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.results).toHaveLength(1);
    expect(parsed.results[0]?.url).toBe("https://lite.example/a");
    expect(parsed.results[0]?.title.length).toBe(300);
    expect(parsed.results[0]?.snippet.length).toBe(500);
  });

  test("rejects bot challenge pages and tolerates malformed or empty HTML", () => {
    for (const html of [
      "<div class='anomaly-modal'>challenge</div>",
      "<p>Bots use DuckDuckGo too</p>",
      "<form action='/?cc=botnet'></form>",
      "<form id='captcha'>captcha</form>",
    ]) {
      expect(parseDuckDuckGoHtml(html, 5)).toEqual({
        ok: false,
        reason:
          "DuckDuckGo returned a rate-limit or bot challenge page. Try again shortly or configure Brave, Tavily, or SearXNG.",
      });
    }
    expect(parseDuckDuckGoHtml("<html><body><div <<broken", 5)).toEqual({ ok: true, results: [] });
    expect(parseDuckDuckGoHtml("", 5)).toEqual({ ok: true, results: [] });
  });
});

describe("search JSON parsers", () => {
  test("parse provider result lists and reject malformed payloads", () => {
    const brave = parseBraveSearchJson(
      JSON.stringify({
        web: {
          results: [
            { title: "Brave <b>One</b>", url: "https://one.example/", description: "A &amp; B" },
            { title: 5, url: "javascript:alert(1)", description: "bad" },
          ],
        },
      }),
      5,
    );
    expect(brave).toEqual({
      ok: true,
      results: [{ title: "Brave One", url: "https://one.example/", snippet: "A & B" }],
    });

    const tavily = parseTavilySearchJson(
      JSON.stringify({
        results: [{ title: "Tavily", url: "https://t.example/", content: "Content" }],
      }),
      5,
    );
    expect(tavily).toEqual({
      ok: true,
      results: [{ title: "Tavily", url: "https://t.example/", snippet: "Content" }],
    });

    const searxng = parseSearxngSearchJson(
      JSON.stringify({
        results: [
          { title: "SearX", url: "https://s.example/", content: "Snippet" },
          { title: "SearX 2", url: "https://s.example/2", snippet: "Alt" },
        ],
      }),
      1,
    );
    expect(searxng).toEqual({
      ok: true,
      results: [{ title: "SearX", url: "https://s.example/", snippet: "Snippet" }],
    });

    for (const parse of [parseBraveSearchJson, parseTavilySearchJson, parseSearxngSearchJson]) {
      expect(parse("{bad", 5).ok).toBe(false);
      expect(parse("[]", 5).ok).toBe(false);
      expect(parse("{}", 5).ok).toBe(false);
    }
  });
});

describe("executeWebSearch providers", () => {
  test("DuckDuckGo request shape and HTTP challenge handling", async () => {
    const requests: WebHttpOptions[] = [];
    const httpFetch: WebSearchHttpFetch = async (options) => {
      requests.push(options);
      return response(
        '<a class="result__a" href="https://example.com/result">Result</a><a class="result__snippet">Snippet</a>',
        200,
        { "content-type": "text/html" },
      );
    };
    const result = await executeWebSearch(
      { searchProvider: "duckduckgo", timeoutSeconds: 15 },
      "hello & world",
      5,
      { httpFetch, signal },
    );
    expect(result.provider).toBe("duckduckgo");
    expect(result.query).toBe("hello & world");
    expect(result.results).toEqual([
      { title: "Result", url: "https://example.com/result", snippet: "Snippet" },
    ]);
    expect(requests).toHaveLength(1);
    expect(requests[0]?.url).toBe(
      `https://html.duckduckgo.com/html/?q=${encodeURIComponent("hello & world")}`,
    );
    expect(requests[0]?.method).toBe("GET");
    expect(requests[0]?.headers?.["Accept"]).toBe("text/html");
    expect(requests[0]?.headers?.["Accept-Language"]).toBe("en-US,en;q=0.9");
    expect(requests[0]?.headers?.["User-Agent"] ?? "").toContain("Mozilla/5.0");
    expect(requests[0]?.timeoutMs).toBe(15_000);

    for (const status of [202, 403, 429]) {
      await expect(
        executeWebSearch(
          { searchProvider: "duckduckgo", timeoutSeconds: 15 },
          "q",
          5,
          { httpFetch: async () => response("", status), signal },
        ),
      ).rejects.toThrow("rate-limit or bot challenge page");
    }
  });

  test("Brave auth, parsing and key-safe errors", async () => {
    const key = "test-brave-000000";
    const requests: WebHttpOptions[] = [];
    const httpFetch: WebSearchHttpFetch = async (options) => {
      requests.push(options);
      return response(
        JSON.stringify({
          web: { results: [{ title: "Brave", url: "https://brave.example/", description: "Desc" }] },
        }),
      );
    };
    const config: WebConfig = { searchProvider: "brave", braveApiKey: key, timeoutSeconds: 15 };
    const result = await executeWebSearch(config, "query", 3, { httpFetch, signal });
    expect(result).toEqual({
      provider: "brave",
      query: "query",
      results: [{ title: "Brave", url: "https://brave.example/", snippet: "Desc" }],
    });
    expect(requests[0]?.url).toBe(
      `https://api.search.brave.com/res/v1/web/search?q=query&count=3`,
    );
    expect(requests[0]?.headers?.["X-Subscription-Token"]).toBe(key);
    expect(requests[0]?.headers?.["Accept"]).toBe("application/json");

    for (const status of [401, 403, 429, 500]) {
      try {
        await executeWebSearch(config, "query", 3, {
          httpFetch: async () => response(`leaked ${key}`, status),
          signal,
        });
        throw new Error("expected failure");
      } catch (error) {
        expect(error).toBeInstanceOf(Error);
        expect((error as Error).message).not.toContain(key);
      }
    }
    try {
      await executeWebSearch(config, "query", 3, {
        httpFetch: async () => {
          throw new Error(`transport failed with ${key}`);
        },
        signal,
      });
      throw new Error("expected failure");
    } catch (error) {
      expect((error as Error).message).not.toContain(key);
    }
  });

  test("Tavily POST shape, parsing and key-safe errors", async () => {
    const key = "test-tavily-000000";
    const requests: WebHttpOptions[] = [];
    const httpFetch: WebSearchHttpFetch = async (options) => {
      requests.push(options);
      return response(
        JSON.stringify({
          results: [{ title: "Tavily", url: "https://tavily.example/", content: "Body" }],
        }),
      );
    };
    const config: WebConfig = { searchProvider: "tavily", tavilyApiKey: key, timeoutSeconds: 15 };
    const result = await executeWebSearch(config, "query", 4, { httpFetch, signal });
    expect(result.provider).toBe("tavily");
    expect(result.results).toEqual([
      { title: "Tavily", url: "https://tavily.example/", snippet: "Body" },
    ]);
    expect(requests[0]?.url).toBe("https://api.tavily.com/search");
    expect(requests[0]?.method).toBe("POST");
    expect(requests[0]?.headers?.["Authorization"]).toBe(`Bearer ${key}`);
    expect(requests[0]?.headers?.["Content-Type"]).toBe("application/json");
    expect(JSON.parse(requests[0]?.body ?? "")).toEqual({
      query: "query",
      max_results: 4,
      search_depth: "basic",
    });

    try {
      await executeWebSearch(config, "query", 4, {
        httpFetch: async () => response(`leaked ${key}`, 401),
        signal,
      });
      throw new Error("expected failure");
    } catch (error) {
      expect((error as Error).message).not.toContain(key);
      expect((error as Error).message).toContain("Tavily");
    }
  });

  test("SearXNG uses allowPrivateNetwork with redirects disabled", async () => {
    const requests: WebHttpOptions[] = [];
    const httpFetch: WebSearchHttpFetch = async (options) => {
      requests.push(options);
      return response(
        JSON.stringify({
          results: [{ title: "Local", url: "https://local.example/", content: "Found" }],
        }),
      );
    };
    const config: WebConfig = {
      searchProvider: "searxng",
      searxngUrl: "http://127.0.0.1:8080",
      timeoutSeconds: 15,
    };
    const result = await executeWebSearch(config, "a b", 5, { httpFetch, signal });
    expect(result.provider).toBe("searxng");
    expect(result.results).toEqual([
      { title: "Local", url: "https://local.example/", snippet: "Found" },
    ]);
    expect(requests[0]?.url).toBe(
      `http://127.0.0.1:8080/search?q=${encodeURIComponent("a b")}&format=json`,
    );
    expect(requests[0]?.method).toBe("GET");
    expect(requests[0]?.allowPrivateNetwork).toBe(true);
    expect(requests[0]?.maxRedirects).toBe(0);
  });
});

describe("search count bounds", () => {
  test("defaults to 5, caps at 10 and rejects invalid counts", () => {
    expect(DEFAULT_SEARCH_COUNT).toBe(5);
    expect(MAX_SEARCH_COUNT).toBe(10);
    const defaulted = parseWebToolArguments("web_search", JSON.stringify({ query: "q" }));
    expect(defaulted).toEqual({ ok: true, name: "web_search", query: "q", count: 5 });
    const maxed = parseWebToolArguments("web_search", JSON.stringify({ query: "q", count: 10 }));
    expect(maxed).toEqual({ ok: true, name: "web_search", query: "q", count: 10 });
    for (const count of [0, 11, 1.5, "5", null]) {
      const parsed = parseWebToolArguments("web_search", JSON.stringify({ query: "q", count }));
      expect(parsed.ok, String(count)).toBe(false);
    }
  });
});
