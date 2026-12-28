import Foundation
import Observation

public enum MemoryLoadProblem: Equatable, Sendable {
    case needsAdminToken(wrongToken: Bool)
    case serverNeedsUpdate
    case connection(ConnectionProblem)
}

public struct MemoryUndoBanner: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let nonce: UUID

    public init(id: String, title: String, nonce: UUID = UUID()) {
        self.id = id
        self.title = title
        self.nonce = nonce
    }
}

@MainActor
@Observable
public final class MemoryModel {
    public private(set) var toCheck: [MemoryRecord] = []
    public private(set) var confirmed: [MemoryRecord] = []
    public private(set) var archived: [MemoryRecord] = []
    public private(set) var remoteSearchResults: [MemoryRecord] = []
    public private(set) var settings: MemorySettings?
    public var searchQuery: String = ""
    public private(set) var isLoading: Bool = false
    public private(set) var hasLoaded: Bool = false
    public private(set) var isLoadingArchive: Bool = false
    public private(set) var hasLoadedArchive: Bool = false
    public private(set) var archiveProblem: String?
    public private(set) var isLoadingDetail: Bool = false
    public private(set) var detailProblem: String?
    public private(set) var isSearchingRemote: Bool = false
    public private(set) var isWorking: Bool = false
    public private(set) var isSavingSettings: Bool = false
    public private(set) var isExporting: Bool = false
    public private(set) var loadProblem: MemoryLoadProblem?
    public private(set) var inlineProblem: String?
    public private(set) var settingsProblem: String?
    public private(set) var formProblem: String?
    public var tokenText: String = ""
    public private(set) var undoBanner: MemoryUndoBanner?
    public private(set) var fetchedDetail: MemoryRecord?
    public var activeForm: MemoryFormDraft?

    @ObservationIgnored private let botId: String
    @ObservationIgnored private let address: ServerAddress?
    @ObservationIgnored private let service: any TapsService
    @ObservationIgnored private let tokenStore: any AdminTokenStore
    @ObservationIgnored private let searchDebounce: Duration
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var detailGeneration = 0
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var remoteSearchTask: Task<Void, Never>?
    @ObservationIgnored private var fallbackToken: String?

    private static let listLimit = 200
    private static let staleMessage = "This memory changed. The list is up to date again."

    public init(
        botId: String,
        address: ServerAddress?,
        service: any TapsService,
        tokenStore: any AdminTokenStore,
        searchDebounce: Duration = .milliseconds(250),
        pause: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.botId = botId
        self.address = address
        self.service = service
        self.tokenStore = tokenStore
        self.searchDebounce = searchDebounce
        self.pause = pause
    }

    public var hasUnsavedChanges: Bool {
        activeForm?.hasChanges ?? false
    }

    public var isLearningOn: Bool {
        !(settings?.learningPaused ?? false)
    }

    public var learningStatusText: String? {
        guard let settings else {
            return nil
        }
        return settings.learningPaused ? "Learning off" : "Learning on"
    }

    public var allowSensitive: Bool {
        settings?.allowSensitive ?? false
    }

    public var filteredToCheck: [MemoryRecord] {
        guard let needle = searchNeedle else {
            return toCheck
        }
        let local = toCheck.filter { matches($0, needle: needle) }
        let remote = remoteSearchResults.filter { $0.status == .active && $0.confidence == .inferred }
        return Self.mergeActive(local, remote)
    }

    public var filteredGroups: [MemorySection] {
        let matching: [MemoryRecord]
        if let needle = searchNeedle {
            let local = confirmed.filter { matches($0, needle: needle) }
            let remote = remoteSearchResults.filter { $0.status == .active && $0.confidence == .confirmed }
            matching = Self.mergeActive(local, remote)
        } else {
            matching = confirmed
        }
        var sections: [MemorySection] = []
        for group in MemoryGroup.allCases {
            let items = matching.filter { $0.group == group }
            if !items.isEmpty {
                sections.append(MemorySection(group: group, items: items))
            }
        }
        return sections
    }

    public var hasSearchQuery: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasNoSearchResults: Bool {
        hasSearchQuery && !isSearchingRemote && filteredToCheck.isEmpty && filteredGroups.isEmpty
    }

    public var isEmpty: Bool {
        hasLoaded && toCheck.isEmpty && confirmed.isEmpty
    }

    public var showsLimitNotice: Bool {
        toCheck.count >= Self.listLimit || confirmed.count >= Self.listLimit
    }

    public func updateSearchQuery(_ newQuery: String) {
        searchQuery = newQuery
        remoteSearchTask?.cancel()
        remoteSearchTask = nil
        searchGeneration += 1
        let generation = searchGeneration
        guard let needle = searchNeedle else {
            remoteSearchResults = []
            isSearchingRemote = false
            return
        }
        guard showsLimitNotice else {
            remoteSearchResults = []
            isSearchingRemote = false
            return
        }
        isSearchingRemote = true
        let pause = self.pause
        let debounce = self.searchDebounce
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
            do {
                let fetched = try await self.service.listMemories(
                    botId: self.botId,
                    scope: nil,
                    status: .active,
                    confidence: nil,
                    path: nil,
                    query: needle,
                    includeExpired: nil,
                    limit: Self.listLimit,
                    adminToken: self.currentToken
                )
                guard !Task.isCancelled, self.searchGeneration == generation else {
                    return
                }
                self.remoteSearchResults = Self.sortActive(fetched)
                self.isSearchingRemote = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.searchGeneration == generation else {
                    return
                }
                self.isSearchingRemote = false
                if !self.applyAdminTokenFailure(error) {
                    self.inlineProblem = Self.problemText(for: error)
                }
            }
        }
    }

    public func memory(id: String) -> MemoryRecord? {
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

    public func orderedVisibleIds() -> [String] {
        filteredToCheck.map(\.id) + filteredGroups.flatMap { $0.items.map(\.id) }
    }

    public func load() async {
        await performLoad()
    }

    public func refresh() async {
        await performLoad()
    }

    public func unlock() async {
        tokenText = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        await load()
    }

    public func loadSettings() async {
        let typed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = typed.isEmpty ? storedToken : typed
        do {
            let fetched = try await service.memorySettings(botId: botId, adminToken: token)
            guard !Task.isCancelled else {
                return
            }
            settings = fetched
            settingsProblem = nil
            if case .needsAdminToken = loadProblem {
                loadProblem = nil
            }
            if !typed.isEmpty {
                saveToken(typed)
                tokenText = ""
            }
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            if applyAdminTokenFailure(error) {
                return
            }
            if Self.isNotFound(error) {
                loadProblem = .serverNeedsUpdate
                return
            }
            if settings == nil {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    public func loadArchive() async {
        isLoadingArchive = true
        archiveProblem = nil
        defer {
            isLoadingArchive = false
        }
        do {
            let fetched = try await service.listMemories(
                botId: botId,
                scope: nil,
                status: .archived,
                confidence: nil,
                path: nil,
                query: nil,
                includeExpired: nil,
                limit: Self.listLimit,
                adminToken: currentToken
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
            if applyAdminTokenFailure(error) {
                return
            }
            if Self.isNotFound(error) {
                loadProblem = .serverNeedsUpdate
                return
            }
            let message = Self.problemText(for: error)
            archiveProblem = message
            inlineProblem = message
        }
    }

    @discardableResult
    public func loadMemory(id: String) async -> MemoryRecord? {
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
            let record = try await service.getMemory(
                id: id,
                botId: botId,
                adminToken: currentToken
            )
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
            if applyAdminTokenFailure(error) {
                detailProblem = "Memory is locked."
                return nil
            }
            if Self.isStale(error) {
                detailProblem = Self.staleMessage
                await performLoad()
                inlineProblem = Self.staleMessage
            } else {
                let message = Self.problemText(for: error)
                detailProblem = message
                inlineProblem = message
            }
            return nil
        }
    }

    public func confirm(id: String) async -> Bool {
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
            let updated = try await service.confirmMemory(
                id: id,
                botId: botId,
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                remoteSearchResults = oldRemote
                fetchedDetail = oldDetail
                return false
            }
            let confirmedRecord = updated.status == .active
                ? updated.withConfidence(.confirmed)
                : updated
            storeActive(confirmedRecord)
            inlineProblem = nil
            return true
        } catch is CancellationError {
            toCheck = oldToCheck
            confirmed = oldConfirmed
            remoteSearchResults = oldRemote
            fetchedDetail = oldDetail
            return false
        } catch {
            if Task.isCancelled {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                remoteSearchResults = oldRemote
                fetchedDetail = oldDetail
                return false
            }
            toCheck = oldToCheck
            confirmed = oldConfirmed
            remoteSearchResults = oldRemote
            fetchedDetail = oldDetail
            await handleActionFailure(error)
            return false
        }
    }

    public func archive(id: String) async -> Bool {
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
        undoBanner = MemoryUndoBanner(id: record.id, title: record.title)
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.archiveMemory(
                id: id,
                botId: botId,
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                remoteSearchResults = oldRemote
                archived = oldArchived
                undoBanner = oldBanner
                fetchedDetail = oldDetail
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
            undoBanner = MemoryUndoBanner(id: updated.id, title: updated.title)
            return true
        } catch is CancellationError {
            toCheck = oldToCheck
            confirmed = oldConfirmed
            remoteSearchResults = oldRemote
            archived = oldArchived
            undoBanner = oldBanner
            fetchedDetail = oldDetail
            return false
        } catch {
            if Task.isCancelled {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                remoteSearchResults = oldRemote
                archived = oldArchived
                undoBanner = oldBanner
                fetchedDetail = oldDetail
                return false
            }
            toCheck = oldToCheck
            confirmed = oldConfirmed
            remoteSearchResults = oldRemote
            archived = oldArchived
            undoBanner = oldBanner
            fetchedDetail = oldDetail
            await handleActionFailure(error)
            return false
        }
    }

    public func undoArchive() async -> Bool {
        guard let banner = undoBanner else {
            return false
        }
        let restored = await restore(id: banner.id)
        if restored {
            undoBanner = nil
        }
        return restored
    }

    public func restore(id: String) async -> Bool {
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
            let updated = try await service.restoreMemory(
                id: id,
                botId: botId,
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                archived = oldArchived
                undoBanner = oldBanner
                fetchedDetail = oldDetail
                return false
            }
            archived.removeAll { $0.id == id }
            let restoredRecord = updated.status == .active
                ? updated.withConfidence(.confirmed)
                : updated
            storeActive(restoredRecord)
            if undoBanner?.id == id {
                undoBanner = nil
            }
            inlineProblem = nil
            return true
        } catch is CancellationError {
            toCheck = oldToCheck
            confirmed = oldConfirmed
            archived = oldArchived
            undoBanner = oldBanner
            fetchedDetail = oldDetail
            return false
        } catch {
            if Task.isCancelled {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                archived = oldArchived
                undoBanner = oldBanner
                fetchedDetail = oldDetail
                return false
            }
            toCheck = oldToCheck
            confirmed = oldConfirmed
            archived = oldArchived
            undoBanner = oldBanner
            fetchedDetail = oldDetail
            await handleActionFailure(error)
            return false
        }
    }

    public func dismissUndoBanner() {
        undoBanner = nil
    }

    public func delete(id: String) async -> Bool {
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
            undoBanner = nil
        }
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            try await service.deleteMemory(
                id: id,
                botId: botId,
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                remoteSearchResults = oldRemote
                archived = oldArchived
                undoBanner = oldBanner
                fetchedDetail = oldDetail
                return false
            }
            inlineProblem = nil
            return true
        } catch is CancellationError {
            toCheck = oldToCheck
            confirmed = oldConfirmed
            remoteSearchResults = oldRemote
            archived = oldArchived
            undoBanner = oldBanner
            fetchedDetail = oldDetail
            return false
        } catch {
            if Task.isCancelled {
                toCheck = oldToCheck
                confirmed = oldConfirmed
                remoteSearchResults = oldRemote
                archived = oldArchived
                undoBanner = oldBanner
                fetchedDetail = oldDetail
                return false
            }
            toCheck = oldToCheck
            confirmed = oldConfirmed
            remoteSearchResults = oldRemote
            archived = oldArchived
            undoBanner = oldBanner
            fetchedDetail = oldDetail
            await handleActionFailure(error)
            return false
        }
    }

    public func beginNewMemory() {
        formProblem = nil
        activeForm = MemoryFormDraft()
    }

    public func beginEdit(_ memory: MemoryRecord) {
        formProblem = nil
        activeForm = MemoryFormDraft(editing: memory)
    }

    public func discardForm() {
        activeForm = nil
        formProblem = nil
    }

    public func saveForm() async -> MemoryRecord? {
        guard let draft = activeForm else {
            return nil
        }
        guard draft.canSave else {
            return nil
        }
        guard !isWorking else {
            return nil
        }
        formProblem = nil
        isWorking = true
        defer {
            isWorking = false
        }
        do {
            let saved: MemoryRecord
            if let original = draft.original {
                let patch = draft.makePatch()
                if patch.isEmpty {
                    activeForm = nil
                    return original
                }
                saved = try await service.updateMemory(
                    id: original.id,
                    botId: botId,
                    patch,
                    adminToken: currentToken
                )
            } else {
                saved = try await service.createMemory(
                    draft.makeCreate(botId: botId),
                    adminToken: currentToken
                )
            }
            guard !Task.isCancelled else {
                return nil
            }
            var finalRecord = saved
            if let original = draft.original,
               saved.status == .active,
               original.confidence == .inferred,
               (saved.path != original.path
                   || saved.title != original.title
                   || saved.body != original.body) {
                finalRecord = saved.withConfidence(.confirmed)
            }
            storeActive(finalRecord)
            activeForm = nil
            formProblem = nil
            inlineProblem = nil
            return finalRecord
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled {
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
                inlineProblem = Self.staleMessage
                return nil
            }
            if applyAdminTokenFailure(error) {
                formProblem = "Memory is locked. Enter the admin token in the Memory list."
                return nil
            }
            formProblem = Self.problemText(for: error)
            return nil
        }
    }

    public func setLearningEnabled(_ enabled: Bool) async {
        guard !isSavingSettings else {
            return
        }
        let previous = settings
        var optimistic = settings ?? MemorySettings.empty(botId: botId)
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
                MemorySettingsPatch(learningPaused: .set(!enabled)),
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            if enabled {
                var fetched = try await service.memorySettings(
                    botId: botId,
                    adminToken: currentToken
                )
                if fetched.learningPaused {
                    fetched = try await service.updateMemorySettings(
                        botId: botId,
                        MemorySettingsPatch(learningPaused: .clear),
                        adminToken: currentToken
                    )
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
            if !applyAdminTokenFailure(error) {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    public func setAllowSensitive(_ allowed: Bool) async {
        guard !isSavingSettings else {
            return
        }
        let previous = settings
        var optimistic = settings ?? MemorySettings.empty(botId: botId)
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
                MemorySettingsPatch(allowSensitive: .set(allowed)),
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            var fetched = try await service.memorySettings(
                botId: botId,
                adminToken: currentToken
            )
            if fetched.allowSensitive != allowed {
                fetched = try await service.updateMemorySettings(
                    botId: botId,
                    MemorySettingsPatch(allowSensitive: .clear),
                    adminToken: currentToken
                )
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
            if !applyAdminTokenFailure(error) {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    public func setLearningModel(provider: String?, model: String?) async {
        guard !isSavingSettings else {
            return
        }
        let previous = settings
        let targetProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProvider = (targetProvider?.isEmpty ?? true) ? nil : targetProvider
        let normalizedModel = (targetModel?.isEmpty ?? true) ? nil : targetModel
        var optimistic = settings ?? MemorySettings.empty(botId: botId)
        optimistic.memoryProvider = normalizedProvider
        optimistic.memoryModel = normalizedModel
        settings = optimistic
        settingsProblem = nil
        isSavingSettings = true
        defer {
            isSavingSettings = false
        }
        do {
            let change: MemorySettingsPatch.ModelChange
            if let normalizedProvider, let normalizedModel {
                change = .set(provider: normalizedProvider, model: normalizedModel)
            } else {
                change = .clear
            }
            _ = try await service.updateMemorySettings(
                botId: nil,
                MemorySettingsPatch(model: change),
                adminToken: currentToken
            )
            guard !Task.isCancelled else {
                settings = previous
                return
            }
            var fetched = try await service.memorySettings(
                botId: botId,
                adminToken: currentToken
            )
            if fetched.memoryProvider != normalizedProvider || fetched.memoryModel != normalizedModel {
                fetched = try await service.updateMemorySettings(
                    botId: botId,
                    MemorySettingsPatch(model: .clear),
                    adminToken: currentToken
                )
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
            if !applyAdminTokenFailure(error) {
                settingsProblem = Self.problemText(for: error)
            }
        }
    }

    public func exportFile() async -> ExportedFile? {
        guard !isExporting else {
            return nil
        }
        isExporting = true
        settingsProblem = nil
        defer {
            isExporting = false
        }
        do {
            let data = try await service.exportMemories(
                botId: botId,
                includeArchived: true,
                includeShared: true,
                adminToken: currentToken
            )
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
            if applyAdminTokenFailure(error) {
                return nil
            }
            settingsProblem = Self.problemText(for: error)
            return nil
        }
    }

    private func performLoad() async {
        loadGeneration += 1
        let generation = loadGeneration
        let typed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = typed.isEmpty ? storedToken : typed
        isLoading = true
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        do {
            let inferred = try await service.listMemories(
                botId: botId,
                scope: nil,
                status: nil,
                confidence: .inferred,
                path: nil,
                query: nil,
                includeExpired: nil,
                limit: Self.listLimit,
                adminToken: token
            )
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            let fetchedConfirmed = try await service.listMemories(
                botId: botId,
                scope: nil,
                status: nil,
                confidence: .confirmed,
                path: nil,
                query: nil,
                includeExpired: nil,
                limit: Self.listLimit,
                adminToken: token
            )
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            let fetchedSettings = try await service.memorySettings(
                botId: botId,
                adminToken: token
            )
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
            if !typed.isEmpty {
                saveToken(typed)
                tokenText = ""
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else {
                return
            }
            handleLoadFailure(error)
        }
    }

    private func handleLoadFailure(_ error: any Error) {
        if applyAdminTokenFailure(error) {
            return
        }
        if Self.isNotFound(error) {
            loadProblem = .serverNeedsUpdate
            return
        }
        if hasLoaded {
            inlineProblem = Self.problemText(for: error)
        } else {
            loadProblem = .connection(ConnectionProblem(error))
        }
    }

    private func handleActionFailure(_ error: any Error) async {
        if applyAdminTokenFailure(error) {
            return
        }
        if Self.isStale(error) {
            await performLoad()
            inlineProblem = Self.staleMessage
            return
        }
        inlineProblem = Self.problemText(for: error)
    }

    @discardableResult
    private func applyAdminTokenFailure(_ error: any Error) -> Bool {
        guard let taps = error as? TapsClientError,
              case .server(status: 401, code: let code, message: _) = taps else {
            return false
        }
        settings = nil
        if code == "admin_token_invalid" {
            if let address {
                tokenStore.save(nil, for: address)
            } else {
                fallbackToken = nil
            }
            loadProblem = .needsAdminToken(wrongToken: true)
        } else {
            loadProblem = .needsAdminToken(wrongToken: false)
        }
        return true
    }

    private func activeRecord(id: String) -> MemoryRecord? {
        guard let record = memory(id: id), record.status == .active else {
            return nil
        }
        return record
    }

    private func storeActive(_ record: MemoryRecord) {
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

    private static func mergeActive(
        _ local: [MemoryRecord],
        _ remote: [MemoryRecord]
    ) -> [MemoryRecord] {
        var byId: [String: MemoryRecord] = [:]
        for record in remote {
            byId[record.id] = record
        }
        for record in local {
            byId[record.id] = record
        }
        return sortActive(Array(byId.values))
    }

    private var storedToken: String? {
        guard let address else {
            return fallbackToken
        }
        return tokenStore.token(for: address)
    }

    private var currentToken: String? {
        let typed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? storedToken : typed
    }

    private func saveToken(_ token: String) {
        guard let address else {
            fallbackToken = token
            return
        }
        tokenStore.save(token, for: address)
    }

    private var searchNeedle: String? {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func matches(_ record: MemoryRecord, needle: String) -> Bool {
        record.title.localizedCaseInsensitiveContains(needle)
            || record.body.localizedCaseInsensitiveContains(needle)
    }

    private static func sortActive(_ records: [MemoryRecord]) -> [MemoryRecord] {
        records.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    private static func sortArchived(_ records: [MemoryRecord]) -> [MemoryRecord] {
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
