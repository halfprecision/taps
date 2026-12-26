import Foundation
import Synchronization
@testable import TapsCore

enum PageCall: Equatable, Sendable {
    case listPages(botId: String?, chatId: String?, query: String?, limit: Int?)
    case getPage(id: String)
    case createPage(PageCreate)
    case updatePage(id: String, patch: PageUpdate)
    case deletePage(id: String)
    case listPageRevisions(pageId: String, limit: Int?, before: Int?)
    case getPageRevision(pageId: String, version: Int)
}

typealias PageListHandler = @Sendable (String?, String?, String?, Int?) async throws -> [PageListItem]
typealias PageGetHandler = @Sendable (String) async throws -> PageRecord
typealias PageCreateHandler = @Sendable (PageCreate) async throws -> PageRecord
typealias PageUpdateHandler = @Sendable (String, PageUpdate) async throws -> PageRecord
typealias PageDeleteHandler = @Sendable (String) async throws -> Void
typealias PageListRevisionsHandler = @Sendable (String, Int?, Int?) async throws -> [PageRevisionListItem]
typealias PageGetRevisionHandler = @Sendable (String, Int) async throws -> PageRevision

final class FakePageStore: Sendable {
    private struct State: Sendable {
        var calls: [PageCall] = []
        var pages: [PageRecord] = []
        var revisions: [String: [PageRevision]] = [:]
        var nextId = 1
        var clock: TimeInterval = 1000
        var listHandler: PageListHandler?
        var getHandler: PageGetHandler?
        var createHandler: PageCreateHandler?
        var updateHandler: PageUpdateHandler?
        var deleteHandler: PageDeleteHandler?
        var listRevisionsHandler: PageListRevisionsHandler?
        var getRevisionHandler: PageGetRevisionHandler?

        mutating func nextDate() -> Date {
            clock += 1
            return Date(timeIntervalSince1970: clock)
        }
    }

    private let state = Mutex(State())

    var calls: [PageCall] {
        state.withLock { $0.calls }
    }

    func clearCalls() {
        state.withLock { $0.calls = [] }
    }

    func setPages(_ pages: [PageRecord]) {
        state.withLock { $0.pages = pages }
    }

    func setRevisions(_ revisions: [PageRevision], for pageId: String) {
        state.withLock { $0.revisions[pageId] = revisions }
    }

    func setListHandler(_ handler: PageListHandler?) {
        state.withLock { $0.listHandler = handler }
    }

    func setGetHandler(_ handler: PageGetHandler?) {
        state.withLock { $0.getHandler = handler }
    }

    func setCreateHandler(_ handler: PageCreateHandler?) {
        state.withLock { $0.createHandler = handler }
    }

    func setUpdateHandler(_ handler: PageUpdateHandler?) {
        state.withLock { $0.updateHandler = handler }
    }

    func setDeleteHandler(_ handler: PageDeleteHandler?) {
        state.withLock { $0.deleteHandler = handler }
    }

    func setListRevisionsHandler(_ handler: PageListRevisionsHandler?) {
        state.withLock { $0.listRevisionsHandler = handler }
    }

    func setGetRevisionHandler(_ handler: PageGetRevisionHandler?) {
        state.withLock { $0.getRevisionHandler = handler }
    }

    func listPages(
        botId: String?,
        chatId: String?,
        query: String?,
        limit: Int?
    ) async throws -> [PageListItem] {
        let handler = state.withLock { state -> PageListHandler? in
            state.calls.append(.listPages(botId: botId, chatId: chatId, query: query, limit: limit))
            return state.listHandler
        }
        if let handler {
            return try await handler(botId, chatId, query, limit)
        }
        return state.withLock { state in
            Self.defaultList(
                state.pages,
                botId: botId,
                chatId: chatId,
                query: query,
                limit: limit
            )
        }
    }

    func getPage(id: String) async throws -> PageRecord {
        let handler = state.withLock { state -> PageGetHandler? in
            state.calls.append(.getPage(id: id))
            return state.getHandler
        }
        if let handler {
            return try await handler(id)
        }
        let record = state.withLock { state in
            state.pages.first(where: { $0.id == id })
        }
        guard let record else {
            throw Self.notFound()
        }
        return record
    }

    func createPage(_ page: PageCreate) async throws -> PageRecord {
        let handler = state.withLock { state -> PageCreateHandler? in
            state.calls.append(.createPage(page))
            return state.createHandler
        }
        if let handler {
            return try await handler(page)
        }
        return state.withLock { state in
            let id = "page-\(state.nextId)"
            state.nextId += 1
            let date = state.nextDate()
            let item = PageListItem(
                id: id,
                botId: page.botId,
                chatId: page.chatId,
                title: page.title,
                summary: page.summary ?? "",
                contentType: page.contentType ?? .markdown,
                version: 1,
                createdAt: date,
                updatedAt: date
            )
            let record = PageRecord(item: item, content: page.content)
            state.pages.insert(record, at: 0)
            let revision = PageRevision(
                item: PageRevisionListItem(
                    pageId: id,
                    version: 1,
                    title: item.title,
                    summary: item.summary,
                    contentType: item.contentType,
                    author: .user,
                    createdAt: date
                ),
                content: page.content
            )
            state.revisions[id] = [revision]
            return record
        }
    }

    func updatePage(id: String, _ patch: PageUpdate) async throws -> PageRecord {
        let handler = state.withLock { state -> PageUpdateHandler? in
            state.calls.append(.updatePage(id: id, patch: patch))
            return state.updateHandler
        }
        if let handler {
            return try await handler(id, patch)
        }
        return try state.withLock { state in
            guard let index = state.pages.firstIndex(where: { $0.item.id == id }) else {
                throw Self.notFound()
            }
            let current = state.pages[index]
            if let expected = patch.expectedVersion, expected != current.item.version {
                throw TapsClientError.server(
                    status: 409,
                    code: "version_conflict",
                    message: "The page is at version \(current.item.version), not \(expected)."
                )
            }
            let date = state.nextDate()
            let item = PageListItem(
                id: current.item.id,
                botId: current.item.botId,
                chatId: current.item.chatId,
                title: patch.title ?? current.item.title,
                summary: patch.summary ?? current.item.summary,
                contentType: patch.contentType ?? current.item.contentType,
                version: current.item.version + 1,
                createdAt: current.item.createdAt,
                updatedAt: date
            )
            let content = patch.content ?? current.content
            let record = PageRecord(item: item, content: content)
            state.pages[index] = record
            let revision = PageRevision(
                item: PageRevisionListItem(
                    pageId: id,
                    version: item.version,
                    title: item.title,
                    summary: item.summary,
                    contentType: item.contentType,
                    author: .user,
                    createdAt: date
                ),
                content: content
            )
            state.revisions[id, default: []].insert(revision, at: 0)
            return record
        }
    }

    func deletePage(id: String) async throws {
        let handler = state.withLock { state -> PageDeleteHandler? in
            state.calls.append(.deletePage(id: id))
            return state.deleteHandler
        }
        if let handler {
            try await handler(id)
            return
        }
        try state.withLock { state in
            guard let index = state.pages.firstIndex(where: { $0.item.id == id }) else {
                throw Self.notFound()
            }
            state.pages.remove(at: index)
            state.revisions[id] = nil
        }
    }

    func listPageRevisions(
        pageId: String,
        limit: Int?,
        before: Int?
    ) async throws -> [PageRevisionListItem] {
        let handler = state.withLock { state -> PageListRevisionsHandler? in
            state.calls.append(.listPageRevisions(pageId: pageId, limit: limit, before: before))
            return state.listRevisionsHandler
        }
        if let handler {
            return try await handler(pageId, limit, before)
        }
        return try state.withLock { state in
            guard state.pages.contains(where: { $0.item.id == pageId }) else {
                throw Self.notFound()
            }
            var revisions = (state.revisions[pageId] ?? []).sorted {
                $0.item.version > $1.item.version
            }
            if let before {
                revisions = revisions.filter { $0.item.version < before }
            }
            if let limit {
                revisions = Array(revisions.prefix(max(0, limit)))
            }
            return revisions.map(\.item)
        }
    }

    func getPageRevision(pageId: String, version: Int) async throws -> PageRevision {
        let handler = state.withLock { state -> PageGetRevisionHandler? in
            state.calls.append(.getPageRevision(pageId: pageId, version: version))
            return state.getRevisionHandler
        }
        if let handler {
            return try await handler(pageId, version)
        }
        let revision = state.withLock { state -> PageRevision? in
            guard state.pages.contains(where: { $0.item.id == pageId }) else {
                return nil
            }
            return state.revisions[pageId]?.first(where: { $0.item.version == version })
        }
        guard let revision else {
            throw Self.notFound()
        }
        return revision
    }

    private static func defaultList(
        _ pages: [PageRecord],
        botId: String?,
        chatId: String?,
        query: String?,
        limit: Int?
    ) -> [PageListItem] {
        var matched = pages.filter { record in
            if let botId, record.item.botId != botId {
                return false
            }
            if let chatId, record.item.chatId != chatId {
                return false
            }
            if let query {
                let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !needle.isEmpty {
                    let matchesTitle = record.item.title.lowercased().contains(needle)
                    let matchesSummary = record.item.summary.lowercased().contains(needle)
                    let matchesContent = record.content.lowercased().contains(needle)
                    if !matchesTitle && !matchesSummary && !matchesContent {
                        return false
                    }
                }
            }
            return true
        }
        matched.sort { lhs, rhs in
            if lhs.item.updatedAt != rhs.item.updatedAt {
                return lhs.item.updatedAt > rhs.item.updatedAt
            }
            return lhs.item.id < rhs.item.id
        }
        if let limit {
            matched = Array(matched.prefix(max(0, limit)))
        }
        return matched.map(\.item)
    }

    private static func notFound() -> TapsClientError {
        .server(status: 404, code: "not_found", message: "Not found.")
    }
}

extension FakeTapsService {
    func listPages(
        botId: String? = nil,
        chatId: String? = nil,
        query: String? = nil,
        limit: Int? = nil
    ) async throws -> [PageListItem] {
        try Task.checkCancellation()
        let result = try await pageStore.listPages(
            botId: botId,
            chatId: chatId,
            query: query,
            limit: limit
        )
        try Task.checkCancellation()
        return result
    }

    func getPage(id: String) async throws -> PageRecord {
        try Task.checkCancellation()
        let result = try await pageStore.getPage(id: id)
        try Task.checkCancellation()
        return result
    }

    func createPage(_ page: PageCreate) async throws -> PageRecord {
        try Task.checkCancellation()
        return try await pageStore.createPage(page)
    }

    func updatePage(id: String, _ patch: PageUpdate) async throws -> PageRecord {
        try Task.checkCancellation()
        return try await pageStore.updatePage(id: id, patch)
    }

    func deletePage(id: String) async throws {
        try Task.checkCancellation()
        try await pageStore.deletePage(id: id)
    }

    func listPageRevisions(
        pageId: String,
        limit: Int? = nil,
        before: Int? = nil
    ) async throws -> [PageRevisionListItem] {
        try Task.checkCancellation()
        let result = try await pageStore.listPageRevisions(
            pageId: pageId,
            limit: limit,
            before: before
        )
        try Task.checkCancellation()
        return result
    }

    func getPageRevision(pageId: String, version: Int) async throws -> PageRevision {
        try Task.checkCancellation()
        let result = try await pageStore.getPageRevision(pageId: pageId, version: version)
        try Task.checkCancellation()
        return result
    }
}
