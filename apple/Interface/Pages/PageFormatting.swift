import Foundation
import TapsCore

enum PageFormatting {
    static func italic(text: String, selection: NSRange) -> MarkdownEditResult {
        let source = text as NSString
        let location = min(max(0, selection.location), source.length)
        let range = NSRange(
            location: location,
            length: min(max(0, selection.length), source.length - location)
        )
        let chosen = source.substring(with: range)
        let marks = chosen.prefix(while: { $0 == "*" }).count
        let isItalic = (marks == 1 || marks == 3)
            && chosen.count > marks * 2
            && chosen.hasSuffix(String(repeating: "*", count: marks))
        let replacement = isItalic
            ? String(chosen.dropFirst().dropLast())
            : "*\(chosen)*"
        let newSelection = isItalic
            ? NSRange(location: range.location, length: range.length - 2)
            : NSRange(location: range.location + 1, length: range.length)
        return MarkdownEditResult(
            text: source.replacingCharacters(in: range, with: replacement),
            selection: newSelection,
            replacedRange: range,
            replacement: replacement
        )
    }
}
