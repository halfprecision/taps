import Foundation

public enum PageDiff: Sendable {
    public struct Chunk: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case same
            case returns
            case goes
        }

        public let id: Int
        public let kind: Kind
        public let text: String

        public init(id: Int, kind: Kind, text: String) {
            self.id = id
            self.kind = kind
            self.text = text
        }
    }

    private struct Entry {
        let kind: Chunk.Kind
        let line: String
    }

    private struct Group {
        let kind: Chunk.Kind
        var lines: [String]
    }

    public static func chunks(from current: String, to old: String) -> [Chunk] {
        let currentLines = lines(of: current)
        let oldLines = lines(of: old)
        let minCount = min(currentLines.count, oldLines.count)
        var prefix = 0
        while prefix < minCount && currentLines[prefix] == oldLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < minCount - prefix
            && currentLines[currentLines.count - 1 - suffix] == oldLines[oldLines.count - 1 - suffix] {
            suffix += 1
        }
        let currentMiddle = Array(currentLines[prefix..<(currentLines.count - suffix)])
        let oldMiddle = Array(oldLines[prefix..<(oldLines.count - suffix)])
        var entries: [Entry] = []
        entries.reserveCapacity(currentLines.count + oldLines.count)
        if prefix > 0 {
            for index in 0..<prefix {
                entries.append(Entry(kind: .same, line: currentLines[index]))
            }
        }
        if currentMiddle.count > 3000 || oldMiddle.count > 3000 {
            for line in oldMiddle {
                entries.append(Entry(kind: .returns, line: line))
            }
            for line in currentMiddle {
                entries.append(Entry(kind: .goes, line: line))
            }
        } else if !currentMiddle.isEmpty || !oldMiddle.isEmpty {
            appendDifference(
                current: currentMiddle,
                old: oldMiddle,
                into: &entries
            )
        }
        if suffix > 0 {
            for index in (currentLines.count - suffix)..<currentLines.count {
                entries.append(Entry(kind: .same, line: currentLines[index]))
            }
        }
        var groups: [Group] = []
        for entry in entries {
            if let last = groups.indices.last, groups[last].kind == entry.kind {
                groups[last].lines.append(entry.line)
            } else {
                groups.append(Group(kind: entry.kind, lines: [entry.line]))
            }
        }
        return groups.enumerated().map { offset, group in
            Chunk(
                id: offset,
                kind: group.kind,
                text: group.lines.joined(separator: "\n")
            )
        }
    }

    private static func lines(of text: String) -> [String] {
        guard !text.isEmpty else {
            return []
        }
        return text.components(separatedBy: "\n")
    }

    private static func appendDifference(
        current: [String],
        old: [String],
        into entries: inout [Entry]
    ) {
        let difference = current.difference(from: old)
        var removals: Set<Int> = []
        var insertions: Set<Int> = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                removals.insert(offset)
            case .insert(let offset, _, _):
                insertions.insert(offset)
            }
        }
        var oldIndex = 0
        var currentIndex = 0
        while oldIndex < old.count || currentIndex < current.count {
            if oldIndex < old.count && removals.contains(oldIndex) {
                entries.append(Entry(kind: .returns, line: old[oldIndex]))
                oldIndex += 1
            } else if currentIndex < current.count && insertions.contains(currentIndex) {
                entries.append(Entry(kind: .goes, line: current[currentIndex]))
                currentIndex += 1
            } else if oldIndex < old.count && currentIndex < current.count {
                entries.append(Entry(kind: .same, line: old[oldIndex]))
                oldIndex += 1
                currentIndex += 1
            } else if oldIndex < old.count {
                entries.append(Entry(kind: .returns, line: old[oldIndex]))
                oldIndex += 1
            } else if currentIndex < current.count {
                entries.append(Entry(kind: .goes, line: current[currentIndex]))
                currentIndex += 1
            }
        }
    }
}
