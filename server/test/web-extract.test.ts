import { describe, expect, test } from "bun:test";
import {
  decodeHtmlEntities,
  DEFAULT_FETCH_MAX_CHARS,
  extractWebContent,
  MAX_FETCH_MAX_CHARS,
  MIN_FETCH_MAX_CHARS,
} from "../src/web/extract.ts";

function extractHtml(html: string, finalUrl = "https://example.com/page") {
  return extractWebContent({
    body: Buffer.from(html, "utf8"),
    contentType: "text/html; charset=utf-8",
    finalUrl,
    bodyTruncated: false,
  });
}

describe("decodeHtmlEntities", () => {
  test("decodes named and numeric entities safely", () => {
    expect(decodeHtmlEntities("&amp; &lt; &gt; &quot; &apos; &nbsp;")).toBe("& < > \" ' \u00a0");
    expect(decodeHtmlEntities("&mdash;&ndash;&hellip;&copy;&reg;&trade;")).toBe("—–…©®™");
    expect(decodeHtmlEntities("&#65;&#x1F600;&#X42;")).toBe("A\u{1F600}B");
    expect(decodeHtmlEntities("&unknown; &amp")).toBe("&unknown; &amp");
    expect(decodeHtmlEntities("&#xD800;")).toBe("\uFFFD");
    expect(decodeHtmlEntities("&#0;")).toBe("\uFFFD");
    expect(decodeHtmlEntities("&#x110000;")).toBe(String.fromCodePoint(0x10ffff));
  });
});

describe("extractWebContent HTML", () => {
  test("extracts title and clean Markdown-like text while skipping page chrome", () => {
    const html = `<!doctype html>
<html>
<head>
  <title>  Test &amp; Page  </title>
  <style>.hidden { color: red; }</style>
</head>
<body>
  <header>Site header</header>
  <nav>Navigation menu</nav>
  <main>
    <!-- a comment that should disappear -->
    <h1>Main &amp; Heading</h1>
    <p>Hello <a href="/relative/path">World</a> and <a href="javascript:alert(1)">bad</a> and <a href="https://other.example/x">external</a>.</p>
    <script>alert("hidden script")</script>
    <ul>
      <li>First &#39;item&#39;</li>
      <li>Second &mdash; item</li>
    </ul>
    <blockquote>Quoted &hellip;</blockquote>
    <pre><code>const x = 1 &lt; 2;
const y = 3;</code></pre>
    <p>Inline <code>foo()</code> here.</p>
    <table><tr><th>A</th><td>B</td></tr></table>
  </main>
  <aside>Aside text</aside>
  <footer>Footer text</footer>
  <noscript>No script text</noscript>
</body>
</html>`;
    const result = extractHtml(html);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.title).toBe("Test & Page");
    const content = result.value.content;
    expect(content).toContain("# Main & Heading");
    expect(content).toContain("[World](https://example.com/relative/path)");
    expect(content).toContain("[external](https://other.example/x)");
    expect(content).toContain("bad");
    expect(content).toContain("- First 'item'");
    expect(content).toContain("- Second — item");
    expect(content).toContain("> Quoted …");
    expect(content).toContain("```");
    expect(content).toContain("const x = 1 < 2;\nconst y = 3;");
    expect(content).toContain("`foo()`");
    expect(content).toContain("| A");
    expect(content).toContain("B");
    for (const hidden of [
      "Site header",
      "Navigation menu",
      ".hidden",
      "hidden script",
      "Aside text",
      "Footer text",
      "No script text",
      "a comment that should disappear",
    ]) {
      expect(content).not.toContain(hidden);
    }
    expect(content).not.toContain("\n\n\n");
    for (const line of content.split("\n")) {
      expect(line).toBe(line.trim());
    }
    expect(result.value.truncated).toBe(false);
    expect(result.value.truncationNote).toBeNull();
  });

  test("detects HTML when content type is empty and handles missing title", () => {
    const result = extractWebContent({
      body: Buffer.from("<p>Hello <b>world</b></p>"),
      contentType: "",
      finalUrl: "https://example.com/",
      bodyTruncated: false,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.title).toBeNull();
    expect(result.value.content).toBe("Hello world");
  });
});

describe("extractWebContent text, JSON and binary types", () => {
  test("handles plain text, XML and JSON", () => {
    const text = extractWebContent({
      body: Buffer.from("Hello\nworld"),
      contentType: "text/plain; charset=utf-8",
      finalUrl: "https://example.com/",
      bodyTruncated: false,
    });
    expect(text).toEqual({
      ok: true,
      value: { title: null, content: "Hello\nworld", truncated: false, truncationNote: null },
    });

    const xml = extractWebContent({
      body: Buffer.from("<root>value</root>"),
      contentType: "application/xml",
      finalUrl: "https://example.com/",
      bodyTruncated: false,
    });
    expect(xml.ok).toBe(true);
    if (xml.ok) expect(xml.value.content).toBe("<root>value</root>");

    const json = extractWebContent({
      body: Buffer.from('{"b":2,"a":[1,2]}'),
      contentType: "application/json; charset=utf-8",
      finalUrl: "https://example.com/",
      bodyTruncated: false,
    });
    expect(json.ok).toBe(true);
    if (json.ok) {
      expect(json.value.title).toBeNull();
      expect(JSON.parse(json.value.content)).toEqual({ b: 2, a: [1, 2] });
      expect(json.value.content).toContain("\n  \"b\": 2");
    }

    const invalidJson = extractWebContent({
      body: Buffer.from("{not json"),
      contentType: "application/problem+json",
      finalUrl: "https://example.com/",
      bodyTruncated: false,
    });
    expect(invalidJson.ok).toBe(true);
    if (invalidJson.ok) expect(invalidJson.value.content).toBe("{not json");
  });

  test("rejects binary content types", () => {
    for (const type of [
      "image/png",
      "image/jpeg; charset=binary",
      "application/pdf",
      "application/octet-stream",
      "application/zip",
      "audio/mpeg",
      "video/mp4",
    ]) {
      const result = extractWebContent({
        body: Buffer.from([0, 1, 2, 3]),
        contentType: type,
        finalUrl: "https://example.com/",
        bodyTruncated: false,
      });
      expect(result.ok, type).toBe(false);
      if (!result.ok) {
        expect(result.reason).toBe(`Unsupported binary content type (${type.split(";")[0]}).`);
      }
    }
  });
});

describe("extractWebContent truncation", () => {
  test("caps characters without splitting surrogate pairs", () => {
    const content = `${"a".repeat(9)}\u{1F600}tail`;
    const result = extractWebContent({
      body: Buffer.from(content),
      contentType: "text/plain",
      finalUrl: "https://example.com/",
      bodyTruncated: false,
      maxChars: 10,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.content).toBe("aaaaaaaaa");
    expect(result.value.content.isWellFormed()).toBe(true);
    expect(result.value.truncated).toBe(true);
    expect(result.value.truncationNote).toContain("10");
    expect(result.value.truncationNote).toContain("truncated");
  });

  test("uses defaults and propagates body byte-cap truncation", () => {
    expect(DEFAULT_FETCH_MAX_CHARS).toBe(20_000);
    expect(MIN_FETCH_MAX_CHARS).toBe(500);
    expect(MAX_FETCH_MAX_CHARS).toBe(40_000);
    const result = extractWebContent({
      body: Buffer.from("short body"),
      contentType: "text/plain",
      finalUrl: "https://example.com/",
      bodyTruncated: true,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.content).toBe("short body");
    expect(result.value.truncated).toBe(true);
    expect(result.value.truncationNote).toBe("Response exceeded size limit and was truncated.");
  });
});
