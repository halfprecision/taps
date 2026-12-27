import Foundation

public struct MarkdownSpan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case mark
        case heading(Int)
        case bold
        case italic
        case code
        case codeBlock
        case quote
        case link
    }

    public let range: NSRange
    public let kind: Kind

    public init(range: NSRange, kind: Kind) {
        self.range = range
        self.kind = kind
    }
}

public enum MarkdownMarks {
    private static let newline: UInt16 = 10
    private static let space: UInt16 = 32
    private static let tab: UInt16 = 9
    private static let hash: UInt16 = 35
    private static let backtick: UInt16 = 96
    private static let star: UInt16 = 42
    private static let underscore: UInt16 = 95
    private static let plus: UInt16 = 43
    private static let minus: UInt16 = 45
    private static let dot: UInt16 = 46
    private static let greaterThan: UInt16 = 62
    private static let openBracket: UInt16 = 91
    private static let closeBracket: UInt16 = 93
    private static let openParen: UInt16 = 40
    private static let closeParen: UInt16 = 41
    private static let zero: UInt16 = 48
    private static let nine: UInt16 = 57
    private static let lowerX: UInt16 = 120
    private static let upperX: UInt16 = 88

    public static func spans(in text: String) -> [MarkdownSpan] {
        let units = Array(text.utf16)
        let count = units.count
        guard count > 0 else {
            return []
        }
        var spans: [MarkdownSpan] = []
        var lineStart = 0
        var inFence = false
        var fenceContentStart = 0

        while lineStart < count {
            var lineEnd = lineStart
            while lineEnd < count && units[lineEnd] != newline {
                lineEnd += 1
            }
            let nextLineStart = lineEnd < count ? lineEnd + 1 : count + 1

            if inFence {
                if fenceIndex(units, lineStart: lineStart, lineEnd: lineEnd) != nil {
                    let contentEnd: Int
                    if lineStart > fenceContentStart {
                        contentEnd = units[lineStart - 1] == newline ? lineStart - 1 : lineStart
                    } else {
                        contentEnd = fenceContentStart
                    }
                    if contentEnd > fenceContentStart {
                        append(
                            &spans,
                            location: fenceContentStart,
                            length: contentEnd - fenceContentStart,
                            kind: .codeBlock
                        )
                    }
                    if lineEnd > lineStart {
                        append(&spans, location: lineStart, length: lineEnd - lineStart, kind: .mark)
                    }
                    inFence = false
                }
            } else if fenceIndex(units, lineStart: lineStart, lineEnd: lineEnd) != nil {
                if lineEnd > lineStart {
                    append(&spans, location: lineStart, length: lineEnd - lineStart, kind: .mark)
                }
                inFence = true
                fenceContentStart = nextLineStart <= count ? nextLineStart : count
            } else if lineEnd > lineStart {
                parseLine(units, lineStart: lineStart, lineEnd: lineEnd, into: &spans)
            }

            if nextLineStart > count {
                break
            }
            lineStart = nextLineStart
        }

        if inFence && count > fenceContentStart {
            append(
                &spans,
                location: fenceContentStart,
                length: count - fenceContentStart,
                kind: .codeBlock
            )
        }
        return spans
    }

    private static func fenceIndex(
        _ units: [UInt16],
        lineStart: Int,
        lineEnd: Int
    ) -> Int? {
        var index = lineStart
        var spaces = 0
        while index < lineEnd && units[index] == space && spaces < 3 {
            index += 1
            spaces += 1
        }
        guard index + 2 < lineEnd,
              units[index] == backtick,
              units[index + 1] == backtick,
              units[index + 2] == backtick else {
            return nil
        }
        return index
    }

    private static func parseLine(
        _ units: [UInt16],
        lineStart: Int,
        lineEnd: Int,
        into spans: inout [MarkdownSpan]
    ) {
        if let heading = headingPrefix(units, lineStart: lineStart, lineEnd: lineEnd) {
            append(
                &spans,
                location: lineStart,
                length: heading.prefixEnd - lineStart,
                kind: .mark
            )
            if lineEnd > heading.prefixEnd {
                append(
                    &spans,
                    location: heading.prefixEnd,
                    length: lineEnd - heading.prefixEnd,
                    kind: .heading(heading.level)
                )
                parseInline(units, start: heading.prefixEnd, end: lineEnd, into: &spans)
            }
            return
        }
        if units[lineStart] == greaterThan {
            var prefixEnd = lineStart + 1
            if prefixEnd < lineEnd && units[prefixEnd] == space {
                prefixEnd += 1
            }
            append(&spans, location: lineStart, length: prefixEnd - lineStart, kind: .mark)
            if lineEnd > prefixEnd {
                append(&spans, location: prefixEnd, length: lineEnd - prefixEnd, kind: .quote)
                parseInline(units, start: prefixEnd, end: lineEnd, into: &spans)
            }
            return
        }
        if let list = listPrefix(units, lineStart: lineStart, lineEnd: lineEnd) {
            append(&spans, location: lineStart, length: list - lineStart, kind: .mark)
            if lineEnd > list {
                parseInline(units, start: list, end: lineEnd, into: &spans)
            }
            return
        }
        parseInline(units, start: lineStart, end: lineEnd, into: &spans)
    }

    private static func headingPrefix(
        _ units: [UInt16],
        lineStart: Int,
        lineEnd: Int
    ) -> (level: Int, prefixEnd: Int)? {
        var hashes = 0
        var index = lineStart
        while index < lineEnd && units[index] == hash {
            hashes += 1
            index += 1
        }
        guard hashes >= 1, hashes <= 6, index < lineEnd, units[index] == space else {
            return nil
        }
        return (hashes, index + 1)
    }

    private static func listPrefix(
        _ units: [UInt16],
        lineStart: Int,
        lineEnd: Int
    ) -> Int? {
        var lineStart = lineStart
        while lineStart < lineEnd && (units[lineStart] == space || units[lineStart] == tab) {
            lineStart += 1
        }
        guard lineStart < lineEnd else {
            return nil
        }
        let first = units[lineStart]
        if first == minus || first == star || first == plus {
            guard lineStart + 1 < lineEnd, units[lineStart + 1] == space else {
                return nil
            }
            var index = lineStart + 2
            if index + 2 < lineEnd,
               units[index] == openBracket,
               units[index + 2] == closeBracket,
               (units[index + 1] == space
                || units[index + 1] == lowerX
                || units[index + 1] == upperX) {
                index += 3
                if index < lineEnd && units[index] == space {
                    index += 1
                }
            }
            return index
        }
        var index = lineStart
        while index < lineEnd && units[index] >= zero && units[index] <= nine {
            index += 1
        }
        guard index > lineStart,
              index + 1 < lineEnd,
              units[index] == dot,
              units[index + 1] == space else {
            return nil
        }
        return index + 2
    }

    private static func parseInline(
        _ units: [UInt16],
        start: Int,
        end: Int,
        into spans: inout [MarkdownSpan]
    ) {
        var index = start
        var noDoubleStar = false
        var noDoubleUnderscore = false
        var noSingleStar = false
        var noSingleUnderscore = false
        var exhaustedCodeRuns: Set<Int> = []
        var noMoreClosingBrackets = false
        var noMoreClosingParens = false
        var cachedBracketClose: Int?
        while index < end {
            let unit = units[index]
            if unit == backtick {
                var run = 0
                while index + run < end && units[index + run] == backtick {
                    run += 1
                }
                var closing: Int?
                if !exhaustedCodeRuns.contains(run) {
                    closing = findRun(units, marker: backtick, run: run, from: index + run, to: end)
                    if closing == nil {
                        exhaustedCodeRuns.insert(run)
                    }
                }
                if let close = closing {
                    append(&spans, location: index, length: run, kind: .mark)
                    if close > index + run {
                        append(
                            &spans,
                            location: index + run,
                            length: close - (index + run),
                            kind: .code
                        )
                    }
                    append(&spans, location: close, length: run, kind: .mark)
                    index = close + run
                } else {
                    append(&spans, location: index, length: run, kind: .mark)
                    index += run
                }
                continue
            }
            if unit == star || unit == underscore {
                let isStar = unit == star
                let markLength = index + 1 < end && units[index + 1] == unit ? 2 : 1
                guard canOpen(units, at: index, length: markLength, start: start, end: end) else {
                    index += markLength
                    continue
                }
                if index + 1 < end && units[index + 1] == unit {
                    let exhausted = isStar ? noDoubleStar : noDoubleUnderscore
                    var closing: Int?
                    if !exhausted {
                        closing = findRun(units, marker: unit, run: 2, from: index + 2, to: end)
                        if closing == nil {
                            if isStar {
                                noDoubleStar = true
                            } else {
                                noDoubleUnderscore = true
                            }
                        }
                    }
                    if let close = closing {
                        append(&spans, location: index, length: 2, kind: .mark)
                        if close > index + 2 {
                            append(
                                &spans,
                                location: index + 2,
                                length: close - (index + 2),
                                kind: .bold
                            )
                        }
                        append(&spans, location: close, length: 2, kind: .mark)
                        index = close + 2
                    } else {
                        append(&spans, location: index, length: 2, kind: .mark)
                        index += 2
                    }
                    continue
                }
                let exhausted = isStar ? noSingleStar : noSingleUnderscore
                var closing: Int?
                if !exhausted {
                    closing = findSingle(units, marker: unit, from: index + 1, to: end)
                    if closing == nil {
                        if isStar {
                            noSingleStar = true
                        } else {
                            noSingleUnderscore = true
                        }
                    }
                }
                if let close = closing {
                    append(&spans, location: index, length: 1, kind: .mark)
                    if close > index + 1 {
                        append(
                            &spans,
                            location: index + 1,
                            length: close - (index + 1),
                            kind: .italic
                        )
                    }
                    append(&spans, location: close, length: 1, kind: .mark)
                    index = close + 1
                } else {
                    append(&spans, location: index, length: 1, kind: .mark)
                    index += 1
                }
                continue
            }
            if unit == openBracket && !noMoreClosingBrackets {
                let bracketStart = index + 1
                let bracketClose: Int?
                if let cached = cachedBracketClose, cached >= bracketStart, cached < end {
                    bracketClose = cached
                } else {
                    bracketClose = findCharacter(
                        units,
                        character: closeBracket,
                        from: bracketStart,
                        to: end
                    )
                    if let bracketClose {
                        cachedBracketClose = bracketClose
                    } else {
                        noMoreClosingBrackets = true
                    }
                }
                if let bracketClose {
                    if bracketClose + 1 < end,
                       units[bracketClose + 1] == openParen,
                       !noMoreClosingParens,
                       let parenClose = findCharacter(
                        units,
                        character: closeParen,
                        from: bracketClose + 2,
                        to: end
                       ) {
                        append(&spans, location: index, length: 1, kind: .mark)
                        if bracketClose > index + 1 {
                            append(
                                &spans,
                                location: index + 1,
                                length: bracketClose - (index + 1),
                                kind: .link
                            )
                        }
                        append(
                            &spans,
                            location: bracketClose,
                            length: parenClose - bracketClose + 1,
                            kind: .mark
                        )
                        index = parenClose + 1
                        cachedBracketClose = nil
                        continue
                    } else if bracketClose + 1 < end && units[bracketClose + 1] == openParen
                        && !noMoreClosingParens {
                        noMoreClosingParens = true
                    }
                }
                append(&spans, location: index, length: 1, kind: .mark)
                index += 1
                continue
            }
            index += 1
        }
    }

    /// A mark needs text right after it, and an underscore inside a word (`file_name`) is just a character.
    private static func canOpen(
        _ units: [UInt16],
        at index: Int,
        length: Int,
        start: Int,
        end: Int
    ) -> Bool {
        let next = index + length
        guard next < end, units[next] != space, units[next] != tab else {
            return false
        }
        guard units[index] == underscore, index > start else {
            return true
        }
        return !isWordUnit(units[index - 1])
    }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        (48...57).contains(unit) || (65...90).contains(unit)
            || (97...122).contains(unit) || unit >= 128
    }

    private static func findRun(
        _ units: [UInt16],
        marker: UInt16,
        run: Int,
        from: Int,
        to: Int
    ) -> Int? {
        guard run > 0, from + run <= to else {
            return nil
        }
        var index = from
        while index + run <= to {
            var matched = true
            var offset = 0
            while offset < run {
                if units[index + offset] != marker {
                    matched = false
                    break
                }
                offset += 1
            }
            if matched {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func findSingle(
        _ units: [UInt16],
        marker: UInt16,
        from: Int,
        to: Int
    ) -> Int? {
        var index = from
        while index < to {
            if units[index] == marker {
                if index + 1 < to && units[index + 1] == marker {
                    index += 2
                    continue
                }
                return index
            }
            index += 1
        }
        return nil
    }

    private static func findCharacter(
        _ units: [UInt16],
        character: UInt16,
        from: Int,
        to: Int
    ) -> Int? {
        var index = from
        while index < to {
            if units[index] == character {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func append(
        _ spans: inout [MarkdownSpan],
        location: Int,
        length: Int,
        kind: MarkdownSpan.Kind
    ) {
        guard length > 0 else {
            return
        }
        spans.append(MarkdownSpan(range: NSRange(location: location, length: length), kind: kind))
    }
}

public struct MarkdownEditResult: Equatable, Sendable {
    public let text: String
    public let selection: NSRange
    public let replacedRange: NSRange
    public let replacement: String

    public init(
        text: String,
        selection: NSRange,
        replacedRange: NSRange,
        replacement: String
    ) {
        self.text = text
        self.selection = selection
        self.replacedRange = replacedRange
        self.replacement = replacement
    }
}

public enum MarkdownEdit {
    public static func heading(text: String, selection: NSRange) -> MarkdownEditResult {
        let ns = text as NSString
        let selected = clamped(selection, length: ns.length)
        let start = lineStart(at: selected.location, in: ns)
        let end = lineEnd(from: start, in: ns)
        var hashes = 0
        while start + hashes < end && hashes < 7 && ns.character(at: start + hashes) == 35 {
            hashes += 1
        }
        let hasHeading = hashes >= 1 && hashes <= 6 && start + hashes < end
            && ns.character(at: start + hashes) == 32
        let replacedRange: NSRange
        let replacement: String
        if !hasHeading {
            replacedRange = NSRange(location: start, length: 0)
            replacement = "## "
        } else if hashes == 2 {
            replacedRange = NSRange(location: start, length: hashes + 1)
            replacement = "### "
        } else {
            replacedRange = NSRange(location: start, length: hashes + 1)
            replacement = ""
        }
        let delta = (replacement as NSString).length - replacedRange.length
        var newSelection = selected
        if newSelection.location >= start {
            newSelection.location = max(start, newSelection.location + delta)
        }
        return makeResult(
            text: text,
            replacedRange: replacedRange,
            replacement: replacement,
            selection: newSelection
        )
    }

    public static func bold(text: String, selection: NSRange) -> MarkdownEditResult {
        let ns = text as NSString
        let selected = clamped(selection, length: ns.length)
        if selected.length == 0 {
            return makeResult(
                text: text,
                replacedRange: NSRange(location: selected.location, length: 0),
                replacement: "****",
                selection: NSRange(location: selected.location + 2, length: 0)
            )
        }
        let chosen = ns.substring(with: selected)
        if selected.location >= 2 && selected.location + selected.length + 2 <= ns.length {
            let before = ns.substring(with: NSRange(location: selected.location - 2, length: 2))
            let after = ns.substring(
                with: NSRange(location: selected.location + selected.length, length: 2)
            )
            if (before == "**" && after == "**") || (before == "__" && after == "__") {
                return makeResult(
                    text: text,
                    replacedRange: NSRange(location: selected.location - 2, length: selected.length + 4),
                    replacement: chosen,
                    selection: NSRange(location: selected.location - 2, length: selected.length)
                )
            }
        }
        if selected.length >= 4 && chosen.hasPrefix("**") && chosen.hasSuffix("**") {
            let inner = String(chosen.dropFirst(2).dropLast(2))
            return makeResult(
                text: text,
                replacedRange: selected,
                replacement: inner,
                selection: NSRange(
                    location: selected.location,
                    length: (inner as NSString).length
                )
            )
        }
        if selected.length >= 4 && chosen.hasPrefix("__") && chosen.hasSuffix("__") {
            let inner = String(chosen.dropFirst(2).dropLast(2))
            return makeResult(
                text: text,
                replacedRange: selected,
                replacement: inner,
                selection: NSRange(
                    location: selected.location,
                    length: (inner as NSString).length
                )
            )
        }
        return makeResult(
            text: text,
            replacedRange: selected,
            replacement: "**" + chosen + "**",
            selection: NSRange(location: selected.location + 2, length: selected.length)
        )
    }

    public static func bulletList(text: String, selection: NSRange) -> MarkdownEditResult {
        lineEdit(text: text, selection: selection) { lines in
            let bulletPrefixes = ["- ", "* ", "+ "]
            let allBullets = lines.allSatisfy { line in
                bulletPrefixes.contains { line.hasPrefix($0) }
            }
            if allBullets {
                return lines.map { String($0.dropFirst(2)) }
            }
            return lines.map { line in
                bulletPrefixes.contains { line.hasPrefix($0) } ? line : "- " + line
            }
        }
    }

    public static func checklist(text: String, selection: NSRange) -> MarkdownEditResult {
        lineEdit(text: text, selection: selection) { lines in
            let prefixes = ["- [ ] ", "- [x] ", "- [X] "]
            let allChecklists = lines.allSatisfy { isChecklist($0, prefixes: prefixes) }
            if allChecklists {
                return lines.map { line in
                    if let prefix = prefixes.first(where: { line.hasPrefix($0) }) {
                        return String(line.dropFirst(prefix.utf16.count))
                    }
                    return ""
                }
            }
            let bulletPrefixes = ["- ", "* ", "+ "]
            return lines.map { line in
                if isChecklist(line, prefixes: prefixes) {
                    return line
                }
                if let bullet = bulletPrefixes.first(where: { line.hasPrefix($0) }) {
                    return "- [ ] " + String(line.dropFirst(bullet.utf16.count))
                }
                return "- [ ] " + line
            }
        }
    }

    public static func link(text: String, selection: NSRange) -> MarkdownEditResult {
        let ns = text as NSString
        let selected = clamped(selection, length: ns.length)
        let chosen = ns.substring(with: selected)
        if chosen.isEmpty {
            return makeResult(
                text: text,
                replacedRange: selected,
                replacement: "[text](url)",
                selection: NSRange(location: selected.location + 7, length: 3)
            )
        }
        let selectedLength = (chosen as NSString).length
        return makeResult(
            text: text,
            replacedRange: selected,
            replacement: "[\(chosen)](url)",
            selection: NSRange(location: selected.location + selectedLength + 3, length: 3)
        )
    }

    private static func isChecklist(_ line: String, prefixes: [String]) -> Bool {
        if prefixes.contains(where: { line.hasPrefix($0) }) {
            return true
        }
        return line == "- [ ]" || line == "- [x]" || line == "- [X]"
    }

    private struct LineInfo {
        let oldStart: Int
        let oldEnd: Int
        let oldLength: Int
        let newStart: Int
        let newLength: Int

        var delta: Int {
            newLength - oldLength
        }
    }

    private static func lineEdit(
        text: String,
        selection: NSRange,
        transform: ([String]) -> [String]
    ) -> MarkdownEditResult {
        let ns = text as NSString
        let selected = clamped(selection, length: ns.length)
        let firstIndex = selected.location
        let lastIndex: Int
        if selected.length > 0 {
            let end = selected.location + selected.length
            lastIndex = max(selected.location, min(end - 1, max(0, ns.length - 1)))
        } else {
            lastIndex = min(selected.location, ns.length)
        }
        let blockStart = lineStart(at: firstIndex, in: ns)
        let lastLineStart = lineStart(at: lastIndex, in: ns)
        let blockEnd = lineEnd(from: lastLineStart, in: ns)
        let blockString = ns.substring(
            with: NSRange(location: blockStart, length: max(0, blockEnd - blockStart))
        )
        let lines = blockString.isEmpty ? [""] : blockString.components(separatedBy: "\n")
        let updated = transform(lines)
        let infos = buildLineInfos(
            lines: lines,
            updated: updated,
            blockStart: blockStart
        )
        let replacement = updated.joined(separator: "\n")
        let oldRange = NSRange(location: blockStart, length: max(0, blockEnd - blockStart))
        let isCaret = selected.length == 0
        let newStart = mapPosition(
            selected.location,
            infos: infos,
            oldEnd: blockEnd,
            staysAtLineStart: !isCaret
        )
        let oldEndPosition = selected.location + selected.length
        let newEnd = mapPosition(
            oldEndPosition,
            infos: infos,
            oldEnd: blockEnd,
            staysAtLineStart: !isCaret
        )
        let newSelection = NSRange(
            location: newStart,
            length: max(0, newEnd - newStart)
        )
        return makeResult(
            text: text,
            replacedRange: oldRange,
            replacement: replacement,
            selection: newSelection
        )
    }

    private static func buildLineInfos(
        lines: [String],
        updated: [String],
        blockStart: Int
    ) -> [LineInfo] {
        var infos: [LineInfo] = []
        var oldCursor = blockStart
        var newCursor = blockStart
        for (index, line) in lines.enumerated() {
            let oldLength = (line as NSString).length
            let newLine = index < updated.count ? updated[index] : line
            let newLength = (newLine as NSString).length
            infos.append(
                LineInfo(
                    oldStart: oldCursor,
                    oldEnd: oldCursor + oldLength,
                    oldLength: oldLength,
                    newStart: newCursor,
                    newLength: newLength
                )
            )
            oldCursor += oldLength + 1
            newCursor += newLength + 1
        }
        return infos
    }

    private static func mapPosition(
        _ position: Int,
        infos: [LineInfo],
        oldEnd: Int,
        staysAtLineStart: Bool
    ) -> Int {
        guard let last = infos.last else {
            return position
        }
        for (index, info) in infos.enumerated() {
            if position >= info.oldStart && position <= info.oldEnd {
                if staysAtLineStart && position == info.oldStart {
                    return info.newStart
                }
                let offset = position - info.oldStart
                let mapped = min(info.newLength, max(0, offset + info.delta))
                return info.newStart + mapped
            }
            if index + 1 < infos.count {
                let nextStart = infos[index + 1].oldStart
                if position >= info.oldEnd && position < nextStart {
                    return info.newStart + info.newLength
                }
            }
        }
        if position <= oldEnd {
            return last.newStart + last.newLength
        }
        let totalDelta = (last.newStart + last.newLength) - (last.oldStart + last.oldLength)
        return position + totalDelta
    }

    private static func lineStart(at index: Int, in ns: NSString) -> Int {
        var start = min(max(0, index), ns.length)
        while start > 0 && ns.character(at: start - 1) != 10 {
            start -= 1
        }
        return start
    }

    private static func lineEnd(from start: Int, in ns: NSString) -> Int {
        var end = min(max(0, start), ns.length)
        while end < ns.length && ns.character(at: end) != 10 {
            end += 1
        }
        return end
    }

    private static func clamped(_ range: NSRange, length: Int) -> NSRange {
        let location = min(max(0, range.location), length)
        let maxLength = max(0, length - location)
        let rangeLength = min(max(0, range.length), maxLength)
        return NSRange(location: location, length: rangeLength)
    }

    private static func makeResult(
        text: String,
        replacedRange: NSRange,
        replacement: String,
        selection: NSRange
    ) -> MarkdownEditResult {
        let ns = text as NSString
        let safeRange = clamped(replacedRange, length: ns.length)
        let newText = ns.replacingCharacters(in: safeRange, with: replacement)
        let newLength = (newText as NSString).length
        return MarkdownEditResult(
            text: newText,
            selection: clamped(selection, length: newLength),
            replacedRange: safeRange,
            replacement: replacement
        )
    }
}
