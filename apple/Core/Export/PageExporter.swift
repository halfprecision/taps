import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum PageExporter: Sendable {
    public static let markdownUTI = "net.daringfireball.markdown"
    public static let htmlUTI = "public.html"
    public static let pdfUTI = "com.adobe.pdf"

    // MARK: - Markdown

    public static func markdown(
        title: String,
        content: String,
        contentType: PageContentType = .markdown
    ) -> String {
        let normalized = normalizeLineEndings(content)
        let heading = displayTitle(title)
        switch contentType {
        case .markdown:
            let trimmed = trimNewlines(normalized)
            guard !trimmed.isEmpty else {
                return "# \(heading)\n"
            }
            if let firstLine = firstNonEmptyLine(of: trimmed),
               firstLine.lowercased() == "# \(heading)".lowercased() {
                return "\(trimmed)\n"
            }
            return "# \(heading)\n\n\(trimmed)\n"
        case .jsonBlocks:
            return fencedMarkdown(title: heading, content: normalized, info: "json")
        case .htmlSandbox:
            return fencedMarkdown(title: heading, content: normalized, info: "html")
        case .unknown:
            return fencedMarkdown(title: heading, content: normalized, info: "")
        }
    }

    public static func markdown(for record: PageRecord) -> String {
        markdown(
            title: record.item.title,
            content: record.content,
            contentType: record.item.contentType
        )
    }

    public static func markdown(for document: PageDocument) -> String {
        markdown(
            title: document.title,
            content: document.body,
            contentType: contentType(for: document)
        )
    }

    public static func markdownFile(
        title: String,
        content: String,
        contentType: PageContentType = .markdown
    ) -> ExportedFile {
        let text = markdown(title: title, content: content, contentType: contentType)
        return ExportedFile(
            filename: ExportFilename.sanitized(title: title, extension: "md", fallback: "page"),
            data: Data(text.utf8),
            contentTypeIdentifier: markdownUTI
        )
    }

    public static func markdownFile(for record: PageRecord) -> ExportedFile {
        markdownFile(
            title: record.item.title,
            content: record.content,
            contentType: record.item.contentType
        )
    }

    public static func markdownFile(for document: PageDocument) -> ExportedFile {
        markdownFile(
            title: document.title,
            content: document.body,
            contentType: contentType(for: document)
        )
    }

    // MARK: - HTML

    public static func html(
        title: String,
        content: String,
        contentType: PageContentType = .markdown
    ) -> String {
        let heading = displayTitle(title)
        let normalized = normalizeLineEndings(content)
        let body: String
        switch contentType {
        case .markdown:
            var blocks = parseBlocks(normalized)
            if let first = blocks.first,
               case .heading(let level, let text) = first,
               level == 1,
               text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == heading.lowercased() {
                blocks.removeFirst()
            }
            var parts = ["<h1>\(escapeHTML(heading))</h1>"]
            for block in blocks {
                parts.append(renderHTML(block))
            }
            body = parts.joined(separator: "\n")
        case .jsonBlocks, .htmlSandbox, .unknown:
            var parts = ["<h1>\(escapeHTML(heading))</h1>"]
            if !normalized.isEmpty {
                parts.append("<pre><code>\(escapeHTML(normalized))</code></pre>")
            }
            body = parts.joined(separator: "\n")
        }
        return htmlDocument(title: heading, body: body)
    }

    public static func html(for record: PageRecord) -> String {
        html(
            title: record.item.title,
            content: record.content,
            contentType: record.item.contentType
        )
    }

    public static func html(for document: PageDocument) -> String {
        html(
            title: document.title,
            content: document.body,
            contentType: contentType(for: document)
        )
    }

    public static func htmlFile(
        title: String,
        content: String,
        contentType: PageContentType = .markdown
    ) -> ExportedFile {
        let text = html(title: title, content: content, contentType: contentType)
        return ExportedFile(
            filename: ExportFilename.sanitized(title: title, extension: "html", fallback: "page"),
            data: Data(text.utf8),
            contentTypeIdentifier: htmlUTI
        )
    }

    public static func htmlFile(for record: PageRecord) -> ExportedFile {
        htmlFile(
            title: record.item.title,
            content: record.content,
            contentType: record.item.contentType
        )
    }

    public static func htmlFile(for document: PageDocument) -> ExportedFile {
        htmlFile(
            title: document.title,
            content: document.body,
            contentType: contentType(for: document)
        )
    }

    // MARK: - PDF

    public static func pdfData(
        title: String,
        content: String,
        contentType: PageContentType = .markdown
    ) -> Data {
        let heading = displayTitle(title)
        let normalized = normalizeLineEndings(content)
        let attributed = pdfAttributedString(
            heading: heading,
            content: normalized,
            contentType: contentType
        )
        return renderPDF(attributed)
    }

    public static func pdfData(for record: PageRecord) -> Data {
        pdfData(
            title: record.item.title,
            content: record.content,
            contentType: record.item.contentType
        )
    }

    public static func pdfData(for document: PageDocument) -> Data {
        pdfData(
            title: document.title,
            content: document.body,
            contentType: contentType(for: document)
        )
    }

    public static func pdfFile(
        title: String,
        content: String,
        contentType: PageContentType = .markdown
    ) -> ExportedFile {
        let data = pdfData(title: title, content: content, contentType: contentType)
        return ExportedFile(
            filename: ExportFilename.sanitized(title: title, extension: "pdf", fallback: "page"),
            data: data,
            contentTypeIdentifier: pdfUTI
        )
    }

    public static func pdfFile(for record: PageRecord) -> ExportedFile {
        pdfFile(
            title: record.item.title,
            content: record.content,
            contentType: record.item.contentType
        )
    }

    public static func pdfFile(for document: PageDocument) -> ExportedFile {
        pdfFile(
            title: document.title,
            content: document.body,
            contentType: contentType(for: document)
        )
    }

    // MARK: - Shared helpers

    private static func contentType(for document: PageDocument) -> PageContentType {
        document.isPlainText ? .unknown("") : .markdown
    }

    private static func displayTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled page" : trimmed
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func trimNewlines(_ text: String) -> String {
        var start = text.startIndex
        var end = text.endIndex
        while start < end, text[start] == "\n" {
            start = text.index(after: start)
        }
        while end > start {
            let previous = text.index(before: end)
            if text[previous] == "\n" {
                end = previous
            } else {
                break
            }
        }
        return String(text[start..<end])
    }

    private static func firstNonEmptyLine(of text: String) -> String? {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func fencedMarkdown(
        title: String,
        content: String,
        info: String
    ) -> String {
        guard !content.isEmpty else {
            return "# \(title)\n"
        }
        let fence = String(repeating: "`", count: fenceLength(for: content))
        let opening = info.isEmpty ? fence : "\(fence)\(info)"
        return "# \(title)\n\n\(opening)\n\(content)\n\(fence)\n"
    }

    private static func fenceLength(for content: String) -> Int {
        var longest = 0
        var current = 0
        for character in content {
            if character == "`" {
                current += 1
                if current > longest {
                    longest = current
                }
            } else {
                current = 0
            }
        }
        return max(3, longest + 1)
    }

    private static func escapeHTML(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: // &
                result.append(contentsOf: "&amp;".unicodeScalars)
            case 0x3C: // <
                result.append(contentsOf: "&lt;".unicodeScalars)
            case 0x3E: // >
                result.append(contentsOf: "&gt;".unicodeScalars)
            case 0x22: // "
                result.append(contentsOf: "&quot;".unicodeScalars)
            case 0x27: // '
                result.append(contentsOf: "&#39;".unicodeScalars)
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }

    // MARK: - HTML document

    private static let styleSheet = """
    :root { color-scheme: light dark; }
    * { box-sizing: border-box; }
    html { -webkit-text-size-adjust: 100%; }
    body {
      margin: 0;
      padding: 40px 20px 64px;
      background: #ffffff;
      color: #1c1c1c;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      font-size: 16px;
      line-height: 1.6;
    }
    main { max-width: 720px; margin: 0 auto; }
    h1, h2, h3, h4, h5, h6 {
      margin: 1.6em 0 0.6em;
      line-height: 1.25;
      font-weight: 700;
    }
    h1 { margin-top: 0; font-size: 2rem; }
    h2 { font-size: 1.55rem; }
    h3 { font-size: 1.3rem; }
    h4 { font-size: 1.12rem; }
    h5 { font-size: 1rem; }
    h6 { font-size: 0.9rem; color: #6f6f6f; }
    p { margin: 0 0 1em; }
    a { color: #0a58ca; text-decoration: underline; text-underline-offset: 2px; }
    blockquote {
      margin: 1em 0;
      padding: 0.1em 0 0.1em 1em;
      border-left: 3px solid #2a2a2a;
      color: #555555;
    }
    blockquote p { margin: 0.5em 0; }
    ul, ol { margin: 0 0 1em; padding-left: 1.5em; }
    li { margin: 0.25em 0; }
    li.task { list-style: none; margin-left: -1.25em; }
    li.task input[type="checkbox"] { margin-right: 0.45em; vertical-align: -0.08em; }
    code {
      font-family: ui-monospace, "SF Mono", Menlo, monospace;
      font-size: 0.9em;
      background: rgba(127, 127, 127, 0.14);
      padding: 0.12em 0.3em;
      border-radius: 4px;
    }
    pre {
      margin: 1em 0;
      padding: 14px 16px;
      overflow-x: auto;
      background: rgba(127, 127, 127, 0.12);
      border: 1px solid #e0e0e0;
      border-radius: 8px;
      line-height: 1.5;
    }
    pre code { padding: 0; background: transparent; font-size: 0.88em; }
    table { width: 100%; border-collapse: collapse; margin: 1em 0; font-size: 0.94em; }
    th, td { padding: 8px 10px; border: 1px solid #e0e0e0; text-align: left; vertical-align: top; }
    th { font-weight: 700; background: rgba(127, 127, 127, 0.08); }
    hr { border: 0; border-top: 1px solid #e0e0e0; margin: 1.8em 0; }
    del { color: #777777; }
    @media (prefers-color-scheme: dark) {
      body { background: #0d0d0d; color: #f0f0f0; }
      a { color: #9a9a9a; }
      h6 { color: #9a9a9a; }
      blockquote { border-left-color: #2a2a2a; color: #9a9a9a; }
      pre { border-color: #2a2a2a; background: #1c1c1c; }
      th, td { border-color: #2a2a2a; }
      th { background: #1c1c1c; }
      hr { border-top-color: #2a2a2a; }
      del { color: #9a9a9a; }
    }
    """

    private static func htmlDocument(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';">
        <title>\(escapeHTML(title))</title>
        <style>
        \(styleSheet)
        </style>
        </head>
        <body>
        <main>
        \(body)
        </main>
        </body>
        </html>
        """
    }

    // MARK: - Markdown block parsing

    private static func parseBlocks(_ markdown: String) -> [ExportBlock] {
        let lines = markdown.components(separatedBy: "\n")
        var blocks: [ExportBlock] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }
            if let fence = fenceStart(trimmed) {
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if isClosingFence(candidate, char: fence.char, minCount: fence.count) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(
                    language: fence.info,
                    code: codeLines.joined(separator: "\n")
                ))
                continue
            }
            if let heading = heading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }
            if isHorizontalRule(trimmed) {
                blocks.append(.horizontalRule)
                index += 1
                continue
            }
            if blockquoteLine(trimmed) != nil {
                var quoteLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let content = blockquoteLine(candidate) else {
                        break
                    }
                    quoteLines.append(content)
                    index += 1
                }
                let text = quoteLines.filter { !$0.isEmpty }.joined(separator: " ")
                blocks.append(.blockquote(text))
                continue
            }
            if trimmed.contains("|"),
               index + 1 < lines.count,
               isTableDelimiter(lines[index + 1]) {
                let headers = splitTableRow(trimmed)
                let delimiterCells = splitTableRow(lines[index + 1])
                if !headers.isEmpty, delimiterCells.count == headers.count {
                    var rows: [[String]] = []
                    index += 2
                    while index < lines.count {
                        let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                        if candidate.isEmpty || !candidate.contains("|") {
                            break
                        }
                        var cells = splitTableRow(candidate)
                        if cells.count < headers.count {
                            cells.append(contentsOf: Array(
                                repeating: "",
                                count: headers.count - cells.count
                            ))
                        } else if cells.count > headers.count {
                            cells = Array(cells.prefix(headers.count))
                        }
                        rows.append(cells)
                        index += 1
                    }
                    blocks.append(.table(headers: headers, rows: rows))
                    continue
                }
            }
            if unorderedListItem(trimmed) != nil {
                var items: [ExportListItem] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let item = unorderedListItem(candidate) else {
                        break
                    }
                    items.append(item)
                    index += 1
                }
                blocks.append(.unorderedList(items))
                continue
            }
            if let first = orderedListItem(trimmed) {
                var items: [ExportListItem] = [first.item]
                let start = first.number
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let next = orderedListItem(candidate) else {
                        break
                    }
                    items.append(next.item)
                    index += 1
                }
                blocks.append(.orderedList(start: start, items: items))
                continue
            }
            var paragraphLines: [String] = [trimmed]
            index += 1
            while index < lines.count {
                let candidate = lines[index]
                let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                if candidateTrimmed.isEmpty {
                    break
                }
                if isBlockStart(lines: lines, at: index) {
                    break
                }
                paragraphLines.append(candidateTrimmed)
                index += 1
            }
            blocks.append(.paragraph(paragraphLines.joined(separator: " ")))
        }
        return blocks
    }

    private static func isBlockStart(lines: [String], at index: Int) -> Bool {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return true
        }
        if fenceStart(trimmed) != nil {
            return true
        }
        if heading(trimmed) != nil {
            return true
        }
        if isHorizontalRule(trimmed) {
            return true
        }
        if blockquoteLine(trimmed) != nil {
            return true
        }
        if trimmed.contains("|"),
           index + 1 < lines.count,
           isTableDelimiter(lines[index + 1]) {
            return true
        }
        if unorderedListItem(trimmed) != nil {
            return true
        }
        if orderedListItem(trimmed) != nil {
            return true
        }
        return false
    }

    private static func fenceStart(
        _ trimmed: String
    ) -> (char: Character, count: Int, info: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else {
            return nil
        }
        var count = 0
        var index = trimmed.startIndex
        while index < trimmed.endIndex, trimmed[index] == first {
            count += 1
            index = trimmed.index(after: index)
        }
        guard count >= 3 else {
            return nil
        }
        let info = String(trimmed[index...]).trimmingCharacters(in: .whitespaces)
        return (first, count, info)
    }

    private static func isClosingFence(
        _ trimmed: String,
        char: Character,
        minCount: Int
    ) -> Bool {
        var count = 0
        var index = trimmed.startIndex
        while index < trimmed.endIndex, trimmed[index] == char {
            count += 1
            index = trimmed.index(after: index)
        }
        guard count >= minCount else {
            return false
        }
        return String(trimmed[index...]).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        var index = trimmed.startIndex
        while index < trimmed.endIndex, trimmed[index] == "#", level < 7 {
            level += 1
            index = trimmed.index(after: index)
        }
        guard level >= 1, level <= 6 else {
            return nil
        }
        if index < trimmed.endIndex {
            let next = trimmed[index]
            guard next == " " || next == "\t" else {
                return nil
            }
        }
        let text = String(trimmed[index...]).trimmingCharacters(in: .whitespaces)
        return (level, text)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        var compact = ""
        for character in trimmed where character != " " && character != "\t" {
            compact.append(character)
        }
        guard compact.count >= 3, let first = compact.first else {
            return false
        }
        guard first == "-" || first == "*" || first == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func blockquoteLine(_ trimmed: String) -> String? {
        guard trimmed.hasPrefix(">") else {
            return nil
        }
        var content = String(trimmed.dropFirst())
        if content.hasPrefix(" ") {
            content.removeFirst()
        }
        return content
    }

    private static func unorderedListItem(_ trimmed: String) -> ExportListItem? {
        let chars = Array(trimmed)
        guard chars.count >= 2 else {
            return nil
        }
        guard chars[0] == "-" || chars[0] == "*" || chars[0] == "+" else {
            return nil
        }
        guard chars[1] == " " else {
            return nil
        }
        var content = String(chars[2...]).trimmingCharacters(in: .whitespaces)
        if content.hasPrefix("[ ]") {
            let remainder = content.dropFirst(3)
            if remainder.isEmpty || remainder.first == " " {
                content = String(remainder).trimmingCharacters(in: .whitespaces)
                return ExportListItem(text: content, checked: false)
            }
        }
        if content.hasPrefix("[x]") || content.hasPrefix("[X]") {
            let remainder = content.dropFirst(3)
            if remainder.isEmpty || remainder.first == " " {
                content = String(remainder).trimmingCharacters(in: .whitespaces)
                return ExportListItem(text: content, checked: true)
            }
        }
        return ExportListItem(text: content, checked: nil)
    }

    private static func orderedListItem(
        _ trimmed: String
    ) -> (number: Int, item: ExportListItem)? {
        let chars = Array(trimmed)
        var digitsEnd = 0
        while digitsEnd < chars.count,
              chars[digitsEnd] >= "0",
              chars[digitsEnd] <= "9" {
            digitsEnd += 1
        }
        guard digitsEnd > 0,
              digitsEnd + 1 < chars.count,
              chars[digitsEnd] == ".",
              chars[digitsEnd + 1] == " " else {
            return nil
        }
        guard let number = Int(String(chars[0..<digitsEnd])) else {
            return nil
        }
        let content = String(chars[(digitsEnd + 2)...])
            .trimmingCharacters(in: .whitespaces)
        return (number, ExportListItem(text: content, checked: nil))
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") {
            text.removeFirst()
        }
        if text.hasSuffix("|") {
            text.removeLast()
        }
        return text.split(separator: "|", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
    }

    private static func isTableDelimiter(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else {
            return false
        }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else {
            return false
        }
        for cell in cells {
            var probe = cell.trimmingCharacters(in: .whitespaces)
            if probe.hasPrefix(":") {
                probe.removeFirst()
            }
            if probe.hasSuffix(":") {
                probe.removeLast()
            }
            guard probe.count >= 3 else {
                return false
            }
            guard probe.allSatisfy({ $0 == "-" }) else {
                return false
            }
        }
        return true
    }

    // MARK: - HTML block rendering

    private static func renderHTML(_ block: ExportBlock) -> String {
        switch block {
        case .heading(let level, let text):
            let clamped = min(max(level, 1), 6)
            return "<h\(clamped)>\(renderHTMLInline(text))</h\(clamped)>"
        case .paragraph(let text):
            return "<p>\(renderHTMLInline(text))</p>"
        case .codeBlock(_, let code):
            return "<pre><code>\(escapeHTML(code))</code></pre>"
        case .blockquote(let text):
            return "<blockquote><p>\(renderHTMLInline(text))</p></blockquote>"
        case .unorderedList(let items):
            let rendered = items.map { item -> String in
                let inner = renderHTMLInline(item.text)
                if let checked = item.checked {
                    let attribute = checked ? " checked" : ""
                    return "<li class=\"task\"><input type=\"checkbox\" disabled\(attribute)> \(inner)</li>"
                }
                return "<li>\(inner)</li>"
            }.joined(separator: "\n")
            return "<ul>\n\(rendered)\n</ul>"
        case .orderedList(let start, let items):
            let rendered = items.map { item -> String in
                "<li>\(renderHTMLInline(item.text))</li>"
            }.joined(separator: "\n")
            let attribute = start == 1 ? "" : " start=\"\(start)\""
            return "<ol\(attribute)>\n\(rendered)\n</ol>"
        case .table(let headers, let rows):
            let headerCells = headers.map { "<th>\(renderHTMLInline($0))</th>" }.joined()
            let bodyRows = rows.map { row -> String in
                let cells = row.map { "<td>\(renderHTMLInline($0))</td>" }.joined()
                return "<tr>\(cells)</tr>"
            }.joined(separator: "\n")
            let head = "<thead><tr>\(headerCells)</tr></thead>"
            let body = bodyRows.isEmpty ? "" : "\n<tbody>\n\(bodyRows)\n</tbody>"
            return "<table>\n\(head)\(body)\n</table>"
        case .horizontalRule:
            return "<hr>"
        }
    }

    private static func renderHTMLInline(_ text: String) -> String {
        let segments = parseInline(text)
        return segments.map { segment -> String in
            var html = escapeHTML(segment.text)
            if segment.styles.contains(.code) {
                html = "<code>\(html)</code>"
            }
            if segment.styles.contains(.bold) {
                html = "<strong>\(html)</strong>"
            }
            if segment.styles.contains(.italic) {
                html = "<em>\(html)</em>"
            }
            if segment.styles.contains(.strikethrough) {
                html = "<del>\(html)</del>"
            }
            if let destination = segment.destination {
                html = "<a href=\"\(escapeHTML(destination))\" rel=\"noopener noreferrer\">\(html)</a>"
            }
            return html
        }.joined()
    }

    // MARK: - Inline parsing

    private static func parseInline(
        _ text: String,
        styles: InlineStyle = [],
        destination: String? = nil
    ) -> [InlineSegment] {
        let chars = Array(text)
        var segments: [InlineSegment] = []
        var buffer = ""

        func flushBuffer() {
            if !buffer.isEmpty {
                segments.append(InlineSegment(
                    text: buffer,
                    styles: styles,
                    destination: destination
                ))
                buffer = ""
            }
        }

        var index = 0
        while index < chars.count {
            if chars[index] == "`" {
                var runLength = 0
                while index + runLength < chars.count, chars[index + runLength] == "`" {
                    runLength += 1
                }
                let delimiter: [Character] = Array(repeating: "`", count: runLength)
                if let close = findSequence(delimiter, in: chars, from: index + runLength) {
                    flushBuffer()
                    let content = String(chars[(index + runLength)..<close])
                    segments.append(InlineSegment(
                        text: content,
                        styles: styles.union(.code),
                        destination: destination
                    ))
                    index = close + runLength
                    continue
                } else {
                    buffer += String(chars[index..<(index + runLength)])
                    index += runLength
                    continue
                }
            }

            if chars[index] == "[" {
                var closeBracket: Int?
                var scanIndex = index + 1
                while scanIndex < chars.count {
                    if chars[scanIndex] == "]" {
                        closeBracket = scanIndex
                        break
                    }
                    scanIndex += 1
                }
                if let closeBracket,
                   closeBracket + 1 < chars.count,
                   chars[closeBracket + 1] == "(" {
                    var closeParen: Int?
                    var parenIndex = closeBracket + 2
                    while parenIndex < chars.count {
                        if chars[parenIndex] == ")" {
                            closeParen = parenIndex
                            break
                        }
                        parenIndex += 1
                    }
                    if let closeParen {
                        let label = String(chars[(index + 1)..<closeBracket])
                        let rawDestination = String(chars[(closeBracket + 2)..<closeParen])
                        flushBuffer()
                        let safe = safeLinkDestination(rawDestination)
                        segments.append(contentsOf: parseInline(
                            label,
                            styles: styles,
                            destination: safe
                        ))
                        index = closeParen + 1
                        continue
                    }
                }
            }

            if index + 1 < chars.count {
                let next = chars[index + 1]
                if (chars[index] == "*" && next == "*")
                    || (chars[index] == "_" && next == "_") {
                    let pair = [chars[index], next]
                    if let close = findSequence(pair, in: chars, from: index + 2) {
                        let inner = String(chars[(index + 2)..<close])
                        if !inner.isEmpty {
                            flushBuffer()
                            segments.append(contentsOf: parseInline(
                                inner,
                                styles: styles.union(.bold),
                                destination: destination
                            ))
                            index = close + 2
                            continue
                        }
                    }
                } else if chars[index] == "~" && next == "~" {
                    let pair: [Character] = ["~", "~"]
                    if let close = findSequence(pair, in: chars, from: index + 2) {
                        let inner = String(chars[(index + 2)..<close])
                        if !inner.isEmpty {
                            flushBuffer()
                            segments.append(contentsOf: parseInline(
                                inner,
                                styles: styles.union(.strikethrough),
                                destination: destination
                            ))
                            index = close + 2
                            continue
                        }
                    }
                }
            }

            if chars[index] == "*" || chars[index] == "_" {
                let marker = chars[index]
                if let close = findClosingSingle(marker, in: chars, from: index + 1) {
                    let inner = String(chars[(index + 1)..<close])
                    if !inner.isEmpty {
                        flushBuffer()
                        segments.append(contentsOf: parseInline(
                            inner,
                            styles: styles.union(.italic),
                            destination: destination
                        ))
                        index = close + 1
                        continue
                    }
                }
            }

            buffer.append(chars[index])
            index += 1
        }

        flushBuffer()
        return segments
    }

    private static func findSequence(
        _ sequence: [Character],
        in chars: [Character],
        from start: Int
    ) -> Int? {
        guard !sequence.isEmpty else {
            return nil
        }
        var index = max(0, start)
        while index + sequence.count <= chars.count {
            var matches = true
            for offset in 0..<sequence.count where chars[index + offset] != sequence[offset] {
                matches = false
                break
            }
            if matches {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func findClosingSingle(
        _ character: Character,
        in chars: [Character],
        from start: Int
    ) -> Int? {
        var index = max(0, start)
        while index < chars.count {
            if chars[index] == character {
                let previousSame = index > start && chars[index - 1] == character
                let nextSame = index + 1 < chars.count && chars[index + 1] == character
                if !previousSame && !nextSame {
                    return index
                }
                if nextSame {
                    index += 2
                } else {
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return nil
    }

    private static func safeLinkDestination(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("#") {
            return trimmed
        }
        var compactScalars = String.UnicodeScalarView()
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                continue
            }
            compactScalars.append(scalar)
        }
        let compact = String(compactScalars)
        guard let colon = compact.firstIndex(of: ":") else {
            return nil
        }
        let prefix = compact[..<colon]
        if prefix.contains("/") || prefix.contains("?") || prefix.contains("#") {
            return nil
        }
        let scheme = prefix.lowercased()
        if scheme == "http" || scheme == "https" || scheme == "mailto" {
            return trimmed
        }
        return nil
    }

    // MARK: - PDF construction

    private static func pdfAttributedString(
        heading: String,
        content: String,
        contentType: PageContentType
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let ink = pdfColor(0.09)
        let secondary = pdfColor(0.38)
        let titleStyle = pdfParagraphStyle(
            lineSpacing: 2,
            spacingAfter: 14,
            spacingBefore: 0
        )
        result.append(makePDFParagraph(
            text: NSAttributedString(
                string: heading,
                attributes: [
                    .font: pdfFont(size: 20, weight: .bold),
                    .foregroundColor: ink,
                ]
            ),
            style: titleStyle
        ))
        switch contentType {
        case .jsonBlocks, .htmlSandbox, .unknown:
            if !content.isEmpty {
                let style = pdfParagraphStyle(
                    lineSpacing: 2,
                    spacingAfter: 8,
                    spacingBefore: 0,
                    headIndent: 12
                )
                result.append(makePDFParagraph(
                    text: NSAttributedString(
                        string: content,
                        attributes: [
                            .font: pdfFont(size: 9.5, weight: .regular, monospaced: true),
                            .foregroundColor: ink,
                        ]
                    ),
                    style: style
                ))
            }
        case .markdown:
            var blocks = parseBlocks(content)
            if let first = blocks.first,
               case .heading(let level, let text) = first,
               level == 1,
               text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == heading.lowercased() {
                blocks.removeFirst()
            }
            for block in blocks {
                result.append(pdfParagraph(for: block, ink: ink, secondary: secondary))
            }
        }
        return result
    }

    private static func pdfParagraph(
        for block: ExportBlock,
        ink: ExportColor,
        secondary: ExportColor
    ) -> NSAttributedString {
        switch block {
        case .heading(let level, let text):
            let sizes: [CGFloat] = [17, 15.5, 14, 13, 12.5, 12]
            let size = sizes[min(max(level, 1), 6) - 1]
            let style = pdfParagraphStyle(
                lineSpacing: 2,
                spacingAfter: 5,
                spacingBefore: 10
            )
            let content = attributedInline(text, size: size, bold: true, color: ink)
            return makePDFParagraph(text: content, style: style)
        case .paragraph(let text):
            let style = pdfParagraphStyle(
                lineSpacing: 3.5,
                spacingAfter: 9,
                spacingBefore: 0
            )
            let content = attributedInline(text, size: 11, bold: false, color: ink)
            return makePDFParagraph(text: content, style: style)
        case .codeBlock(_, let code):
            let style = pdfParagraphStyle(
                lineSpacing: 2,
                spacingAfter: 9,
                spacingBefore: 2,
                headIndent: 12
            )
            let content = NSAttributedString(
                string: code,
                attributes: [
                    .font: pdfFont(size: 9.5, weight: .regular, monospaced: true),
                    .foregroundColor: ink,
                ]
            )
            return makePDFParagraph(text: content, style: style)
        case .blockquote(let text):
            let style = pdfParagraphStyle(
                lineSpacing: 3,
                spacingAfter: 9,
                spacingBefore: 0,
                headIndent: 16
            )
            let content = attributedInline(
                text,
                size: 11,
                bold: false,
                italic: true,
                color: secondary
            )
            return makePDFParagraph(text: content, style: style)
        case .unorderedList(let items):
            let result = NSMutableAttributedString()
            let font = pdfFont(size: 11, weight: .regular)
            for item in items {
                let prefix: String
                if let checked = item.checked {
                    prefix = checked ? "☑ " : "☐ "
                } else {
                    prefix = "• "
                }
                let style = pdfParagraphStyle(
                    lineSpacing: 2.5,
                    spacingAfter: 3,
                    spacingBefore: 0,
                    headIndent: 14
                )
                let line = NSMutableAttributedString(
                    string: prefix,
                    attributes: [
                        .font: font,
                        .foregroundColor: ink,
                    ]
                )
                line.append(attributedInline(item.text, size: 11, bold: false, color: ink))
                result.append(makePDFParagraph(text: line, style: style))
            }
            return result
        case .orderedList(let start, let items):
            let result = NSMutableAttributedString()
            let font = pdfFont(size: 11, weight: .regular)
            for (offset, item) in items.enumerated() {
                let style = pdfParagraphStyle(
                    lineSpacing: 2.5,
                    spacingAfter: 3,
                    spacingBefore: 0,
                    headIndent: 18
                )
                let line = NSMutableAttributedString(
                    string: "\(start + offset). ",
                    attributes: [
                        .font: font,
                        .foregroundColor: ink,
                    ]
                )
                line.append(attributedInline(item.text, size: 11, bold: false, color: ink))
                result.append(makePDFParagraph(text: line, style: style))
            }
            return result
        case .table(let headers, let rows):
            let lines = NSMutableAttributedString()
            let allRows = [headers] + rows
            for (rowIndex, row) in allRows.enumerated() {
                if rowIndex > 0 {
                    lines.append(NSAttributedString(string: "\n"))
                }
                lines.append(pdfTableRow(
                    cells: row,
                    bold: rowIndex == 0,
                    ink: ink,
                    secondary: secondary
                ))
            }
            let style = pdfParagraphStyle(
                lineSpacing: 2,
                spacingAfter: 8,
                spacingBefore: 2,
                headIndent: 4
            )
            return makePDFParagraph(text: lines, style: style)
        case .horizontalRule:
            let style = pdfParagraphStyle(
                lineSpacing: 0,
                spacingAfter: 8,
                spacingBefore: 4
            )
            let content = NSAttributedString(
                string: String(repeating: "—", count: 42),
                attributes: [
                    .font: pdfFont(size: 9, weight: .regular),
                    .foregroundColor: secondary,
                ]
            )
            return makePDFParagraph(text: content, style: style)
        }
    }

    private static func pdfTableRow(
        cells: [String],
        bold: Bool,
        ink: ExportColor,
        secondary: ExportColor
    ) -> NSAttributedString {
        let row = NSMutableAttributedString()
        let separatorFont = pdfFont(size: 10, weight: .regular)
        for (index, cell) in cells.enumerated() {
            if index > 0 {
                row.append(NSAttributedString(
                    string: "  |  ",
                    attributes: [
                        .font: separatorFont,
                        .foregroundColor: secondary,
                    ]
                ))
            }
            row.append(attributedInline(cell, size: 10, bold: bold, color: ink))
        }
        return row
    }

    private static func attributedInline(
        _ text: String,
        size: CGFloat,
        bold: Bool,
        italic: Bool = false,
        color: ExportColor
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let segments = parseInline(text)
        if segments.isEmpty {
            let font = pdfFont(size: size, weight: bold ? .bold : .regular, italic: italic)
            return NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .foregroundColor: color,
                ]
            )
        }
        for segment in segments {
            let isBold = bold || segment.styles.contains(.bold)
            let isItalic = italic || segment.styles.contains(.italic)
            let isCode = segment.styles.contains(.code)
            let font = pdfFont(
                size: isCode ? size * 0.94 : size,
                weight: isBold ? .bold : .regular,
                monospaced: isCode,
                italic: isItalic && !isCode
            )
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: segment.destination != nil ? pdfLinkColor() : color,
            ]
            if segment.destination != nil {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if segment.styles.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            result.append(NSAttributedString(string: segment.text, attributes: attributes))
        }
        return result
    }

    private static func makePDFParagraph(
        text: NSAttributedString,
        style: NSParagraphStyle
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.append(NSAttributedString(
            string: "\n",
            attributes: [.paragraphStyle: style]
        ))
        result.addAttribute(
            .paragraphStyle,
            value: style,
            range: NSRange(location: 0, length: result.length)
        )
        return result
    }

    private static func pdfParagraphStyle(
        lineSpacing: CGFloat,
        spacingAfter: CGFloat,
        spacingBefore: CGFloat = 0,
        headIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = spacingAfter
        style.paragraphSpacingBefore = spacingBefore
        style.headIndent = headIndent
        style.firstLineHeadIndent = headIndent
        return style
    }

    private static func pdfFont(
        size: CGFloat,
        weight: ExportFontWeight,
        monospaced: Bool = false,
        italic: Bool = false
    ) -> ExportFont {
        #if canImport(UIKit)
        let resolvedWeight: UIFont.Weight
        switch weight {
        case .regular:
            resolvedWeight = .regular
        case .semibold:
            resolvedWeight = .semibold
        case .bold:
            resolvedWeight = .bold
        }
        let base: UIFont
        if monospaced {
            base = UIFont.monospacedSystemFont(ofSize: size, weight: resolvedWeight)
        } else {
            base = UIFont.systemFont(ofSize: size, weight: resolvedWeight)
        }
        if italic,
           let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
        #elseif canImport(AppKit)
        let resolvedWeight: NSFont.Weight
        switch weight {
        case .regular:
            resolvedWeight = .regular
        case .semibold:
            resolvedWeight = .semibold
        case .bold:
            resolvedWeight = .bold
        }
        let base: NSFont
        if monospaced {
            base = NSFont.monospacedSystemFont(ofSize: size, weight: resolvedWeight)
        } else {
            base = NSFont.systemFont(ofSize: size, weight: resolvedWeight)
        }
        if italic {
            let descriptor = base.fontDescriptor.withSymbolicTraits(.italic)
            if let italicFont = NSFont(descriptor: descriptor, size: size) {
                return italicFont
            }
        }
        return base
        #endif
    }

    private static func pdfColor(_ white: CGFloat) -> ExportColor {
        #if canImport(UIKit)
        return UIColor(white: white, alpha: 1)
        #elseif canImport(AppKit)
        return NSColor(white: white, alpha: 1)
        #endif
    }

    private static func pdfLinkColor() -> ExportColor {
        #if canImport(UIKit)
        return UIColor(red: 0.04, green: 0.34, blue: 0.72, alpha: 1)
        #elseif canImport(AppKit)
        return NSColor(red: 0.04, green: 0.34, blue: 0.72, alpha: 1)
        #endif
    }

    // MARK: - PDF rendering

    private static func renderPDF(_ attributed: NSAttributedString) -> Data {
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else {
            return Data()
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }
        let totalLength = attributed.length
        if totalLength == 0 {
            pdfContext.beginPDFPage(nil)
            fillPageBackground(pdfContext)
            drawPageNumber(1, in: pdfContext)
            pdfContext.endPDFPage()
            pdfContext.closePDF()
            return mutableData as Data
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let contentRect = CGRect(x: 54, y: 54, width: 504, height: 684)
        let path = CGPath(rect: contentRect, transform: nil)
        var index = 0
        var pageNumber = 1
        while index < totalLength {
            pdfContext.beginPDFPage(nil)
            fillPageBackground(pdfContext)
            let frame = CTFramesetterCreateFrame(
                framesetter,
                CFRange(location: index, length: 0),
                path,
                nil
            )
            pdfContext.textMatrix = .identity
            CTFrameDraw(frame, pdfContext)
            let visible = CTFrameGetVisibleStringRange(frame)
            drawPageNumber(pageNumber, in: pdfContext)
            pdfContext.endPDFPage()
            if visible.length <= 0 {
                break
            }
            index += visible.length
            pageNumber += 1
        }
        pdfContext.closePDF()
        return mutableData as Data
    }

    private static func fillPageBackground(_ context: CGContext) {
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
    }

    private static func drawPageNumber(_ number: Int, in context: CGContext) {
        let string = NSAttributedString(
            string: "\(number)",
            attributes: [
                .font: pdfFont(size: 9, weight: .regular),
                .foregroundColor: pdfColor(0.55),
            ]
        )
        let line = CTLineCreateWithAttributedString(string as CFAttributedString)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: 612 - 54 - width, y: 30)
        CTLineDraw(line, context)
    }
}

private enum ExportFontWeight {
    case regular
    case semibold
    case bold
}

private struct InlineStyle: OptionSet {
    let rawValue: Int

    static let bold = InlineStyle(rawValue: 1 << 0)
    static let italic = InlineStyle(rawValue: 1 << 1)
    static let strikethrough = InlineStyle(rawValue: 1 << 2)
    static let code = InlineStyle(rawValue: 1 << 3)
}

private struct InlineSegment {
    let text: String
    let styles: InlineStyle
    let destination: String?
}

private struct ExportListItem: Equatable {
    let text: String
    let checked: Bool?
}

private enum ExportBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case codeBlock(language: String, code: String)
    case blockquote(String)
    case unorderedList([ExportListItem])
    case orderedList(start: Int, items: [ExportListItem])
    case table(headers: [String], rows: [[String]])
    case horizontalRule
}

#if canImport(UIKit)
private typealias ExportFont = UIFont
private typealias ExportColor = UIColor
#elseif canImport(AppKit)
private typealias ExportFont = NSFont
private typealias ExportColor = NSColor
#endif
