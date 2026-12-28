import Foundation
import TapsCore

/// The demo's memory screens use `DemoMemoryStore`, which has its own sample routes.
/// The app's memory routes exist only to complete `TapsService`; nothing in the demo calls them.
extension DemoService {
    private func memoryRouteMissing() -> TapsClientError {
        .server(status: 404, code: "not_found", message: "This memory route is not part of the demo.")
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
        throw memoryRouteMissing()
    }

    func getMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        throw memoryRouteMissing()
    }

    func createMemory(_ memory: MemoryCreate, adminToken: String?) async throws -> MemoryRecord {
        throw memoryRouteMissing()
    }

    func updateMemory(
        id: String,
        botId: String?,
        _ patch: MemoryPatch,
        adminToken: String?
    ) async throws -> MemoryRecord {
        throw memoryRouteMissing()
    }

    func confirmMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        throw memoryRouteMissing()
    }

    func archiveMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        throw memoryRouteMissing()
    }

    func restoreMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord {
        throw memoryRouteMissing()
    }

    func deleteMemory(id: String, botId: String?, adminToken: String?) async throws {
        throw memoryRouteMissing()
    }

    func memorySettings(botId: String?, adminToken: String?) async throws -> MemorySettings {
        throw memoryRouteMissing()
    }

    func updateMemorySettings(
        botId: String?,
        _ patch: MemorySettingsPatch,
        adminToken: String?
    ) async throws -> MemorySettings {
        throw memoryRouteMissing()
    }

    func exportMemories(
        botId: String?,
        includeArchived: Bool,
        includeShared: Bool,
        adminToken: String?
    ) async throws -> Data {
        throw memoryRouteMissing()
    }
}
