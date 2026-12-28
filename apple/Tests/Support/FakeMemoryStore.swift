import Foundation
import Synchronization
@testable import TapsCore

struct MemoryListCall: Equatable, Sendable {
    let botId: String?
    let scope: String?
    let status: MemoryStatus?
    let confidence: MemoryConfidence?
    let path: String?
    let query: String?
    let includeExpired: Bool?
    let limit: Int?
    let adminToken: String?
}

struct MemoryGetCall: Equatable, Sendable {
    let id: String
    let botId: String?
    let adminToken: String?
}

struct MemoryCreateCall: Equatable, Sendable {
    let memory: MemoryCreate
    let adminToken: String?
}

struct MemoryUpdateCall: Equatable, Sendable {
    let id: String
    let botId: String?
    let patch: MemoryPatch
    let adminToken: String?
}

enum MemoryItemAction: String, Equatable, Sendable {
    case confirm
    case archive
    case restore
    case delete
}

struct MemoryItemCall: Equatable, Sendable {
    let action: MemoryItemAction
    let id: String
    let botId: String?
    let adminToken: String?
}

struct MemorySettingsCall: Equatable, Sendable {
    let botId: String?
    let adminToken: String?
}

struct MemorySettingsUpdateCall: Equatable, Sendable {
    let botId: String?
    let patch: MemorySettingsPatch
    let adminToken: String?
}

struct MemoryExportCall: Equatable, Sendable {
    let botId: String?
    let includeArchived: Bool
    let includeShared: Bool
    let adminToken: String?
}

final class FakeMemoryStore: Sendable {
    private struct StoredSettings: Sendable {
        var learningPaused: Bool?
        var allowSensitive: Bool?
        var memoryProvider: String?
        var memoryModel: String?
        var updatedAt: Date?
    }

    private struct State: Sendable {
        var memories: [MemoryRecord] = []
        var globalSettings = StoredSettings()
        var botSettings: [String: StoredSettings] = [:]
        var listCalls: [MemoryListCall] = []
        var getCalls: [MemoryGetCall] = []
        var createCalls: [MemoryCreateCall] = []
        var updateCalls: [MemoryUpdateCall] = []
        var itemCalls: [MemoryItemCall] = []
        var settingsCalls: [MemorySettingsCall] = []
        var settingsUpdateCalls: [MemorySettingsUpdateCall] = []
        var exportCalls: [MemoryExportCall] = []
        var listError: TapsClientError?
        var getError: TapsClientError?
        var createError: TapsClientError?
        var updateError: TapsClientError?
        var itemError: TapsClientError?
        var settingsError: TapsClientError?
        var settingsUpdateError: TapsClientError?
        var exportError: TapsClientError?
        var listGate: AsyncGate?
        var listHandler: (@Sendable (String?, MemoryConfidence?, String?) async throws -> [MemoryRecord])?
        var getGate: AsyncGate?
        var createGate: AsyncGate?
        var updateGate: AsyncGate?
        var itemGate: AsyncGate?
        var settingsGate: AsyncGate?
        var settingsUpdateGate: AsyncGate?
        var exportGate: AsyncGate?
        var exportData = Data(#"{"version":2,"memories":[]}"#.utf8)
        var nextId = 1
        var clock: TimeInterval = 5000

        mutating func tick() -> Date {
            clock += 1
            return Date(timeIntervalSince1970: clock)
        }
    }

    private let state = Mutex(State())

    var listCalls: [MemoryListCall] {
        state.withLock { $0.listCalls }
    }

    var getCalls: [MemoryGetCall] {
        state.withLock { $0.getCalls }
    }

    var createCalls: [MemoryCreateCall] {
        state.withLock { $0.createCalls }
    }

    var updateCalls: [MemoryUpdateCall] {
        state.withLock { $0.updateCalls }
    }

    var itemCalls: [MemoryItemCall] {
        state.withLock { $0.itemCalls }
    }

    func itemCalls(_ action: MemoryItemAction) -> [MemoryItemCall] {
        state.withLock { state in
            state.itemCalls.filter { $0.action == action }
        }
    }

    var settingsCalls: [MemorySettingsCall] {
        state.withLock { $0.settingsCalls }
    }

    var settingsUpdateCalls: [MemorySettingsUpdateCall] {
        state.withLock { $0.settingsUpdateCalls }
    }

    var exportCalls: [MemoryExportCall] {
        state.withLock { $0.exportCalls }
    }

    func setMemories(_ records: [MemoryRecord]) {
        state.withLock { $0.memories = records }
    }

    func addMemory(_ record: MemoryRecord) {
        state.withLock { state in
            state.memories.removeAll { $0.id == record.id }
            state.memories.append(record)
        }
    }

    func setListError(_ error: TapsClientError?) {
        state.withLock { $0.listError = error }
    }

    func setGetError(_ error: TapsClientError?) {
        state.withLock { $0.getError = error }
    }

    func setCreateError(_ error: TapsClientError?) {
        state.withLock { $0.createError = error }
    }

    func setUpdateError(_ error: TapsClientError?) {
        state.withLock { $0.updateError = error }
    }

    func setItemError(_ error: TapsClientError?) {
        state.withLock { $0.itemError = error }
    }

    func setSettingsError(_ error: TapsClientError?) {
        state.withLock { $0.settingsError = error }
    }

    func setSettingsUpdateError(_ error: TapsClientError?) {
        state.withLock { $0.settingsUpdateError = error }
    }

    func setExportError(_ error: TapsClientError?) {
        state.withLock { $0.exportError = error }
    }

    func setExportData(_ data: Data) {
        state.withLock { $0.exportData = data }
    }

    func setListGate(_ gate: AsyncGate?) {
        state.withLock { $0.listGate = gate }
    }

    func setListHandler(
        _ handler: (@Sendable (String?, MemoryConfidence?, String?) async throws -> [MemoryRecord])?
    ) {
        state.withLock { $0.listHandler = handler }
    }

    func setGetGate(_ gate: AsyncGate?) {
        state.withLock { $0.getGate = gate }
    }

    func setCreateGate(_ gate: AsyncGate?) {
        state.withLock { $0.createGate = gate }
    }

    func setUpdateGate(_ gate: AsyncGate?) {
        state.withLock { $0.updateGate = gate }
    }

    func setItemGate(_ gate: AsyncGate?) {
        state.withLock { $0.itemGate = gate }
    }

    func setSettingsGate(_ gate: AsyncGate?) {
        state.withLock { $0.settingsGate = gate }
    }

    func setSettingsUpdateGate(_ gate: AsyncGate?) {
        state.withLock { $0.settingsUpdateGate = gate }
    }

    func setExportGate(_ gate: AsyncGate?) {
        state.withLock { $0.exportGate = gate }
    }

    func setGlobalSettings(
        learningPaused: Bool? = nil,
        allowSensitive: Bool? = nil,
        provider: String? = nil,
        model: String? = nil
    ) {
        state.withLock { state in
            state.globalSettings.learningPaused = learningPaused
            state.globalSettings.allowSensitive = allowSensitive
            state.globalSettings.memoryProvider = provider
            state.globalSettings.memoryModel = model
        }
    }

    func setBotSettings(
        _ botId: String,
        learningPaused: Bool? = nil,
        allowSensitive: Bool? = nil,
        provider: String? = nil,
        model: String? = nil
    ) {
        state.withLock { state in
            var row = state.botSettings[botId] ?? StoredSettings()
            row.learningPaused = learningPaused
            row.allowSensitive = allowSensitive
            row.memoryProvider = provider
            row.memoryModel = model
            state.botSettings[botId] = row
        }
    }

    func listMemories(
        botId: String?,
        scope: String?,
        status: MemoryStatus?,
        confidence: MemoryConfidence?,
        path: String?,
        query: String?,
        includeExpired: Bool?,
        limit: Int?,
        adminToken: String?
    ) async throws -> [MemoryRecord] {
        let outcome = state.withLock {
            state -> (
                AsyncGate?,
                TapsClientError?,
                (@Sendable (String?, MemoryConfidence?, String?) async throws -> [MemoryRecord])?
            ) in
            state.listCalls.append(MemoryListCall(
                botId: botId,
                scope: scope,
                status: status,
                confidence: confidence,
                path: path,
                query: query,
                includeExpired: includeExpired,
                limit: limit,
                adminToken: adminToken
            ))
            return (state.listGate, state.listError, state.listHandler)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        if let handler = outcome.2, query != nil {
            return try await handler(botId, confidence, query)
        }
        return state.withLock { state in
            let targetStatus = status ?? .active
            var records = state.memories.filter { $0.status == targetStatus }
            if let confidence {
                records = records.filter { $0.confidence == confidence }
            }
            if let botId {
                records = records.filter { $0.botId == botId || $0.botId == nil }
            }
            if let path {
                if path.hasSuffix("/") {
                    let prefix = String(path.dropLast()) + "/"
                    records = records.filter { $0.path.hasPrefix(prefix) }
                } else {
                    records = records.filter { $0.path == path }
                }
            }
            if let query {
                records = records.filter {
                    $0.title.localizedCaseInsensitiveContains(query)
                        || $0.body.localizedCaseInsensitiveContains(query)
                }
            }
            if let limit {
                records = Array(records.prefix(limit))
            }
            return records
        }
    }

    func getMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?) in
            state.getCalls.append(MemoryGetCall(id: id, botId: botId, adminToken: adminToken))
            return (state.getGate, state.getError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return try state.withLock { state in
            guard let record = state.memories.first(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            return record
        }
    }

    func createMemory(_ memory: MemoryCreate, adminToken: String?) async throws -> MemoryRecord {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?) in
            state.createCalls.append(MemoryCreateCall(memory: memory, adminToken: adminToken))
            return (state.createGate, state.createError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return state.withLock { state in
            let id = "m\(state.nextId)"
            state.nextId += 1
            let now = state.tick()
            let record = MemoryRecord(
                id: id,
                botId: memory.botId,
                path: memory.path,
                title: memory.title,
                body: memory.body,
                status: .active,
                confidence: .confirmed,
                provenance: MemoryProvenance(origin: .user),
                expiresAt: Self.parseExpiresAt(memory.expiresAt),
                createdAt: now,
                updatedAt: now
            )
            state.memories.append(record)
            return record
        }
    }

    func updateMemory(
        id: String,
        botId: String?,
        _ patch: MemoryPatch,
        adminToken: String?
    ) async throws -> MemoryRecord {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?) in
            state.updateCalls.append(MemoryUpdateCall(
                id: id,
                botId: botId,
                patch: patch,
                adminToken: adminToken
            ))
            return (state.updateGate, state.updateError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return try state.withLock { state in
            guard let index = state.memories.firstIndex(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            let existing = state.memories[index]
            let newPath = patch.path ?? existing.path
            let newTitle = patch.title ?? existing.title
            let newBody = patch.body ?? existing.body
            let newExpiresAt: Date?
            switch patch.expiresAt {
            case .keep:
                newExpiresAt = existing.expiresAt
            case .set(let value):
                newExpiresAt = Self.parseExpiresAt(value)
            case .remove:
                newExpiresAt = nil
            }
            let contentOrPathChanged = newPath != existing.path
                || newTitle != existing.title
                || newBody != existing.body
            let updated = MemoryRecord(
                id: existing.id,
                botId: existing.botId,
                path: newPath,
                title: newTitle,
                body: newBody,
                status: existing.status,
                confidence: contentOrPathChanged ? .confirmed : existing.confidence,
                provenance: existing.provenance,
                expiresAt: newExpiresAt,
                archivedAt: existing.archivedAt,
                archiveReason: existing.archiveReason,
                supersededBy: existing.supersededBy,
                createdAt: existing.createdAt,
                updatedAt: state.tick()
            )
            state.memories[index] = updated
            return updated
        }
    }

    func confirmMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await itemAction(.confirm, id: id, botId: botId, adminToken: adminToken) { memories, now in
            guard let index = memories.firstIndex(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            let existing = memories[index]
            if existing.status == .archived {
                throw TapsClientError.server(status: 409, code: "invalid_state", message: "Archived.")
            }
            let updated = MemoryRecord(
                id: existing.id,
                botId: existing.botId,
                path: existing.path,
                title: existing.title,
                body: existing.body,
                status: existing.status,
                confidence: .confirmed,
                provenance: existing.provenance,
                expiresAt: existing.expiresAt,
                archivedAt: existing.archivedAt,
                archiveReason: existing.archiveReason,
                supersededBy: existing.supersededBy,
                createdAt: existing.createdAt,
                updatedAt: now
            )
            memories[index] = updated
            return updated
        }
    }

    func archiveMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await itemAction(.archive, id: id, botId: botId, adminToken: adminToken) { memories, now in
            guard let index = memories.firstIndex(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            let existing = memories[index]
            if existing.status == .archived {
                throw TapsClientError.server(status: 409, code: "invalid_state", message: "Archived.")
            }
            let updated = MemoryRecord(
                id: existing.id,
                botId: existing.botId,
                path: existing.path,
                title: existing.title,
                body: existing.body,
                status: .archived,
                confidence: existing.confidence,
                provenance: existing.provenance,
                expiresAt: existing.expiresAt,
                archivedAt: now,
                archiveReason: .manual,
                supersededBy: existing.supersededBy,
                createdAt: existing.createdAt,
                updatedAt: now
            )
            memories[index] = updated
            return updated
        }
    }

    func restoreMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await itemAction(.restore, id: id, botId: botId, adminToken: adminToken) { memories, now in
            guard let index = memories.firstIndex(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            let existing = memories[index]
            if existing.status != .archived {
                throw TapsClientError.server(status: 409, code: "invalid_state", message: "Active.")
            }
            let updated = MemoryRecord(
                id: existing.id,
                botId: existing.botId,
                path: existing.path,
                title: existing.title,
                body: existing.body,
                status: .active,
                confidence: .confirmed,
                provenance: existing.provenance,
                expiresAt: existing.expiresAt,
                archivedAt: nil,
                archiveReason: nil,
                supersededBy: nil,
                createdAt: existing.createdAt,
                updatedAt: now
            )
            memories[index] = updated
            return updated
        }
    }

    func deleteMemory(id: String, botId: String?, adminToken: String?) async throws {
        _ = try await itemAction(.delete, id: id, botId: botId, adminToken: adminToken) { memories, _ in
            guard let index = memories.firstIndex(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            memories.remove(at: index)
            return MemoryRecord(
                id: id,
                botId: nil,
                path: "notes",
                title: "",
                body: "",
                createdAt: Date(timeIntervalSince1970: 0),
                updatedAt: Date(timeIntervalSince1970: 0)
            )
        }
    }

    func memorySettings(botId: String?, adminToken: String?) async throws -> MemorySettings {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?) in
            state.settingsCalls.append(MemorySettingsCall(botId: botId, adminToken: adminToken))
            return (state.settingsGate, state.settingsError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return state.withLock { state in
            Self.effectiveSettings(in: state, botId: botId)
        }
    }

    func updateMemorySettings(
        botId: String?,
        _ patch: MemorySettingsPatch,
        adminToken: String?
    ) async throws -> MemorySettings {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?) in
            state.settingsUpdateCalls.append(MemorySettingsUpdateCall(
                botId: botId,
                patch: patch,
                adminToken: adminToken
            ))
            return (state.settingsUpdateGate, state.settingsUpdateError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return state.withLock { state in
            var row: StoredSettings
            if let botId {
                row = state.botSettings[botId] ?? StoredSettings()
            } else {
                row = state.globalSettings
            }
            switch patch.learningPaused {
            case .keep:
                break
            case .set(let value):
                row.learningPaused = value
            case .clear:
                row.learningPaused = nil
            }
            switch patch.allowSensitive {
            case .keep:
                break
            case .set(let value):
                row.allowSensitive = value
            case .clear:
                row.allowSensitive = nil
            }
            switch patch.model {
            case .keep:
                break
            case .set(let provider, let model):
                row.memoryProvider = provider
                row.memoryModel = model
            case .clear:
                row.memoryProvider = nil
                row.memoryModel = nil
            }
            row.updatedAt = state.tick()
            if let botId {
                state.botSettings[botId] = row
            } else {
                state.globalSettings = row
            }
            return Self.effectiveSettings(in: state, botId: botId)
        }
    }

    func exportMemories(
        botId: String?,
        includeArchived: Bool,
        includeShared: Bool,
        adminToken: String?
    ) async throws -> Data {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?, Data) in
            state.exportCalls.append(MemoryExportCall(
                botId: botId,
                includeArchived: includeArchived,
                includeShared: includeShared,
                adminToken: adminToken
            ))
            return (state.exportGate, state.exportError, state.exportData)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return outcome.2
    }

    private func itemAction(
        _ action: MemoryItemAction,
        id: String,
        botId: String?,
        adminToken: String?,
        mutate: @Sendable (inout [MemoryRecord], Date) throws -> MemoryRecord
    ) async throws -> MemoryRecord {
        let outcome = state.withLock {
            state -> (AsyncGate?, TapsClientError?) in
            state.itemCalls.append(MemoryItemCall(
                action: action,
                id: id,
                botId: botId,
                adminToken: adminToken
            ))
            return (state.itemGate, state.itemError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return try state.withLock { state in
            var memories = state.memories
            let now = state.tick()
            let record = try mutate(&memories, now)
            state.memories = memories
            return record
        }
    }

    private static func effectiveSettings(in state: State, botId: String?) -> MemorySettings {
        let global = state.globalSettings
        let bot = botId.flatMap { state.botSettings[$0] }
        let learningPaused = (global.learningPaused == true) || (bot?.learningPaused == true)
        let allowSensitive = bot?.allowSensitive ?? global.allowSensitive ?? false
        let provider = bot?.memoryProvider ?? global.memoryProvider
        let model = bot?.memoryModel ?? global.memoryModel
        let updatedAt = bot?.updatedAt ?? global.updatedAt
        return MemorySettings(
            scopeKey: botId ?? "global",
            botId: botId,
            learningPaused: learningPaused,
            allowSensitive: allowSensitive,
            memoryProvider: provider,
            memoryModel: model,
            learningWatermark: nil,
            generation: 0,
            forgetGeneration: 0,
            updatedAt: updatedAt
        )
    }

    private static func parseExpiresAt(_ text: String?) -> Date? {
        guard let text else {
            return nil
        }
        let parts = text.split(separator: "-")
        if parts.count == 3,
           text.count == 10,
           let year = Int(parts[0]),
           let month = Int(parts[1]),
           let day = Int(parts[2]) {
            return MemoryExpiresAt.utcDate(year: year, month: month, day: day)
                .addingTimeInterval(12 * 60 * 60 - 0.001)
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(text) {
            return date
        }
        return nil
    }
}

extension FakeTapsService {
    func listMemories(
        botId: String?,
        scope: String?,
        status: MemoryStatus?,
        confidence: MemoryConfidence?,
        path: String?,
        query: String?,
        includeExpired: Bool?,
        limit: Int?,
        adminToken: String?
    ) async throws -> [MemoryRecord] {
        try await memoryStore.listMemories(
            botId: botId,
            scope: scope,
            status: status,
            confidence: confidence,
            path: path,
            query: query,
            includeExpired: includeExpired,
            limit: limit,
            adminToken: adminToken
        )
    }

    func getMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await memoryStore.getMemory(id: id, botId: botId, adminToken: adminToken)
    }

    func createMemory(_ memory: MemoryCreate, adminToken: String?) async throws -> MemoryRecord {
        try await memoryStore.createMemory(memory, adminToken: adminToken)
    }

    func updateMemory(
        id: String,
        botId: String?,
        _ patch: MemoryPatch,
        adminToken: String?
    ) async throws -> MemoryRecord {
        try await memoryStore.updateMemory(id: id, botId: botId, patch, adminToken: adminToken)
    }

    func confirmMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await memoryStore.confirmMemory(id: id, botId: botId, adminToken: adminToken)
    }

    func archiveMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await memoryStore.archiveMemory(id: id, botId: botId, adminToken: adminToken)
    }

    func restoreMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        try await memoryStore.restoreMemory(id: id, botId: botId, adminToken: adminToken)
    }

    func deleteMemory(id: String, botId: String?, adminToken: String?) async throws {
        try await memoryStore.deleteMemory(id: id, botId: botId, adminToken: adminToken)
    }

    func memorySettings(botId: String?, adminToken: String?) async throws -> MemorySettings {
        try await memoryStore.memorySettings(botId: botId, adminToken: adminToken)
    }

    func updateMemorySettings(
        botId: String?,
        _ patch: MemorySettingsPatch,
        adminToken: String?
    ) async throws -> MemorySettings {
        try await memoryStore.updateMemorySettings(botId: botId, patch, adminToken: adminToken)
    }

    func exportMemories(
        botId: String?,
        includeArchived: Bool,
        includeShared: Bool,
        adminToken: String?
    ) async throws -> Data {
        try await memoryStore.exportMemories(
            botId: botId,
            includeArchived: includeArchived,
            includeShared: includeShared,
            adminToken: adminToken
        )
    }
}
