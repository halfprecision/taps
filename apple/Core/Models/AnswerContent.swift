import Foundation

public struct NumberedItem: Equatable, Sendable {
    public let number: Int
    public let text: String

    public init(number: Int, text: String) {
        self.number = number
        self.text = text
    }
}

public enum AnswerBlock: Equatable, Sendable {
    case heading(String)
    case paragraph(String)
    case bullets([String])
    case numbered([NumberedItem])
    case code(String)
}

/// Turns the text of an answer into simple blocks, and inline markdown into
/// styled text. User messages are never parsed.
public enum AnswerContent {
    public static func blocks(from text: String) -> [AnswerBlock] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [AnswerBlock] = []
        var index = 0
        var paragraphLines: [String] = []
        var bullets: [String] = []
        var numbered: [NumberedItem] = []

        func flushParagraph() {
            if !paragraphLines.isEmpty {
                blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
                paragraphLines.removeAll()
            }
        }

        func flushBullets() {
            if !bullets.isEmpty {
                blocks.append(.bullets(bullets))
                bullets.removeAll()
            }
        }

        func flushNumbered() {
            if !numbered.isEmpty {
                blocks.append(.numbered(numbered))
                numbered.removeAll()
            }
        }

        func flushAll() {
            flushParagraph()
            flushBullets()
            flushNumbered()
        }

        while index < lines.count {
            let line = lines[index]

            if line.hasPrefix("```") {
                flushAll()
                index += 1
                var codeLines: [String] = []
                while index < lines.count {
                    let codeLine = lines[index]
                    if codeLine.hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(codeLine)
                    index += 1
                }
                blocks.append(.code(codeLines.joined(separator: "\n")))
                continue
            }

            if let heading = headingText(from: line) {
                flushAll()
                blocks.append(.heading(heading))
                index += 1
                continue
            }

            if let bullet = bulletText(from: line) {
                flushParagraph()
                flushNumbered()
                bullets.append(bullet)
                index += 1
                continue
            }

            if let item = numberedItem(from: line) {
                flushParagraph()
                flushBullets()
                numbered.append(item)
                index += 1
                continue
            }

            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushAll()
                index += 1
                continue
            }

            flushBullets()
            flushNumbered()
            paragraphLines.append(line)
            index += 1
        }

        flushAll()
        return blocks
    }

    public static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let parsed: AttributedString
        do {
            parsed = try AttributedString(markdown: text, options: options)
        } catch {
            return AttributedString(text)
        }
        var unsafeRanges: [Range<AttributedString.Index>] = []
        for run in parsed.runs {
            guard let link = run.link else {
                continue
            }
            let scheme = link.scheme?.lowercased()
            if scheme != "http" && scheme != "https" && scheme != "mailto" {
                unsafeRanges.append(run.range)
            }
        }
        guard !unsafeRanges.isEmpty else {
            return parsed
        }
        var result = parsed
        for range in unsafeRanges {
            result[range].link = nil
        }
        return result
    }

    private static func headingText(from line: String) -> String? {
        var hashes = 0
        for character in line {
            if character == "#" {
                hashes += 1
            } else {
                break
            }
        }
        guard hashes >= 1, hashes <= 6 else {
            return nil
        }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else {
            return nil
        }
        return rest.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func bulletText(from line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func numberedItem(from line: String) -> NumberedItem? {
        var digits = ""
        var rest = line[...]
        while let first = rest.first, "0123456789".contains(first) {
            digits.append(first)
            rest = rest.dropFirst()
        }
        guard !digits.isEmpty, let number = Int(digits) else {
            return nil
        }
        guard rest.hasPrefix(". ") else {
            return nil
        }
        let text = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return NumberedItem(number: number, text: text)
    }
}
