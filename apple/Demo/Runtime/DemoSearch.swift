import Foundation
import TapsCore

extension DemoService {
    func search(
        query: String,
        types: [SearchResultType]?,
        limit: Int?,
        adminToken: String?
    ) async throws -> SearchResponse {
        try await warmUp()
        try ensureOnline()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SearchResponse(query: query, results: [])
        }
        let needle = DemoStories.folded(trimmed)
        let allowedTypes = types.map(Set.init)
        let now = await clock.now()
        var results: [(rank: Int, result: SearchResult)] = []

        func allowed(_ type: SearchResultType) -> Bool {
            allowedTypes?.contains(type) ?? true
        }

        if allowed(.chat) {
            for chat in chats {
                guard DemoStories.folded(chat.title).contains(needle) else {
                    continue
                }
                let latest = (messages[chat.id] ?? [])
                    .sorted { $0.seq > $1.seq }
                    .first
                let snippet = latest.map { Self.snippet(in: $0.text, needle: needle) } ?? "Chat"
                results.append((
                    0,
                    SearchResult(
                        type: .chat,
                        id: chat.id,
                        title: chat.displayTitle,
                        snippet: snippet,
                        updatedAt: chat.updatedAt,
                        chatId: chat.id
                    )
                ))
            }
        }

        if allowed(.message) {
            for chat in chats {
                for message in messages[chat.id] ?? [] {
                    let text = message.text
                    guard !text.isEmpty,
                          DemoStories.folded(text).contains(needle) else {
                        continue
                    }
                    results.append((
                        1,
                        SearchResult(
                            type: .message,
                            id: message.id,
                            title: chat.displayTitle,
                            snippet: Self.snippet(in: text, needle: needle),
                            updatedAt: message.createdAt,
                            chatId: chat.id,
                            messageId: message.id
                        )
                    ))
                }
            }
        }

        if allowed(.task) {
            for record in tasks.values {
                let haystack = [
                    record.item.title,
                    record.prompt,
                    record.item.summary ?? "",
                    record.result ?? "",
                    record.item.error?.message ?? "",
                ].joined(separator: " ")
                guard DemoStories.folded(haystack).contains(needle) else {
                    continue
                }
                let source: String
                if DemoStories.folded(record.item.title).contains(needle) {
                    source = record.item.title
                } else if DemoStories.folded(record.prompt).contains(needle) {
                    source = record.prompt
                } else if let summary = record.item.summary,
                          DemoStories.folded(summary).contains(needle) {
                    source = summary
                } else if let result = record.result,
                          DemoStories.folded(result).contains(needle) {
                    source = result
                } else {
                    source = record.item.error?.message ?? record.item.title
                }
                results.append((
                    2,
                    SearchResult(
                        type: .task,
                        id: record.id,
                        title: record.item.title,
                        snippet: Self.snippet(in: source, needle: needle),
                        updatedAt: record.item.updatedAt,
                        taskId: record.id
                    )
                ))
            }
        }

        if allowed(.page) {
            for state in pages.values {
                let record = state.record
                let haystack = "\(record.item.title) \(record.item.summary) \(record.content)"
                guard DemoStories.folded(haystack).contains(needle) else {
                    continue
                }
                let source: String
                if DemoStories.folded(record.item.title).contains(needle) {
                    source = record.item.title
                } else if DemoStories.folded(record.item.summary).contains(needle) {
                    source = record.item.summary
                } else {
                    source = record.content
                }
                results.append((
                    3,
                    SearchResult(
                        type: .page,
                        id: record.id,
                        title: record.item.title,
                        snippet: Self.snippet(in: source, needle: needle),
                        updatedAt: record.item.updatedAt,
                        pageId: record.id
                    )
                ))
            }
        }

        if allowed(.memory) {
            let memoryMatches = memorySearch(query: trimmed, limit: nil, now: now)
            for item in memoryMatches {
                let source = DemoStories.folded(item.title).contains(needle)
                    ? item.title
                    : item.body
                results.append((
                    4,
                    SearchResult(
                        type: .memory,
                        id: item.id,
                        title: item.title,
                        snippet: Self.snippet(in: source, needle: needle),
                        updatedAt: item.updatedAt,
                        memoryId: item.id
                    )
                ))
            }
        }

        results.sort { lhs, rhs in
            if lhs.rank != rhs.rank {
                return lhs.rank < rhs.rank
            }
            if lhs.result.updatedAt != rhs.result.updatedAt {
                return lhs.result.updatedAt > rhs.result.updatedAt
            }
            return lhs.result.id < rhs.result.id
        }
        var ordered = results.map(\.result)
        if let limit {
            ordered = Array(ordered.prefix(max(0, limit)))
        }
        return SearchResponse(query: query, results: ordered)
    }

    static func snippet(in text: String, needle: String) -> String {
        let lines = text
            .split(whereSeparator: { $0.isNewline })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let matching = lines.first { DemoStories.folded($0).contains(needle) }
        let chosen = matching ?? lines.first ?? text
        let collapsed = chosen
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.count <= 160 {
            return collapsed
        }
        return String(collapsed.prefix(159)) + "…"
    }
}
