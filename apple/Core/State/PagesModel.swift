import Foundation
import Observation

public struct PageConflict: Equatable, Sendable {
    public let pageId: String
    public let expectedVersion: Int
    public let latest: PageRecord?

    public init(pageId: String, expectedVersion: Int, latest: PageRecord? = nil) {
        self.pageId = pageId
        self.expectedVersion = expectedVersion
        self.latest = latest
    }
}

@MainActor
@Observable
public final class PagesModel {
    public private(set) var items: [PageListItem] = []
    public private(set) var query = ""
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    public private(set) var problem: ConnectionProblem?
    public private(set) var detail: PageRecord?
    public private(set) var isLoadingDetail = false
    public private(set) var detailProblem: ConnectionProblem?
    public private(set) var isWorking = false
    public private(set) var actionProblem: String?
    public private(set) var conflict: PageConflict?
    public private(set) var revisions: [PageRevisionListItem] = []
    public private(set) var hasMoreRevisions = false
    public private(set) var isLoadingRevisions = false
    public private(set) var revisionsProblem: String?

    @ObservationIgnored private let botId: String
    @ObservationIgnored private let service: any TapsService
    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var detailGeneration = 0
    @ObservationIgnored private var detailId: String?
    @ObservationIgnored private var revisionsGeneration = 0
    @ObservationIgnored private var revisionsPageId: String?

    private static let listLimit = 200
    private static let revisionPageSize = 50

    public init(botId: String, service: any TapsService) {
        self.botId = botId
        self.service = service
    }

    public var documents: [PageDocument] {
        items.map { PageDocument(item: $0) }
    }

    public func document(id: String) -> PageDocument? {
        if let detail, detail.id == id {
            return PageDocument(record: detail)
        }
        if let item = items.first(where: { $0.id == id }) {
            return PageDocument(item: item)
        }
        return nil
    }

    public func load() async {
        listGeneration += 1
        let generation = listGeneration
        let text = query.isEmpty ? nil : query
        isLoading = true
        do {
            let fetched = try await service.listPages(
                botId: botId,
                chatId: nil,
                query: text,
                limit: Self.listLimit
            )
            guard generation == listGeneration else {
                return
            }
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            items = fetched
            problem = nil
            hasLoaded = true
            isLoading = false
        } catch is CancellationError {
            guard generation == listGeneration else {
                return
            }
            isLoading = false
        } catch {
            guard generation == listGeneration else {
                return
            }
            if Task.isCancelled {
                isLoading = false
                return
            }
            problem = ConnectionProblem(error)
            isLoading = false
        }
    }

    public func search(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != query else {
            return
        }
        query = trimmed
        await load()
    }

    public func loadDetail(id: String) async {
        detailGeneration += 1
        let generation = detailGeneration
        detailId = id
        if detail?.id != id {
            detail = nil
        }
        detailProblem = nil
        isLoadingDetail = true
        do {
            let record = try await service.getPage(id: id)
            guard generation == detailGeneration else {
                return
            }
            guard !Task.isCancelled else {
                isLoadingDetail = false
                return
            }
            putRecord(record)
        } catch is CancellationError {
            guard generation == detailGeneration else {
                return
            }
            isLoadingDetail = false
        } catch {
            guard generation == detailGeneration else {
                return
            }
            if Task.isCancelled {
                isLoadingDetail = false
                return
            }
            if Self.isNotFound(error) {
                removePage(id: id)
                isLoadingDetail = false
            } else {
                detailProblem = ConnectionProblem(error)
                isLoadingDetail = false
            }
        }
    }

    public func create(
        title: String,
        content: String,
        summary: String? = nil,
        contentType: PageContentType? = nil,
        chatId: String? = nil
    ) async -> PageRecord? {
        guard !isWorking else {
            return nil
        }
        conflict = nil
        actionProblem = nil
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            actionProblem = "Give the page a title."
            return nil
        }
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let record = try await service.createPage(PageCreate(
                botId: botId,
                title: trimmedTitle,
                content: content,
                chatId: chatId,
                summary: summary,
                contentType: contentType
            ))
            if query.isEmpty {
                items.insert(record.item, at: 0)
            }
            await load()
            return record
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            actionProblem = Self.problemText(for: error)
            return nil
        }
    }

    public func update(
        id: String,
        _ patch: PageUpdate,
        expectedVersion: Int
    ) async -> PageRecord? {
        guard !isWorking else {
            return nil
        }
        conflict = nil
        actionProblem = nil
        guard !patch.isEmpty else {
            actionProblem = "There is nothing to change."
            return nil
        }
        if let title = patch.title,
           title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actionProblem = "Give the page a title."
            return nil
        }
        var outgoing = patch
        outgoing.expectedVersion = expectedVersion
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let record = try await service.updatePage(id: id, outgoing)
            putRecord(record)
            await load()
            return record
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            if let taps = error as? TapsClientError {
                if case .server(status: 409, code: let code, message: let message) = taps,
                   code == "version_conflict" {
                    await resolveConflict(id: id, expectedVersion: expectedVersion, message: message)
                    return nil
                }
                if case .server(status: 404, code: _, message: _) = taps {
                    removePage(id: id)
                    actionProblem = "That page no longer exists."
                    return nil
                }
            }
            actionProblem = Self.problemText(for: error)
            return nil
        }
    }

    public func delete(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        conflict = nil
        actionProblem = nil
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            try await service.deletePage(id: id)
            removePage(id: id)
            await load()
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                return false
            }
            if Self.isNotFound(error) {
                removePage(id: id)
                actionProblem = "That page no longer exists."
                return false
            }
            actionProblem = Self.problemText(for: error)
            return false
        }
    }

    public func clearActionProblem() {
        actionProblem = nil
        conflict = nil
    }

    public func loadRevisions(pageId: String) async {
        revisionsGeneration += 1
        let generation = revisionsGeneration
        if revisionsPageId != pageId {
            revisions = []
            hasMoreRevisions = false
        }
        revisionsPageId = pageId
        revisionsProblem = nil
        isLoadingRevisions = true
        do {
            let fetched = try await service.listPageRevisions(
                pageId: pageId,
                limit: Self.revisionPageSize,
                before: nil
            )
            guard generation == revisionsGeneration else {
                return
            }
            guard !Task.isCancelled else {
                isLoadingRevisions = false
                return
            }
            revisions = fetched
            hasMoreRevisions = fetched.count == Self.revisionPageSize
            revisionsProblem = nil
            isLoadingRevisions = false
        } catch is CancellationError {
            guard generation == revisionsGeneration else {
                return
            }
            isLoadingRevisions = false
        } catch {
            guard generation == revisionsGeneration else {
                return
            }
            if Task.isCancelled {
                isLoadingRevisions = false
                return
            }
            if Self.isNotFound(error) {
                revisionsProblem = "That page no longer exists."
            } else {
                revisionsProblem = Self.problemText(for: error)
            }
            isLoadingRevisions = false
        }
    }

    public func loadOlderRevisions() async {
        guard let pageId = revisionsPageId,
              let last = revisions.last,
              hasMoreRevisions,
              !isLoadingRevisions else {
            return
        }
        let lowest = revisions.map(\.version).min() ?? last.version
        revisionsGeneration += 1
        let generation = revisionsGeneration
        revisionsProblem = nil
        isLoadingRevisions = true
        do {
            let fetched = try await service.listPageRevisions(
                pageId: pageId,
                limit: Self.revisionPageSize,
                before: lowest
            )
            guard generation == revisionsGeneration else {
                return
            }
            guard !Task.isCancelled else {
                isLoadingRevisions = false
                return
            }
            revisions.append(contentsOf: fetched)
            hasMoreRevisions = fetched.count == Self.revisionPageSize
            revisionsProblem = nil
            isLoadingRevisions = false
        } catch is CancellationError {
            guard generation == revisionsGeneration else {
                return
            }
            isLoadingRevisions = false
        } catch {
            guard generation == revisionsGeneration else {
                return
            }
            if Task.isCancelled {
                isLoadingRevisions = false
                return
            }
            if Self.isNotFound(error) {
                revisionsProblem = "That page no longer exists."
            } else {
                revisionsProblem = Self.problemText(for: error)
            }
            isLoadingRevisions = false
        }
    }

    public func revision(pageId: String, version: Int) async -> PageRevision? {
        revisionsProblem = nil
        do {
            return try await service.getPageRevision(pageId: pageId, version: version)
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            if Self.isNotFound(error) {
                revisionsProblem = "That version no longer exists."
            } else {
                revisionsProblem = Self.problemText(for: error)
            }
            return nil
        }
    }

    private func putRecord(_ record: PageRecord) {
        if let index = items.firstIndex(where: { $0.id == record.id }) {
            items[index] = record.item
        }
        guard detailId == record.id else {
            return
        }
        detailGeneration += 1
        detail = record
        isLoadingDetail = false
        detailProblem = nil
    }

    private func removePage(id: String) {
        items.removeAll { $0.id == id }
        if detailId == id {
            detailGeneration += 1
            detail = nil
            detailId = nil
            isLoadingDetail = false
            detailProblem = nil
        }
        if revisionsPageId == id {
            revisionsGeneration += 1
            revisions = []
            revisionsPageId = nil
            hasMoreRevisions = false
            isLoadingRevisions = false
            revisionsProblem = nil
        }
    }

    private func resolveConflict(
        id: String,
        expectedVersion: Int,
        message: String?
    ) async {
        var latest: PageRecord?
        do {
            let record = try await service.getPage(id: id)
            putRecord(record)
            latest = record
        } catch {
            if Self.isNotFound(error) {
                removePage(id: id)
            }
        }
        conflict = PageConflict(
            pageId: id,
            expectedVersion: expectedVersion,
            latest: latest
        )
        if let message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actionProblem = message
        } else {
            actionProblem = "This page changed somewhere else."
        }
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        guard let taps = error as? TapsClientError else {
            return false
        }
        if case .server(status: 404, code: _, message: _) = taps {
            return true
        }
        return false
    }

    private static func problemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError,
           case .server(status: _, code: _, message: let message) = taps,
           let message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        let connection = ConnectionProblem(error)
        return "\(connection.title). \(connection.advice)"
    }
}
