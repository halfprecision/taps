import Foundation
import Observation
import TapsCore

extension DemoService {
    func memoryAvailabilityState() -> DemoMemoryAvailability {
        memoryAvailability
    }

    func setMemoryAvailability(_ value: DemoMemoryAvailability) {
        memoryAvailability = value
    }

    func replaceMemories(_ items: [MemoryItem]) {
        memories = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }

    func unlockMemorySample() -> Bool {
        guard memoryAvailability == .locked else {
            return false
        }
        memoryAvailability = .available
        return true
    }

    private func requireMemoryAvailable() throws {
        switch memoryAvailability {
        case .available:
            return
        case .locked:
            throw serverError(status: 401, code: "memory_locked", message: "Memory is locked.")
        case .serverNeedsUpdate:
            throw serverError(
                status: 404,
                code: "not_found",
                message: "This server needs an update to show memories."
            )
        }
    }

    func memoryList(
        scope: MemoryScope?,
        status: MemoryStatus?,
        confidence: MemoryConfidence?,
        query: String?,
        limit: Int?
    ) async throws -> [MemoryItem] {
        try requireMemoryAvailable()
        try await warmUp()
        try ensureOnline()
        let now = await clock.now()
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let foldedNeedle = (needle?.isEmpty ?? true) ? nil : DemoStories.folded(needle ?? "")
        let filtered = memories.values.filter { item in
            if let scope {
                switch scope {
                case .shared:
                    if !item.isShared {
                        return false
                    }
                case .bot(let id):
                    if item.botId != id && !item.isShared {
                        return false
                    }
                }
            }
            if let status, item.status != status {
                return false
            }
            if let confidence, item.confidence != confidence {
                return false
            }
            if item.status == .active,
               let expiresAt = item.expiresAt,
               expiresAt <= now {
                return false
            }
            if let foldedNeedle {
                let haystack = DemoStories.folded("\(item.title) \(item.body)")
                if !haystack.contains(foldedNeedle) {
                    return false
                }
            }
            return true
        }.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
        if let limit {
            return Array(filtered.prefix(max(0, limit)))
        }
        return filtered
    }

    func memoryGet(id: String) async throws -> MemoryItem {
        try requireMemoryAvailable()
        try await warmUp()
        try ensureOnline()
        guard let item = memories[id] else {
            throw serverError(status: 404, code: "not_found", message: "That memory no longer exists.")
        }
        return item
    }

    func memoryCreate(draft: MemoryDraft, scope: MemoryScope) async throws -> MemoryItem {
        try requireMemoryAvailable()
        try ensureOnline()
        let now = await clock.now()
        if let problem = draft.validationProblem(now: now) {
            throw serverError(status: 400, code: "invalid_request", message: problem.message)
        }
        let duplicate = memories.values.contains { item in
            item.status == .active
                && item.scope == scope
                && item.path == draft.resolvedPath
                && item.title == draft.resolvedTitle
                && item.body == draft.trimmedBody
        }
        if duplicate {
            throw serverError(
                status: 409,
                code: "duplicate_memory",
                message: "You already have this memory."
            )
        }
        let id = "mem-new-\(nextMemoryID)"
        nextMemoryID += 1
        let item = MemoryItem(
            id: id,
            scope: scope,
            path: draft.resolvedPath,
            title: draft.resolvedTitle,
            body: draft.trimmedBody,
            status: .active,
            confidence: .confirmed,
            provenance: DemoMemoryProvenance(),
            expiresAt: draft.expiryValue(),
            createdAt: now,
            updatedAt: now
        )
        memories[id] = item
        return item
    }

    func memoryUpdate(id: String, draft: MemoryDraft) async throws -> MemoryItem {
        try requireMemoryAvailable()
        try ensureOnline()
        let now = await clock.now()
        guard let existing = memories[id] else {
            throw serverError(status: 404, code: "not_found", message: "That memory no longer exists.")
        }
        guard existing.status == .active else {
            throw serverError(status: 409, code: "invalid_state", message: "Archived.")
        }
        if let problem = draft.validationProblem(now: now) {
            if problem == .unchanged {
                return existing
            }
            throw serverError(status: 400, code: "invalid_request", message: problem.message)
        }
        if !draft.makesEditChange(current: existing) {
            return existing
        }
        let newPath = draft.resolvedPath
        let newTitle = draft.resolvedTitle
        let newBody = draft.trimmedBody
        let contentChanged = newPath != existing.path
            || newTitle != existing.title
            || newBody != existing.body
        let confidence: MemoryConfidence
        if existing.confidence == .inferred && contentChanged {
            confidence = .confirmed
        } else {
            confidence = existing.confidence
        }
        let updated = MemoryItem(
            id: existing.id,
            scope: existing.scope,
            path: newPath,
            title: newTitle,
            body: newBody,
            status: .active,
            confidence: confidence,
            provenance: existing.provenance,
            expiresAt: draft.expiryValue(),
            archivedAt: nil,
            archiveReason: nil,
            supersededBy: nil,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        memories[id] = updated
        return updated
    }

    func memoryConfirm(id: String) async throws -> MemoryItem {
        try requireMemoryAvailable()
        try ensureOnline()
        let now = await clock.now()
        guard let existing = memories[id] else {
            throw serverError(status: 404, code: "not_found", message: "That memory no longer exists.")
        }
        guard existing.status == .active else {
            throw serverError(status: 409, code: "invalid_state", message: "Archived.")
        }
        let updated = MemoryItem(
            id: existing.id,
            scope: existing.scope,
            path: existing.path,
            title: existing.title,
            body: existing.body,
            status: .active,
            confidence: .confirmed,
            provenance: existing.provenance,
            expiresAt: existing.expiresAt,
            archivedAt: existing.archivedAt,
            archiveReason: existing.archiveReason,
            supersededBy: existing.supersededBy,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        memories[id] = updated
        return updated
    }

    func memoryArchive(id: String) async throws -> MemoryItem {
        try requireMemoryAvailable()
        try ensureOnline()
        let now = await clock.now()
        guard let existing = memories[id] else {
            throw serverError(status: 404, code: "not_found", message: "That memory no longer exists.")
        }
        guard existing.status == .active else {
            throw serverError(status: 409, code: "invalid_state", message: "Archived.")
        }
        let updated = existing.archived(at: now, reason: .manual)
        memories[id] = updated
        return updated
    }

    func memoryRestore(id: String) async throws -> MemoryItem {
        try requireMemoryAvailable()
        try ensureOnline()
        let now = await clock.now()
        guard let existing = memories[id] else {
            throw serverError(status: 404, code: "not_found", message: "That memory no longer exists.")
        }
        guard existing.status == .archived else {
            throw serverError(status: 409, code: "invalid_state", message: "This memory is already active.")
        }
        let updated = existing.restored(at: now)
        memories[id] = updated
        return updated
    }

    func memoryDelete(id: String) async throws {
        try requireMemoryAvailable()
        try ensureOnline()
        guard memories[id] != nil else {
            throw serverError(status: 404, code: "not_found", message: "That memory no longer exists.")
        }
        memories.removeValue(forKey: id)
    }

    func currentMemorySettings(botId: String?) -> DemoMemorySettings {
        var settings = memorySettingsGlobal
        settings.scopeKey = botId ?? "global"
        settings.botId = botId
        if let botId, let override = memorySettingsOverrides[botId] {
            if let paused = override.learningPaused {
                settings.learningPaused = paused
            }
            if let sensitive = override.allowSensitive {
                settings.allowSensitive = sensitive
            }
            if let provider = override.memoryProvider {
                settings.memoryProvider = provider
            }
            if let model = override.memoryModel {
                settings.memoryModel = model
            }
        }
        return settings
    }

    func updateMemorySettings(
        botId: String?,
        _ patch: DemoMemorySettingsPatch
    ) async throws -> DemoMemorySettings {
        try requireMemoryAvailable()
        try ensureOnline()
        let now = await clock.now()
        if let botId {
            var override = memorySettingsOverrides[botId] ?? DemoMemorySettingsOverride()
            switch patch.learningPaused {
            case .keep:
                break
            case .set(let value):
                override.learningPaused = value
            case .clear:
                override.learningPaused = nil
            }
            switch patch.allowSensitive {
            case .keep:
                break
            case .set(let value):
                override.allowSensitive = value
            case .clear:
                override.allowSensitive = nil
            }
            switch patch.model {
            case .keep:
                break
            case .set(let provider, let model):
                override.memoryProvider = provider
                override.memoryModel = model
            case .clear:
                override.memoryProvider = nil
                override.memoryModel = nil
            }
            memorySettingsOverrides[botId] = override
            return currentMemorySettings(botId: botId)
        }
        switch patch.learningPaused {
        case .keep:
            break
        case .set(let value):
            memorySettingsGlobal.learningPaused = value
        case .clear:
            memorySettingsGlobal.learningPaused = false
        }
        switch patch.allowSensitive {
        case .keep:
            break
        case .set(let value):
            memorySettingsGlobal.allowSensitive = value
        case .clear:
            memorySettingsGlobal.allowSensitive = false
        }
        switch patch.model {
        case .keep:
            break
        case .set(let provider, let model):
            memorySettingsGlobal.memoryProvider = provider
            memorySettingsGlobal.memoryModel = model
        case .clear:
            memorySettingsGlobal.memoryProvider = nil
            memorySettingsGlobal.memoryModel = nil
        }
        memorySettingsGlobal.updatedAt = now
        return currentMemorySettings(botId: nil)
    }

    func memoryExportData() async throws -> Data {
        try requireMemoryAvailable()
        try ensureOnline()
        let items = memories.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
        let object: [String: Any] = [
            "version": 2,
            "memories": items.map { item in
                var entry: [String: Any] = [
                    "id": item.id,
                    "scope": item.scope.key,
                    "path": item.path,
                    "title": item.title,
                    "body": item.body,
                    "status": item.status.rawValue,
                    "confidence": item.confidence.rawValue,
                    "origin": item.provenance.origin.rawValue,
                    "createdAt": DemoWire.dateString(item.createdAt),
                    "updatedAt": DemoWire.dateString(item.updatedAt),
                ]
                if let chatId = item.provenance.sourceChatId {
                    entry["sourceChatId"] = chatId
                }
                if let messageId = item.provenance.sourceMessageId {
                    entry["sourceMessageId"] = messageId
                }
                if let quote = item.provenance.sourceQuote {
                    entry["sourceQuote"] = quote
                }
                if let expiresAt = item.expiresAt {
                    entry["expiresAt"] = MemoryExpiry.dateString(from: expiresAt)
                }
                if let archivedAt = item.archivedAt {
                    entry["archivedAt"] = DemoWire.dateString(archivedAt)
                }
                if let reason = item.archiveReason {
                    entry["archiveReason"] = reason.rawValue
                }
                return entry
            },
        ]
        guard JSONSerialization.isValidJSONObject(object) else {
            throw serverError(status: 500, code: "server_error", message: "Could not export memories.")
        }
        do {
            return try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys]
            )
        } catch {
            throw serverError(status: 500, code: "server_error", message: "Could not export memories.")
        }
    }

    func memorySearch(
        query: String,
        limit: Int?,
        now: Date
    ) -> [MemoryItem] {
        guard memoryAvailability == .available else {
            return []
        }
        let folded = DemoStories.folded(query)
        let matched = memories.values.filter { item in
            guard item.status == .active else {
                return false
            }
            if let expiresAt = item.expiresAt, expiresAt <= now {
                return false
            }
            return DemoStories.folded("\(item.title) \(item.body)").contains(folded)
        }.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
        if let limit {
            return Array(matched.prefix(max(0, limit)))
        }
        return matched
    }

    func memorySearchCurrent(query: String, limit: Int?) async -> [MemoryItem] {
        let now = await clock.now()
        return memorySearch(query: query, limit: limit, now: now)
    }
}

@MainActor
@Observable
final class DemoMemoryStore: MemoryOperations {
    private(set) var toCheck: [MemoryItem] = []
    private(set) var confirmed: [MemoryItem] = []
    private(set) var archived: [MemoryItem] = []
    private(set) var remoteSearchResults: [MemoryItem] = []
    private(set) var settings: DemoMemorySettings?
    var searchQuery: String = ""
    private(set) var isLoading: Bool = false
    private(set) var hasLoaded: Bool = false
    private(set) var isLoadingArchive: Bool = false
    private(set) var hasLoadedArchive: Bool = false
    private(set) var archiveProblem: String?
    private(set) var isLoadingDetail: Bool = false
    private(set) var detailProblem: String?
    private(set) var isSearchingRemote: Bool = false
    private(set) var isWorking: Bool = false
    private(set) var isSavingSettings: Bool = false
    private(set) var isExporting: Bool = false
    private(set) var loadProblem: DemoMemoryLoadProblem?
    private(set) var inlineProblem: String?
    private(set) var settingsProblem: String?
    private(set) var formProblem: String?
    private(set) var undoBanner: DemoMemoryUndoBanner?
    private(set) var fetchedDetail: MemoryItem?
    var activeForm: MemoryDraft?

    @ObservationIgnored private let service: DemoService
    @ObservationIgnored private let botId: String
    @ObservationIgnored private let searchDebounce: Duration
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let undoDuration: TimeInterval
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var detailGeneration = 0
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var remoteSearchTask: Task<Void, Never>?
    @ObservationIgnored private var undoExpiryTask: Task<Void, Never>?
    @ObservationIgnored private var undoFocused = false
    @ObservationIgnored private var undoRemaining: TimeInterval = 0
    @ObservationIgnored private var undoDeadline: Date?

    private static let listLimit = 200

    init(
        service: DemoService,
        botId: String = DemoSeed.botID,
        searchDebounce: Duration = .milliseconds(250),
        pause: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        undoDuration: TimeInterval = GeometryTokens.undoDuration,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.service = service
        self.botId = botId
        self.searchDebounce = searchDebounce
        self.pause = pause
        self.sleep = sleep
        self.undoDuration = undoDuration
        self.now = now
    }

    var hasUnsavedChanges: Bool {
        activeForm?.hasChanges ?? false
    }

    var isLearningOn: Bool {
        !(settings?.learningPaused ?? false)
    }

    var allowSensitive: Bool {
        settings?.allowSensitive ?? false
    }

    var filteredToCheck: [MemoryItem] {
        guard !isMemoryBlocked else {
            return []
        }
        guard let needle = searchNeedle else {
            return toCheck
        }
        let local = toCheck.filter { matches($0, needle: needle) }
        let remote = remoteSearchResults.filter {
            $0.status == .active && $0.confidence == .inferred
        }
        return Self.mergeActive(local, remote)
    }

    var filteredGroups: [DemoMemorySection] {
        guard !isMemoryBlocked else {
            return []
        }
        let matching: [MemoryItem]
        if let needle = searchNeedle {
            let local = confirmed.filter { matches($0, needle: needle) }
            let remote = remoteSearchResults.filter {
                $0.status == .active && $0.confidence == .confirmed
            }
            matching = Self.mergeActive(local, remote)
        } else {
            matching = confirmed
        }
        var sections: [DemoMemorySection] = []
        for group in DemoMemoryGroup.allCases {
            let items = matching.filter { $0.group == group }
            if !items.isEmpty {
                sections.append(DemoMemorySection(group: group, items: items))
            }
        }
        return sections
    }

    var hasSearchQuery: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasNoSearchResults: Bool {
        hasSearchQuery && !isSearchingRemote && filteredToCheck.isEmpty && filteredGroups.isEmpty
    }

    var isEmpty: Bool {
        hasLoaded && !isMemoryBlocked && toCheck.isEmpty && confirmed.isEmpty
    }

    var showsLimitNotice: Bool {
        toCheck.count >= Self.listLimit || confirmed.count >= Self.listLimit
    }

    var needsSampleAccess: Bool {
        loadProblem == .locked
    }

    var canUndo: Bool {
        undoBanner != nil
    }

    private var isMemoryBlocked: Bool {
        loadProblem == .locked || loadProblem == .serverNeedsUpdate
    }

    func updateSearchQuery(_ newQuery: String) {
        searchQuery = newQuery
        remoteSearchTask?.cancel()
        remoteSearchTask = nil
        searchGeneration += 1
        let generation = searchGeneration
        guard let needle = searchNeedle, !isMemoryBlocked, showsLimitNotice else {
            remoteSearchResults = []
            isSearchingRemote = false
            return
        }
        isSearchingRemote = true
        let pause = self.pause
        let debounce = self.searchDebounce
        let service = self.service
        remoteSearchTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await pause(debounce)
            } catch {
                return
            }
            guard !Task.isCancelled, self.searchGeneration == generation else {
                return
            }
            let fetched = await service.memorySearchCurrent(query: needle, limit: Self.listLimit)
            guard !Task.isCancelled, self.searchGeneration == generation else {
                return
            }
            self.remoteSearchResults = fetched
            self.isSearchingRemote = false
        }
    }

    func memory(id: String) -> MemoryItem? {
        guard !isMemoryBlocked else {
            return nil
        }
        if let record = toCheck.first(where: { $0.id == id }) {
            return record
        }
        if let record = confirmed.first(where: { $0.id == id }) {
            return record
        }
        if let record = remoteSearchResults.first(where: { $0.id == id }) {
            return record
        }
        if let record = archived.first(where: { $0.id == id }) {
            return record
        }
        if let fetchedDetail, fetchedDetail.id == id {
            return fetchedDetail
        }
        return nil
    }

    func orderedVisibleIds() -> [String] {
        filteredToCheck.map(\.id) + filteredGroups.flatMap { $0.items.map(\.id) }
    }

    func load() async {
        await performLoad()
    }

    func refresh() async {
        await performLoad()
    }

    func loadSettings() async {
        let availability = await service.memoryAvailabilityState()
        if availability == .locked {
            enterLockedState()
            return
        }
        if availability == .serverNeedsUpdate {
            enterNeedsUpdateState()
            return
        }
        let fetched = await service.currentMemorySettings(botId: botId)
        guard !Task.isCancelled else {
            return
        }
        settings = fetched
        settingsProblem = nil
        if loadProblem == .locked {
            loadProblem = nil
        }
    }

    func loadArchive() async {
        let availability = await service.memoryAvailabilityState()
        if availability == .locked {
            enterLockedState()
            return
        }
        if availability == .serverNeedsUpdate {
            enterNeedsUpdateState()
            return
        }
        isLoadingArchive = true
        archiveProblem = nil
        defer {
            isLoadingArchive = false
        }
        do {
            let fetched = try await service.memoryList(
                scope: .bot(botId),
                status: .archived,
                confidence: nil,
                query: nil,
                limit: Self.listLimit
            )
            guard !Task.isCancelled else {
                return
            }
            archived = Self.sortArchived(fetched.filter(\.isVisibleInArchive))
            hasLoadedArchive = true
            archiveProblem = nil
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            if handlePolicyFailure(error) {
                return
            }
            if Self.isNotFound(error) {
                enterNeedsUpdateState()
                return
            }
            let message = Self.problemText(for: error)
            archiveProblem = message
            inlineProblem = message
        }
    }

    @discardableResult
    func loadMemory(id: String) async -> MemoryItem? {
        let availability = await service.memoryAvailabilityState()
        if availability == .locked {
            detailProblem = DemoMemoryLoadProblem.locked.title
            return nil
        }
        if availability == .serverNeedsUpdate {
            detailProblem = DemoMemoryLoadProblem.serverNeedsUpdate.title
            return nil
        }
        if let existing = memory(id: id) {
            detailProblem = nil
            isLoadingDetail = false
            return existing
        }
        detailGeneration += 1
        let generation = detailGeneration
        detailProblem = nil
        isLoadingDetail = true
        defer {
            if generation == detailGeneration {
                isLoadingDetail = false
            }
        }
        do {
            let record = try await service.memoryGet(id: id)
            guard !Task.isCancelled, generation == detailGeneration else {
                return nil
            }
            fetchedDetail = record
            detailProblem = nil
            return record
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled || generation != detailGeneration {
                return nil
            }
            if handlePolicyFailure(error) {
                detailProblem = loadProblem?.title
                return nil
            }
            if Self.isStale(error) {
                detailProblem = MemoryCopy.staleMessage
                await performLoad()
                inlineProblem = MemoryCopy.staleMessage
            } else {
                let message = Self.problemText(for: error)
                detailProblem = message
                inlineProblem = message
            }
            return nil
        }
    }

    func confirm(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        guard let original = activeRecord(id: id), original.confidence == .inferred else {
            return false
        }
        let oldToCheck = toCheck
        let oldConfirmed = confirmed
        let oldRemote = remoteSearchResults
        let oldDetail = fetchedDetail
        let optimistic = original.withConfidence(.confirmed)
        toCheck.removeAll { $0.id == id }
        confirmed = Self.sortActive(confirmed.filter { $0.id != id } + [optimistic])
        if let remoteIndex = remoteSearchResults.firstIndex(where: { $0.id == id }) {
            remoteSearchResults[remoteIndex] = optimistic
        }
        if fetchedDetail?.id == id {
            fetchedDetail = optimistic
        }
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.memoryConfirm(id: id)
            guard !Task.isCancelled else {
                rollback(toCheck: oldToCheck, confirmed: oldConfirmed, remote: oldRemote, detail: oldDetail)
                return false
            }
            storeActive(updated)
            inlineProblem = nil
            return true
        } catch is CancellationError {
            rollback(toCheck: oldToCheck, confirmed: oldConfirmed, remote: oldRemote, detail: oldDetail)
            return false
        } catch {
            if Task.isCancelled {
                rollback(toCheck: oldToCheck, confirmed: oldConfirmed, remote: oldRemote, detail: oldDetail)
                return false
            }
            rollback(toCheck: oldToCheck, confirmed: oldConfirmed, remote: oldRemote, detail: oldDetail)
            await handleActionFailure(error)
            return false
        }
    }

    func archive(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        guard let record = activeRecord(id: id) else {
            return false
        }
        let oldToCheck = toCheck
        let oldConfirmed = confirmed
        let oldRemote = remoteSearchResults
        let oldArchived = archived
        let oldBanner = undoBanner
        let oldDetail = fetchedDetail
        toCheck.removeAll { $0.id == id }
        confirmed.removeAll { $0.id == id }
        remoteSearchResults.removeAll { $0.id == id }
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.memoryArchive(id: id)
            guard !Task.isCancelled else {
                restoreState(
                    toCheck: oldToCheck,
                    confirmed: oldConfirmed,
                    remote: oldRemote,
                    archived: oldArchived,
                    banner: oldBanner,
                    detail: oldDetail
                )
                return false
            }
            toCheck.removeAll { $0.id == id }
            confirmed.removeAll { $0.id == id }
            remoteSearchResults.removeAll { $0.id == id }
            if updated.isVisibleInArchive {
                archived = Self.sortArchived(archived.filter { $0.id != id } + [updated])
            } else {
                archived.removeAll { $0.id == id }
            }
            if fetchedDetail?.id == id {
                fetchedDetail = updated
            }
            inlineProblem = nil
            presentUndoBanner(for: updated, wasInferred: record.confidence == .inferred)
            return true
        } catch is CancellationError {
            restoreState(
                toCheck: oldToCheck,
                confirmed: oldConfirmed,
                remote: oldRemote,
                archived: oldArchived,
                banner: oldBanner,
                detail: oldDetail
            )
            return false
        } catch {
            if Task.isCancelled {
                restoreState(
                    toCheck: oldToCheck,
                    confirmed: oldConfirmed,
                    remote: oldRemote,
                    archived: oldArchived,
                    banner: oldBanner,
                    detail: oldDetail
                )
                return false
            }
            restoreState(
                toCheck: oldToCheck,
                confirmed: oldConfirmed,
                remote: oldRemote,
                archived: oldArchived,
                banner: oldBanner,
                detail: oldDetail
            )
            await handleActionFailure(error)
            return false
        }
    }

    func undoArchive() async -> Bool {
        guard let banner = undoBanner else {
            return false
        }
        let restored = await restore(id: banner.id)
        if restored {
            clearUndoBanner()
        }
        return restored
    }

    func restore(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        let oldToCheck = toCheck
        let oldConfirmed = confirmed
        let oldArchived = archived
        let oldBanner = undoBanner
        let oldDetail = fetchedDetail
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.memoryRestore(id: id)
            guard !Task.isCancelled else {
                restoreState(
                    toCheck: oldToCheck,
                    confirmed: oldConfirmed,
                    remote: remoteSearchResults,
                    archived: oldArchived,
                    banner: oldBanner,
                    detail: oldDetail
                )
                return false
            }
            archived.removeAll { $0.id == id }
            storeActive(updated)
            if undoBanner?.id == id {
                clearUndoBanner()
            }
            inlineProblem = nil
            return true
        } catch is CancellationError {
            restoreState(
                toCheck: oldToCheck,
                confirmed: oldConfirmed,
                remote: remoteSearchResults,
                archived: oldArchived,
                banner: oldBanner,
                detail: oldDetail
            )
            return false
        } catch {
            if Task.isCancelled {
                restoreState(
                    toCheck: oldToCheck,
                    confirmed: oldConfirmed,
                    remote: remoteSearchResults,
                    archived: oldArchived,
                    banner: oldBanner,
                    detail: oldDetail
                )
                return false
            }
            restoreState(
                toCheck: oldToCheck,
                confirmed: oldConfirmed,
                remote: remoteSearchResults,
                archived: oldArchived,
                banner: oldBanner,
                detail: oldDetail
            )
            await handleActionFailure(error)
            return false
        }
    }

    func dismissUndoBanner() {
        clearUndoBanner()
    }

    func delete(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        let oldToCheck = toCheck
        let oldConfirmed = confirmed
        let oldRemote = remoteSearchResults
        let oldArchived = archived
        let oldBanner = undoBanner
        let oldDetail = fetchedDetail
        toCheck.removeAll { $0.id == id }
        confirmed.removeAll { $0.id == id }
        remoteSearchResults.removeAll { $0.id == id }
        archived.removeAll { $0.id == id }
        if fetchedDetail?.id == id {
            fetchedDetail = nil
        }
        if undoBanner?.id == id {
            clearUndoBanner()
        }
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            try await service.memoryDelete(id: id)
            guard !Task.isCancelled else {
                restoreState(
                    toCheck: oldToCheck,
                    confirmed: oldConfirmed,
                    remote: oldRemote,
                    archived: oldArchived,
                    banner: oldBanner,
                    detail: oldDetail
                )
                return false
            }
            inlineProblem = nil
            return true
        } catch is CancellationError {
            restoreState(
                toCheck: oldToCheck,
                confirmed: oldConfirmed,
                remote: oldRemote,
                archived: oldArchived,
                banner: oldBanner,
                detail: oldDetail
            )
            return false
        } catch {
            if Task.isCancelled {
                restoreState(
                    toCheck: oldToCheck,
                    confirmed: oldConfirmed,
                    remote: oldRemote,
                    archived: oldArchived,
                    banner: oldBanner,
                    detail: oldDetail
                )
                return false
            }
            restoreState(
                toCheck: oldToCheck,
                confirmed: oldConfirmed,
                remote: oldRemote,
                archived: oldArchived,
                banner: oldBanner,
                detail: oldDetail
            )
            await handleActionFailure(error)
            return false
        }
    }

    func beginNewMemory() {
        formProblem = nil
        activeForm = MemoryDraft()
    }

    func beginEdit(_ memory: MemoryItem) {
        formProblem = nil
        activeForm = MemoryDraft(editing: memory)
    }

    func discardForm() {
        activeForm = nil
        formProblem = nil
    }

    func saveForm() async -> MemoryItem? {
        guard let draft = activeForm else {
            return nil
        }
        guard !isWorking else {
            return nil
        }
        if let problem = draft.validationProblem(now: now()) {
            if problem != .unchanged {
                formProblem = problem.message
            }
            return nil
        }
        formProblem = nil
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let saved: MemoryItem
            if let original = draft.original {
                if !draft.makesEditChange(current: original) {
                    activeForm = nil
                    return original
                }
                saved = try await service.memoryUpdate(id: original.id, draft: draft)
            } else {
                saved = try await service.memoryCreate(
                    draft: draft,
                    scope: .bot(botId)
                )
            }
            guard !Task.isCancelled else {
                return nil
            }
            storeActive(saved)
            activeForm = nil
            formProblem = nil
            inlineProblem = nil
            return saved
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled {
                return nil
            }
            if handlePolicyFailure(error) {
                formProblem = loadProblem?.title
                return nil
            }
            if Self.isDuplicate(error) {
                formProblem = "You already have this memory."
                return nil
            }
            if let message = Self.invalidRequestMessage(error) {
                formProblem = message
                return nil
            }
            if draft.isEditing && Self.isStale(error) {
                activeForm = nil
                await performLoad()
                inlineProblem = MemoryCopy.staleMessage
                return nil
            }
            formProblem = Self.problemText(for: error)
            return nil
        }
    }

    func setLearningEnabled(_ enabled: Bool) async {
        guard !isSavingSettings else {
            return
        }
        let previous = settings
        var optimistic = settings ?? DemoMemorySettings.empty(botId: botId)
        optimistic.learningPaused = !enabled
        settings = optimistic
        settingsProblem = nil
        isSavingSettings = true
        defer {
            isSavingSettings = false
        }
        do {
            _ = try await service.updateMemorySettings(
                botId: nil,
                DemoMemorySettingsPatch(learningPaused: .set(!enabled))
            )
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            if enabled {
                var fetched = await service.currentMemorySettings(botId: botId)
                if fetched.learningPaused {
                    _ = try await service.updateMemorySettings(
                        botId: botId,
                        DemoMemorySettingsPatch(learningPaused: .clear)
                    )
                    fetched = await service.currentMemorySettings(botId: botId)
                }
                guard !Task.isCancelled else {
                    settings = previous
                    return
                }
                settings = fetched
            } else {
                settings = optimistic
            }
        } catch is CancellationError {
            settings = previous
        } catch {
            if Task.isCancelled {
                settings = previous
                return
            }
            settings = previous
            if !handlePolicyFailure(error) {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    func setAllowSensitive(_ allowed: Bool) async {
        guard !isSavingSettings else {
            return
        }
        let previous = settings
        var optimistic = settings ?? DemoMemorySettings.empty(botId: botId)
        optimistic.allowSensitive = allowed
        settings = optimistic
        settingsProblem = nil
        isSavingSettings = true
        defer {
            isSavingSettings = false
        }
        do {
            _ = try await service.updateMemorySettings(
                botId: nil,
                DemoMemorySettingsPatch(allowSensitive: .set(allowed))
            )
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            var fetched = await service.currentMemorySettings(botId: botId)
            if fetched.allowSensitive != allowed {
                _ = try await service.updateMemorySettings(
                    botId: botId,
                    DemoMemorySettingsPatch(allowSensitive: .clear)
                )
                fetched = await service.currentMemorySettings(botId: botId)
            }
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            settings = fetched
        } catch is CancellationError {
            settings = previous
        } catch {
            if Task.isCancelled {
                settings = previous
                return
            }
            settings = previous
            if !handlePolicyFailure(error) {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    func setLearningModel(provider: String?, model: String?) async {
        guard !isSavingSettings else {
            return
        }
        let previous = settings
        let targetProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProvider = (targetProvider?.isEmpty ?? true) ? nil : targetProvider
        let normalizedModel = (targetModel?.isEmpty ?? true) ? nil : targetModel
        var optimistic = settings ?? DemoMemorySettings.empty(botId: botId)
        optimistic.memoryProvider = normalizedProvider
        optimistic.memoryModel = normalizedModel
        settings = optimistic
        settingsProblem = nil
        isSavingSettings = true
        defer {
            isSavingSettings = false
        }
        do {
            let change: DemoMemorySettingsPatch.ModelChange
            if let normalizedProvider, let normalizedModel {
                change = .set(provider: normalizedProvider, model: normalizedModel)
            } else {
                change = .clear
            }
            _ = try await service.updateMemorySettings(
                botId: nil,
                DemoMemorySettingsPatch(model: change)
            )
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            var fetched = await service.currentMemorySettings(botId: botId)
            if fetched.memoryProvider != normalizedProvider
                || fetched.memoryModel != normalizedModel {
                _ = try await service.updateMemorySettings(
                    botId: botId,
                    DemoMemorySettingsPatch(model: .clear)
                )
                fetched = await service.currentMemorySettings(botId: botId)
            }
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            settings = fetched
        } catch is CancellationError {
            settings = previous
        } catch {
            if Task.isCancelled {
                settings = previous
                return
            }
            settings = previous
            if !handlePolicyFailure(error) {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    func exportFile() async -> ExportedFile? {
        guard !isExporting else {
            return nil
        }
        isExporting = true
        settingsProblem = nil
        defer {
            isExporting = false
        }
        do {
            let data = try await service.memoryExportData()
            guard !Task.isCancelled else {
                return nil
            }
            return ExportedFile(
                filename: ExportFilename.sanitized(title: "taps-memories", extension: "json"),
                data: data,
                contentTypeIdentifier: "public.json"
            )
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled {
                return nil
            }
            if handlePolicyFailure(error) {
                return nil
            }
            settingsProblem = Self.problemText(for: error)
            return nil
        }
    }

    func setUndoFocused(_ focused: Bool) {
        guard focused != undoFocused else {
            return
        }
        if focused {
            if undoBanner != nil, let deadline = undoDeadline {
                undoRemaining = max(0, deadline.timeIntervalSince(now()))
            }
            undoExpiryTask?.cancel()
            undoExpiryTask = nil
            undoDeadline = nil
            undoFocused = true
        } else {
            undoFocused = false
            guard undoBanner != nil else {
                return
            }
            if undoRemaining > 0 {
                scheduleUndoExpiry(nonce: undoBanner?.nonce, after: undoRemaining)
            }
        }
    }

    func useSampleAccess() async {
        let unlocked = await service.unlockMemorySample()
        if unlocked {
            await load()
        } else {
            await load()
        }
    }

    private func performLoad() async {
        loadGeneration += 1
        let generation = loadGeneration
        let availability = await service.memoryAvailabilityState()
        if availability == .locked {
            enterLockedState()
            return
        }
        if availability == .serverNeedsUpdate {
            enterNeedsUpdateState()
            return
        }
        isLoading = true
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        do {
            let inferred = try await service.memoryList(
                scope: .bot(botId),
                status: .active,
                confidence: .inferred,
                query: nil,
                limit: Self.listLimit
            )
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            let fetchedConfirmed = try await service.memoryList(
                scope: .bot(botId),
                status: .active,
                confidence: .confirmed,
                query: nil,
                limit: Self.listLimit
            )
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            let fetchedSettings = await service.currentMemorySettings(botId: botId)
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            toCheck = Self.sortActive(inferred)
            confirmed = Self.sortActive(fetchedConfirmed)
            settings = fetchedSettings
            hasLoaded = true
            loadProblem = nil
            inlineProblem = nil
            settingsProblem = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            await handleLoadFailure(error)
        }
    }

    private func handleLoadFailure(_ error: any Error) async {
        if handlePolicyFailure(error) {
            return
        }
        if Self.isNotFound(error) {
            enterNeedsUpdateState()
            return
        }
        loadProblem = .connection(ConnectionProblem(error))
    }

    private func handleActionFailure(_ error: any Error) async {
        if handlePolicyFailure(error) {
            return
        }
        if Self.isStale(error) {
            await performLoad()
            inlineProblem = MemoryCopy.staleMessage
            return
        }
        inlineProblem = Self.problemText(for: error)
    }

    private func handlePolicyFailure(_ error: any Error) -> Bool {
        guard let taps = error as? TapsClientError,
              case .server(
                  status: let status,
                  code: let code,
                  message: let message
              ) = taps else {
            return false
        }
        if status == 401 {
            enterLockedState()
            return true
        }
        if status == 404 && code == "not_found",
           let message,
           message.contains("needs an update") {
            enterNeedsUpdateState()
            return true
        }
        return false
    }

    private func enterLockedState() {
        cancelRemoteSearch()
        remoteSearchResults = []
        toCheck = []
        confirmed = []
        archived = []
        settings = nil
        fetchedDetail = nil
        activeForm = nil
        inlineProblem = nil
        settingsProblem = nil
        formProblem = nil
        archiveProblem = nil
        clearUndoBanner()
        hasLoaded = false
        hasLoadedArchive = false
        loadProblem = .locked
    }

    private func enterNeedsUpdateState() {
        cancelRemoteSearch()
        remoteSearchResults = []
        toCheck = []
        confirmed = []
        archived = []
        settings = nil
        fetchedDetail = nil
        activeForm = nil
        inlineProblem = nil
        settingsProblem = nil
        formProblem = nil
        clearUndoBanner()
        hasLoaded = false
        hasLoadedArchive = false
        loadProblem = .serverNeedsUpdate
    }

    private func cancelRemoteSearch() {
        remoteSearchTask?.cancel()
        remoteSearchTask = nil
        searchGeneration += 1
        isSearchingRemote = false
    }

    private func activeRecord(id: String) -> MemoryItem? {
        guard let record = memory(id: id), record.status == .active else {
            return nil
        }
        return record
    }

    private func storeActive(_ record: MemoryItem) {
        toCheck.removeAll { $0.id == record.id }
        confirmed.removeAll { $0.id == record.id }
        archived.removeAll { $0.id == record.id }
        if record.status == .archived {
            remoteSearchResults.removeAll { $0.id == record.id }
            if record.isVisibleInArchive {
                archived = Self.sortArchived(archived + [record])
            }
        } else {
            if let remoteIndex = remoteSearchResults.firstIndex(where: { $0.id == record.id }) {
                remoteSearchResults[remoteIndex] = record
            }
            switch record.confidence {
            case .inferred:
                toCheck = Self.sortActive(toCheck + [record])
            case .confirmed:
                confirmed = Self.sortActive(confirmed + [record])
            }
        }
        if fetchedDetail?.id == record.id {
            fetchedDetail = record
        }
    }

    private func rollback(
        toCheck: [MemoryItem],
        confirmed: [MemoryItem],
        remote: [MemoryItem],
        detail: MemoryItem?
    ) {
        self.toCheck = toCheck
        self.confirmed = confirmed
        self.remoteSearchResults = remote
        self.fetchedDetail = detail
    }

    private func restoreState(
        toCheck: [MemoryItem],
        confirmed: [MemoryItem],
        remote: [MemoryItem],
        archived: [MemoryItem],
        banner: DemoMemoryUndoBanner?,
        detail: MemoryItem?
    ) {
        self.toCheck = toCheck
        self.confirmed = confirmed
        self.remoteSearchResults = remote
        self.archived = archived
        self.fetchedDetail = detail
        if undoBanner != banner {
            undoBanner = banner
            if banner == nil {
                clearUndoBanner()
            }
        }
    }

    private func presentUndoBanner(for record: MemoryItem, wasInferred: Bool) {
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        let created = now()
        let banner = DemoMemoryUndoBanner(
            id: record.id,
            title: record.title,
            nonce: UUID(),
            wasInferred: wasInferred,
            createdAt: created,
            expiresAt: created.addingTimeInterval(undoDuration)
        )
        undoBanner = banner
        undoFocused = false
        undoDeadline = created.addingTimeInterval(undoDuration)
        undoRemaining = undoDuration
        scheduleUndoExpiry(nonce: banner.nonce, after: undoDuration)
    }

    private func clearUndoBanner() {
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        undoBanner = nil
        undoDeadline = nil
        undoRemaining = 0
    }

    private func scheduleUndoExpiry(nonce: UUID?, after duration: TimeInterval) {
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        guard let nonce, duration > 0 else {
            return
        }
        if undoFocused {
            undoRemaining = duration
            undoDeadline = nil
            return
        }
        undoRemaining = duration
        undoDeadline = now().addingTimeInterval(duration)
        let sleep = self.sleep
        undoExpiryTask = Task { [weak self] in
            do {
                try await sleep(.seconds(duration))
            } catch {
                return
            }
            guard !Task.isCancelled else {
                return
            }
            self?.undoTimerFired(nonce: nonce)
        }
    }

    private func undoTimerFired(nonce: UUID) {
        guard let banner = undoBanner,
              banner.nonce == nonce,
              !undoFocused else {
            return
        }
        clearUndoBanner()
    }

    private static func mergeActive(
        _ local: [MemoryItem],
        _ remote: [MemoryItem]
    ) -> [MemoryItem] {
        var byID: [String: MemoryItem] = [:]
        for record in remote {
            byID[record.id] = record
        }
        for record in local {
            byID[record.id] = record
        }
        return sortActive(Array(byID.values))
    }

    private var searchNeedle: String? {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func matches(_ record: MemoryItem, needle: String) -> Bool {
        let folded = DemoStories.folded(needle)
        return DemoStories.folded(record.title).contains(folded)
            || DemoStories.folded(record.body).contains(folded)
    }

    private static func sortActive(_ records: [MemoryItem]) -> [MemoryItem] {
        records.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    private static func sortArchived(_ records: [MemoryItem]) -> [MemoryItem] {
        records.sorted { lhs, rhs in
            let left = lhs.archivedAt ?? lhs.updatedAt
            let right = rhs.archivedAt ?? rhs.updatedAt
            if left != right {
                return left > right
            }
            return lhs.id < rhs.id
        }
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        guard let taps = error as? TapsClientError,
              case .server(status: 404, code: _, message: _) = taps else {
            return false
        }
        return true
    }

    private static func isStale(_ error: any Error) -> Bool {
        guard let taps = error as? TapsClientError,
              case .server(status: let status, code: let code, message: _) = taps else {
            return false
        }
        if status == 404 {
            return true
        }
        return status == 409 && code == "invalid_state"
    }

    private static func isDuplicate(_ error: any Error) -> Bool {
        guard let taps = error as? TapsClientError,
              case .server(status: 409, code: let code, message: _) = taps else {
            return false
        }
        return code == "duplicate_memory"
    }

    private static func invalidRequestMessage(_ error: any Error) -> String? {
        guard let taps = error as? TapsClientError,
              case .server(status: 400, code: let code, message: let message) = taps,
              code == "invalid_request" || code == nil else {
            return nil
        }
        if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        return "Could not save this memory."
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
