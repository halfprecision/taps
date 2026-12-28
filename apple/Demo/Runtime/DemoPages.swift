import Foundation
import TapsCore

extension DemoService {
    func listPages(
        botId: String?,
        chatId: String?,
        query: String?,
        limit: Int?
    ) async throws -> [PageListItem] {
        try await warmUp()
        try ensureOnline()
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let foldedNeedle = needle.isEmpty ? nil : DemoStories.folded(needle)
        let filtered = pages.values
            .map(\.record)
            .filter { record in
                if let botId, record.item.botId != botId {
                    return false
                }
                if let chatId, record.item.chatId != chatId {
                    return false
                }
                if let foldedNeedle {
                    let haystack = DemoStories.folded(
                        "\(record.item.title) \(record.item.summary) \(record.content)"
                    )
                    if !haystack.contains(foldedNeedle) {
                        return false
                    }
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.item.updatedAt != rhs.item.updatedAt {
                    return lhs.item.updatedAt > rhs.item.updatedAt
                }
                return lhs.item.id < rhs.item.id
            }
            .map(\.item)
        if let limit {
            return Array(filtered.prefix(max(0, limit)))
        }
        return filtered
    }

    func getPage(id: String) async throws -> PageRecord {
        try await warmUp()
        try ensureOnline()
        guard let page = pages[id] else {
            throw serverError(status: 404, code: "not_found", message: "That page no longer exists.")
        }
        return page.record
    }

    func createPage(_ page: PageCreate) async throws -> PageRecord {
        try await warmUp()
        try ensureOnline()
        guard page.botId == bot.id else {
            throw serverError(status: 404, code: "not_found", message: "That assistant no longer exists.")
        }
        let trimmedTitle = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Give the page a title.")
        }
        guard trimmedTitle.count <= 200 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "Keep the title to 200 characters or fewer."
            )
        }
        guard page.content.count <= 200_000 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "The page is too long. Use 200,000 characters or fewer."
            )
        }
        let now = await clock.now()
        let id = "p-new-\(nextPageID)"
        nextPageID += 1
        let contentType = page.contentType ?? .markdown
        let summary = page.summary ?? Self.summarize(page.content)
        let item = PageListItem(
            id: id,
            botId: page.botId,
            chatId: page.chatId,
            title: trimmedTitle,
            summary: summary,
            contentType: contentType,
            version: 1,
            createdAt: now,
            updatedAt: now
        )
        let record = PageRecord(item: item, content: page.content)
        let revision = PageRevision(
            item: PageRevisionListItem(
                pageId: id,
                version: 1,
                title: trimmedTitle,
                summary: summary,
                contentType: contentType,
                author: .user,
                createdAt: now
            ),
            content: page.content
        )
        pages[id] = DemoPageState(record: record, revisions: [revision])
        publishProjection()
        return record
    }

    func updatePage(id: String, _ patch: PageUpdate) async throws -> PageRecord {
        try await warmUp()
        try ensureOnline()
        guard let state = pages[id] else {
            throw serverError(status: 404, code: "not_found", message: "That page no longer exists.")
        }
        let current = state.record
        var injected = false
        if scenario == .conflict,
           id == DemoSeed.handoverPageID,
           patch.expectedVersion == 3,
           current.item.version == 3,
           !conflictInjectedPages.contains(id) {
            conflictInjectedPages.insert(id)
            let now = await clock.now()
            let injectedContent = current.content + "\n\nEdited elsewhere before this save."
            let injectedItem = PageListItem(
                id: current.item.id,
                botId: current.item.botId,
                chatId: current.item.chatId,
                title: current.item.title,
                summary: Self.summarize(injectedContent),
                contentType: current.item.contentType,
                version: 4,
                createdAt: current.item.createdAt,
                updatedAt: now
            )
            let injectedRecord = PageRecord(item: injectedItem, content: injectedContent)
            let revision = PageRevision(
                item: PageRevisionListItem(
                    pageId: id,
                    version: 4,
                    title: injectedItem.title,
                    summary: injectedItem.summary,
                    contentType: injectedItem.contentType,
                    author: .user,
                    createdAt: now
                ),
                content: injectedContent
            )
            pages[id] = DemoPageState(
                record: injectedRecord,
                revisions: [revision] + state.revisions
            )
            injected = true
            publishProjection()
        }
        if injected || (patch.expectedVersion != nil && patch.expectedVersion != current.item.version) {
            throw serverError(
                status: 409,
                code: "version_conflict",
                message: "This page changed somewhere else."
            )
        }
        let newTitle = patch.title.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? current.item.title
        guard !newTitle.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Give the page a title.")
        }
        guard newTitle.count <= 200 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "Keep the title to 200 characters or fewer."
            )
        }
        let newContent = patch.content ?? current.content
        guard newContent.count <= 200_000 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "The page is too long. Use 200,000 characters or fewer."
            )
        }
        let newContentType = patch.contentType ?? current.item.contentType
        let newSummary: String
        if let summary = patch.summary {
            newSummary = summary
        } else if patch.content != nil {
            newSummary = Self.summarize(newContent)
        } else {
            newSummary = current.item.summary
        }
        let now = await clock.now()
        let newVersion = current.item.version + 1
        let item = PageListItem(
            id: current.item.id,
            botId: current.item.botId,
            chatId: current.item.chatId,
            title: newTitle,
            summary: newSummary,
            contentType: newContentType,
            version: newVersion,
            createdAt: current.item.createdAt,
            updatedAt: now
        )
        let record = PageRecord(item: item, content: newContent)
        let revision = PageRevision(
            item: PageRevisionListItem(
                pageId: id,
                version: newVersion,
                title: newTitle,
                summary: newSummary,
                contentType: newContentType,
                author: .user,
                createdAt: now
            ),
            content: newContent
        )
        var revisions = state.revisions
        revisions.append(revision)
        pages[id] = DemoPageState(record: record, revisions: revisions)
        publishProjection()
        return record
    }

    func deletePage(id: String) async throws {
        try await warmUp()
        try ensureOnline()
        guard pages[id] != nil else {
            throw serverError(status: 404, code: "not_found", message: "That page no longer exists.")
        }
        pages.removeValue(forKey: id)
        publishProjection()
    }

    func listPageRevisions(
        pageId: String,
        limit: Int?,
        before: Int?
    ) async throws -> [PageRevisionListItem] {
        try await warmUp()
        try ensureOnline()
        guard let state = pages[pageId] else {
            throw serverError(status: 404, code: "not_found", message: "That page no longer exists.")
        }
        var revisions = state.revisions
            .map(\.item)
            .sorted { lhs, rhs in
                if lhs.version != rhs.version {
                    return lhs.version > rhs.version
                }
                return lhs.createdAt > rhs.createdAt
            }
        if let before {
            revisions = revisions.filter { $0.version < before }
        }
        let count = max(1, limit ?? 50)
        return Array(revisions.prefix(count))
    }

    func getPageRevision(
        pageId: String,
        version: Int
    ) async throws -> PageRevision {
        try await warmUp()
        try ensureOnline()
        guard let state = pages[pageId] else {
            throw serverError(status: 404, code: "not_found", message: "That page no longer exists.")
        }
        guard let revision = state.revisions.first(where: { $0.item.version == version }) else {
            throw serverError(status: 404, code: "not_found", message: "That version no longer exists.")
        }
        return revision
    }

    static func summarize(_ content: String) -> String {
        let lines = content
            .split(whereSeparator: { $0.isNewline })
            .map { line -> String in
                var text = String(line).trimmingCharacters(in: .whitespaces)
                while text.hasPrefix("#") {
                    text.removeFirst()
                }
                if text.hasPrefix("- ") || text.hasPrefix("* ") {
                    text.removeFirst(2)
                }
                return text.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: " ")
        let collapsed = joined
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.count <= 120 {
            return collapsed
        }
        return String(collapsed.prefix(119)) + "…"
    }
}
