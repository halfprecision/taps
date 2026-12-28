import Foundation

extension TapsClient {
    private var memoryBaseURL: URL {
        address.url.appending(components: "v1", "memory")
    }

    public func listMemories(
        botId: String? = nil,
        scope: String? = nil,
        status: MemoryStatus? = nil,
        confidence: MemoryConfidence? = nil,
        path: String? = nil,
        query: String? = nil,
        includeExpired: Bool? = nil,
        limit: Int? = nil,
        adminToken: String? = nil
    ) async throws -> [MemoryRecord] {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        if let scope {
            queryItems.append(URLQueryItem(name: "scope", value: scope))
        }
        if let status {
            queryItems.append(URLQueryItem(name: "status", value: status.rawValue))
        }
        if let confidence {
            queryItems.append(URLQueryItem(name: "confidence", value: confidence.rawValue))
        }
        if let path {
            queryItems.append(URLQueryItem(name: "path", value: path))
        }
        if let query {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }
        if let includeExpired {
            queryItems.append(URLQueryItem(name: "includeExpired", value: includeExpired ? "true" : "false"))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let url = Self.pageURL(memoryBaseURL, queryItems: queryItems)
        let request = makeRequest(method: "GET", url: url, adminToken: adminToken)
        return try await send(request, as: MemoryListEnvelope.self).memories
    }

    public func getMemory(
        id: String,
        botId: String? = nil,
        adminToken: String? = nil
    ) async throws -> MemoryRecord {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let base = memoryBaseURL.appending(components: id)
        let request = makeRequest(
            method: "GET",
            url: Self.pageURL(base, queryItems: queryItems),
            adminToken: adminToken
        )
        return try await send(request, as: MemoryEnvelope.self).memory
    }

    public func createMemory(
        _ memory: MemoryCreate,
        adminToken: String? = nil
    ) async throws -> MemoryRecord {
        let body = try encode(memory)
        let request = makeRequest(
            method: "POST",
            url: memoryBaseURL,
            body: body,
            adminToken: adminToken
        )
        return try await send(request, as: MemoryEnvelope.self).memory
    }

    public func updateMemory(
        id: String,
        botId: String? = nil,
        _ patch: MemoryPatch,
        adminToken: String? = nil
    ) async throws -> MemoryRecord {
        let body = try encode(patch)
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let base = memoryBaseURL.appending(components: id)
        let request = makeRequest(
            method: "PATCH",
            url: Self.pageURL(base, queryItems: queryItems),
            body: body,
            adminToken: adminToken
        )
        return try await send(request, as: MemoryEnvelope.self).memory
    }

    public func confirmMemory(
        id: String,
        botId: String? = nil,
        adminToken: String? = nil
    ) async throws -> MemoryRecord {
        try await memoryAction(id: id, action: "confirm", botId: botId, adminToken: adminToken)
    }

    public func archiveMemory(
        id: String,
        botId: String? = nil,
        adminToken: String? = nil
    ) async throws -> MemoryRecord {
        try await memoryAction(id: id, action: "archive", botId: botId, adminToken: adminToken)
    }

    public func restoreMemory(
        id: String,
        botId: String? = nil,
        adminToken: String? = nil
    ) async throws -> MemoryRecord {
        try await memoryAction(id: id, action: "restore", botId: botId, adminToken: adminToken)
    }

    public func deleteMemory(
        id: String,
        botId: String? = nil,
        adminToken: String? = nil
    ) async throws {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let base = memoryBaseURL.appending(components: id)
        let request = makeRequest(
            method: "DELETE",
            url: Self.pageURL(base, queryItems: queryItems),
            adminToken: adminToken
        )
        _ = try await perform(request)
    }

    public func memorySettings(
        botId: String? = nil,
        adminToken: String? = nil
    ) async throws -> MemorySettings {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let base = memoryBaseURL.appending(components: "settings")
        let request = makeRequest(
            method: "GET",
            url: Self.pageURL(base, queryItems: queryItems),
            adminToken: adminToken
        )
        return try await send(request, as: MemorySettingsEnvelope.self).settings
    }

    public func updateMemorySettings(
        botId: String? = nil,
        _ patch: MemorySettingsPatch,
        adminToken: String? = nil
    ) async throws -> MemorySettings {
        let body = try encode(patch)
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let base = memoryBaseURL.appending(components: "settings")
        let request = makeRequest(
            method: "PATCH",
            url: Self.pageURL(base, queryItems: queryItems),
            body: body,
            adminToken: adminToken
        )
        return try await send(request, as: MemorySettingsEnvelope.self).settings
    }

    public func exportMemories(
        botId: String? = nil,
        includeArchived: Bool = true,
        includeShared: Bool = true,
        adminToken: String? = nil
    ) async throws -> Data {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        queryItems.append(URLQueryItem(name: "includeArchived", value: includeArchived ? "true" : "false"))
        queryItems.append(URLQueryItem(name: "includeShared", value: includeShared ? "true" : "false"))
        let base = memoryBaseURL.appending(components: "export")
        let request = makeRequest(
            method: "GET",
            url: Self.pageURL(base, queryItems: queryItems),
            adminToken: adminToken
        )
        let (data, _) = try await perform(request)
        return data
    }

    private func memoryAction(
        id: String,
        action: String,
        botId: String?,
        adminToken: String?
    ) async throws -> MemoryRecord {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let base = memoryBaseURL.appending(components: id, action)
        let request = makeRequest(
            method: "POST",
            url: Self.pageURL(base, queryItems: queryItems),
            adminToken: adminToken
        )
        return try await send(request, as: MemoryEnvelope.self).memory
    }
}

private struct MemoryListEnvelope: Decodable {
    let memories: [MemoryRecord]
}

private struct MemoryEnvelope: Decodable {
    let memory: MemoryRecord
}

private struct MemorySettingsEnvelope: Decodable {
    let settings: MemorySettings
}
