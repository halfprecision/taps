import CoreGraphics
import Foundation
import Testing
@testable import TapsCore

private func pdfPageCount(_ data: Data) -> Int? {
    guard let provider = CGDataProvider(data: data as CFData) else {
        return nil
    }
    guard let document = CGPDFDocument(provider) else {
        return nil
    }
    return document.numberOfPages
}

struct PageExporterTests {
    @Test func markdownPrependsTitleAndAvoidsDuplicateHeading() {
        #expect(
            PageExporter.markdown(title: "My Page", content: "Body text")
                == "# My Page\n\nBody text\n"
        )
        #expect(
            PageExporter.markdown(title: "My Page", content: "# my page\n\nBody")
                == "# my page\n\nBody\n"
        )
        #expect(
            PageExporter.markdown(title: "My Page", content: "  # MY PAGE  \nBody")
                == "  # MY PAGE  \nBody\n"
        )
        #expect(PageExporter.markdown(title: "My Page", content: "") == "# My Page\n")
        #expect(PageExporter.markdown(title: "My Page", content: "\n\n") == "# My Page\n")
        #expect(
            PageExporter.markdown(title: "   ", content: "Body")
                == "# Untitled page\n\nBody\n"
        )
    }

    @Test func markdownNormalizesLineEndings() {
        #expect(
            PageExporter.markdown(title: "Lines", content: "one\r\ntwo\rthree")
                == "# Lines\n\none\ntwo\nthree\n"
        )
    }

    @Test func markdownFencesNonMarkdownContentSafely() {
        #expect(
            PageExporter.markdown(
                title: "Data",
                content: "{\"a\":1}",
                contentType: .jsonBlocks
            ) == "# Data\n\n```json\n{\"a\":1}\n```\n"
        )
        #expect(
            PageExporter.markdown(
                title: "Markup",
                content: "<p>Hi</p>",
                contentType: .htmlSandbox
            ) == "# Markup\n\n```html\n<p>Hi</p>\n```\n"
        )
        #expect(
            PageExporter.markdown(
                title: "Other",
                content: "raw",
                contentType: .unknown("future")
            ) == "# Other\n\n```\nraw\n```\n"
        )
        #expect(
            PageExporter.markdown(title: "Empty", content: "", contentType: .jsonBlocks)
                == "# Empty\n"
        )
        let tricky = PageExporter.markdown(
            title: "Tricky",
            content: "a ``` b```` c",
            contentType: .jsonBlocks
        )
        #expect(tricky.contains("`````json\n"))
        #expect(tricky.hasSuffix("\n`````\n"))
    }

    @Test func markdownFileIsSanitizedAndUsesMarkdownUTI() {
        let record = fixturePageRecord(title: "Hello World!", content: "Body")
        let file = PageExporter.markdownFile(for: record)
        #expect(file.filename == "hello-world.md")
        #expect(file.contentTypeIdentifier == PageExporter.markdownUTI)
        #expect(String(decoding: file.data, as: UTF8.self) == PageExporter.markdown(for: record))
    }

    @Test func htmlIsSelfContainedHTML5() {
        let html = PageExporter.html(title: "Report", content: "Hello world")
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<html lang=\"en\">"))
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains(
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        ))
        #expect(html.contains(
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline';\">"
        ))
        #expect(html.contains("-apple-system"))
        #expect(html.contains("@media (prefers-color-scheme: dark)"))
        #expect(html.contains("#0d0d0d"))
        #expect(html.contains("#1c1c1c"))
        #expect(html.contains("#f0f0f0"))
        #expect(html.contains("#9a9a9a"))
        #expect(html.contains("#2a2a2a"))
        #expect(!html.lowercased().contains("<script"))
        #expect(!html.contains("cdn."))
        #expect(!html.contains("http://"))
        #expect(!html.contains("https://"))
    }

    @Test func htmlEscapesRawHTMLAndQuotes() {
        let title = "<script>alert(\"x\")</script> & 'quote'"
        let content = "<img src=x onerror=alert(1)> & <b>bold</b>"
        let html = PageExporter.html(title: title, content: content)
        #expect(html.contains("&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; &#39;quote&#39;"))
        #expect(html.contains("&lt;img src=x onerror=alert(1)&gt; &amp; &lt;b&gt;bold&lt;/b&gt;"))
        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img"))
        #expect(!html.contains("<b>"))
    }

    @Test func htmlEscapesSpecialCharactersFollowedByCombiningMarks() {
        let combining = "\u{0301}"
        let title = "\"\(combining) <\(combining)script>"
        let content = "Quote \"\(combining) and <\(combining)img> and &\(combining) and '\(combining) and >\(combining) [link](https://example.com/?q=\"\(combining))"
        let html = PageExporter.html(title: title, content: content)
        #expect(html.contains("&quot;\(combining)"))
        #expect(html.contains("&lt;\(combining)script&gt;"))
        #expect(html.contains("&lt;\(combining)img&gt;"))
        #expect(html.contains("&amp;\(combining)"))
        #expect(html.contains("&#39;\(combining)"))
        #expect(html.contains("&gt;\(combining)"))
        #expect(html.contains("href=\"https://example.com/?q=&quot;\(combining)\""))
        #expect(!html.contains("<\(combining)script"))
        #expect(!html.contains("<\(combining)img"))
    }

    @Test func htmlNeutralizesUnsafeLinksAndKeepsSafeOnes() {
        let content = """
        [js](javascript:alert(1))
        [upper](JAVASCRIPT:alert(1))
        [data](data:text/html,<script>alert(1)</script>)
        [vb](vbscript:msgbox(1))
        [tab](java\tscript:alert(1))
        [space](java script:alert(1))
        [https](https://example.com/a?b=1&c=2)
        [http](http://example.com)
        [mail](mailto:hi@example.com)
        [anchor](#section)
        """
        let html = PageExporter.html(title: "Links", content: content)
        #expect(html.components(separatedBy: "<a href=").count - 1 == 4)
        #expect(html.contains(
            "<a href=\"https://example.com/a?b=1&amp;c=2\" rel=\"noopener noreferrer\">https</a>"
        ))
        #expect(html.contains(
            "<a href=\"http://example.com\" rel=\"noopener noreferrer\">http</a>"
        ))
        #expect(html.contains(
            "<a href=\"mailto:hi@example.com\" rel=\"noopener noreferrer\">mail</a>"
        ))
        #expect(html.contains(
            "<a href=\"#section\" rel=\"noopener noreferrer\">anchor</a>"
        ))
        #expect(html.contains("js"))
        #expect(!html.contains("javascript:"))
        #expect(!html.contains("vbscript:"))
        #expect(!html.contains("data:text/html"))
        #expect(!html.lowercased().contains("<script"))
    }

    @Test func htmlRendersMarkdownBlocksAndInlineStyles() {
        let content = """
        # Same Title

        Paragraph with **bold**, *italic*, ~~gone~~, and `code`.

        ## Section

        ```swift
        let x = 1
        ```

        > Quoted text

        - one
        - [ ] todo
        - [x] done

        1. first
        2. second

        | Name | Value |
        | --- | :---: |
        | A | 1 |
        | B | 2 |

        ---
        """
        let html = PageExporter.html(title: "Same Title", content: content)
        #expect(html.components(separatedBy: "<h1>").count - 1 == 1)
        #expect(html.contains("<h1>Same Title</h1>"))
        #expect(html.contains(
            "Paragraph with <strong>bold</strong>, <em>italic</em>, <del>gone</del>, and <code>code</code>."
        ))
        #expect(html.contains("<h2>Section</h2>"))
        #expect(html.contains("<pre><code>let x = 1</code></pre>"))
        #expect(html.contains("<blockquote><p>Quoted text</p></blockquote>"))
        #expect(html.contains("<ul>"))
        #expect(html.contains("<li>one</li>"))
        #expect(html.contains("type=\"checkbox\""))
        #expect(html.contains("checked"))
        #expect(html.contains("<ol>"))
        #expect(html.contains("<li>first</li>"))
        #expect(html.contains("<table>"))
        #expect(html.contains("<th>Name</th>"))
        #expect(html.contains("<td>A</td>"))
        #expect(html.contains("<td>B</td>"))
        #expect(html.contains("<hr>"))
    }

    @Test func htmlEscapesNonMarkdownContentInPreCode() {
        let sandbox = "<script>alert(1)</script><img src=x onerror=alert(1)>"
        let htmlSandbox = PageExporter.html(
            title: "Sandbox",
            content: sandbox,
            contentType: .htmlSandbox
        )
        #expect(htmlSandbox.contains(
            "<pre><code>&lt;script&gt;alert(1)&lt;/script&gt;&lt;img src=x onerror=alert(1)&gt;</code></pre>"
        ))
        #expect(!htmlSandbox.lowercased().contains("<script"))
        #expect(!htmlSandbox.contains("<img"))

        let json = "{\"html\":\"<b>hi</b>\"}"
        let jsonHTML = PageExporter.html(
            title: "JSON",
            content: json,
            contentType: .jsonBlocks
        )
        #expect(jsonHTML.contains(
            "<pre><code>{&quot;html&quot;:&quot;&lt;b&gt;hi&lt;/b&gt;&quot;}</code></pre>"
        ))
        #expect(!jsonHTML.contains("<b>hi</b>"))
    }

    @Test func pdfProducesValidSinglePageDocument() {
        let data = PageExporter.pdfData(
            title: "Short",
            content: "# Short\n\nHello **world**.",
            contentType: .markdown
        )
        #expect(!data.isEmpty)
        #expect(String(decoding: data.prefix(5), as: UTF8.self) == "%PDF-")
        #expect((pdfPageCount(data) ?? 0) >= 1)
    }

    @Test func pdfPaginatesLongDocuments() {
        let paragraphs = (1...180).map { index in
            "Paragraph \(index): "
                + String(repeating: "This is a long line of body text for pagination testing. ", count: 4)
        }.joined(separator: "\n\n")
        let content = "# Long Report\n\n## Section One\n\n"
            + paragraphs
            + "\n\n| Column | Value |\n| --- | --- |\n| One | Two |"
        let data = PageExporter.pdfData(title: "Long Report", content: content)
        #expect(String(decoding: data.prefix(5), as: UTF8.self) == "%PDF-")
        #expect((pdfPageCount(data) ?? 0) >= 2)
    }

    @Test func pdfHandlesEmptyUnicodeAndNonMarkdown() {
        let empty = PageExporter.pdfData(title: "", content: "", contentType: .markdown)
        #expect(String(decoding: empty.prefix(5), as: UTF8.self) == "%PDF-")
        #expect((pdfPageCount(empty) ?? 0) >= 1)

        let unicode = PageExporter.pdfData(
            title: "Café — 日本語",
            content: "Emoji 😀 `code` — “quotes”",
            contentType: .markdown
        )
        #expect(String(decoding: unicode.prefix(5), as: UTF8.self) == "%PDF-")
        #expect((pdfPageCount(unicode) ?? 0) >= 1)

        let types: [PageContentType] = [
            .jsonBlocks,
            .htmlSandbox,
            .unknown("custom"),
        ]
        for type in types {
            let data = PageExporter.pdfData(
                title: "Raw",
                content: "{\"a\":\"<b>&\"}",
                contentType: type
            )
            #expect(String(decoding: data.prefix(5), as: UTF8.self) == "%PDF-")
            #expect((pdfPageCount(data) ?? 0) >= 1)
        }
    }

    @Test func recordAndDocumentConvenienceExportsMatch() {
        let record = fixturePageRecord(
            title: "Café Notes!",
            contentType: .markdown,
            content: "Body"
        )
        #expect(
            PageExporter.markdown(for: record)
                == PageExporter.markdown(title: "Café Notes!", content: "Body")
        )
        #expect(
            PageExporter.html(for: record)
                == PageExporter.html(title: "Café Notes!", content: "Body")
        )
        #expect(PageExporter.pdfFile(for: record).filename == "cafe-notes.pdf")
        #expect(PageExporter.htmlFile(for: record).filename == "cafe-notes.html")
        #expect(PageExporter.htmlFile(for: record).contentTypeIdentifier == PageExporter.htmlUTI)
        #expect(PageExporter.pdfFile(for: record).contentTypeIdentifier == PageExporter.pdfUTI)

        let document = PageDocument(
            id: "d1",
            title: "Doc",
            summary: "",
            edited: testDate(1),
            body: "Body"
        )
        #expect(PageExporter.markdown(for: document) == "# Doc\n\nBody\n")
        #expect(PageExporter.markdownFile(for: document).filename == "doc.md")
    }

    @Test func writeToTemporaryURLWritesExactBytes() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("taps-export-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let data = Data([0x00, 0x01, 0x02, 0x7F, 0xFF])
        let file = ExportedFile(
            filename: "export.bin",
            data: data,
            contentTypeIdentifier: "public.data"
        )
        let url = try file.writeToTemporaryURL(baseDirectory: base)
        #expect(url.lastPathComponent == "export.bin")
        #expect(url.path.hasSuffix("export.bin"))
        #expect(url.path.hasPrefix(base.path))
        #expect(url.deletingLastPathComponent()
            .deletingLastPathComponent()
            .lastPathComponent == "taps-export")
        let readBack = try Data(contentsOf: url)
        #expect(readBack == data)
    }
}
