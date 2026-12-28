import Foundation
import Testing
@testable import TapsCore

private func memoryRecordJSON(
    id: String = "m1",
    botId: String? = "b1",
    path: String = "profile",
    title: String = "Coffee order",
    body: String = "Flat white with oat milk.",
    status: String = "active",
    confidence: String = "confirmed",
    origin: String = "auto",
    sourceChatId: String? = "c1",
    sourceMessageId: String? = "msg1",
    sourceQuote: String? = "I like flat whites",
    expiresAt: String? = "2027-03-20T23:59:59.999Z",
    archivedAt: String? = nil,
    archiveReason: String? = nil,
    supersededBy: String? = nil,
    createdAt: String = "2026-01-02T03:04:05Z",
    updatedAt: String = "2026-01-02T03:04:06Z"
) -> String {
    let provenance = "{\"origin\":\"\(jsonEscape(origin))\",\"sourceChatId\":\(fixtureJSONString(sourceChatId)),\"sourceMessageId\":\(fixtureJSONString(sourceMessageId)),\"sourceQuote\":\(fixtureJSONString(sourceQuote))}"
    return "{\"id\":\"\(jsonEscape(id))\",\"botId\":\(fixtureJSONString(botId)),\"path\":\"\(jsonEscape(path))\",\"title\":\"\(jsonEscape(title))\",\"body\":\"\(jsonEscape(body))\",\"status\":\"\(status)\",\"confidence\":\"\(confidence)\",\"provenance\":\(provenance),\"expiresAt\":\(fixtureJSONString(expiresAt)),\"archivedAt\":\(fixtureJSONString(archivedAt)),\"archiveReason\":\(fixtureJSONString(archiveReason)),\"supersededBy\":\(fixtureJSONString(supersededBy)),\"createdAt\":\"\(createdAt)\",\"updatedAt\":\"\(updatedAt)\"}"
}

private func memorySettingsJSON(
    botId: String? = "b1",
    learningPaused: Bool = false,
    allowSensitive: Bool = false,
    memoryProvider: String? = "openai",
    memoryModel: String? = "gpt-5",
    learningWatermark: String? = "2026-01-02T03:04:05Z",
    generation: Int = 2,
    forgetGeneration: Int = 3,
    updatedAt: String? = "2026-01-02T03:04:06Z"
) -> String {
    let scopeKey = botId ?? "global"
    return "{\"scopeKey\":\"\(jsonEscape(scopeKey))\",\"botId\":\(fixtureJSONString(botId)),\"learningPaused\":\(learningPaused ? "true" : "false"),\"allowSensitive\":\(allowSensitive ? "true" : "false"),\"memoryProvider\":\(fixtureJSONString(memoryProvider)),\"memoryModel\":\(fixtureJSONString(memoryModel)),\"learningWatermark\":\(fixtureJSONString(learningWatermark)),\"generation\":\(generation),\"forgetGeneration\":\(forgetGeneration),\"updatedAt\":\(fixtureJSONString(updatedAt))}"
}

struct MemoryClientTests {
    private var address: ServerAddress {
        try! ServerAddress("http://example.test:8787")
    }

    @Test func listMemoriesBuildsQueriesAndDecodes() async throws {
        let record = memoryRecordJSON()
        let transport = ScriptedTransport(data: { request in
            (Data("{\"memories\":[\(record)]}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let inferred = try await client.listMemories(
            botId: "b1",
            confidence: .inferred,
            limit: 200,
            adminToken: "secret"
        )
        let confirmed = try await client.listMemories(
            botId: "b1",
            confidence: .confirmed,
            limit: 200
        )
        let archived = try await client.listMemories(
            botId: "b1",
            status: .archived,
            limit: 200
        )
        let full = try await client.listMemories(
            botId: "b1",
            scope: "shared",
            status: .active,
            confidence: .confirmed,
            path: "world/lena",
            query: "tea time",
            includeExpired: true,
            limit: 5,
            adminToken: "tok"
        )

        let expectedDate = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2027-03-20T23:59:59.999Z")
        let createdAt = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let updatedAt = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        let expected = MemoryRecord(
            id: "m1",
            botId: "b1",
            path: "profile",
            title: "Coffee order",
            body: "Flat white with oat milk.",
            status: .active,
            confidence: .confirmed,
            provenance: MemoryProvenance(
                origin: .auto,
                sourceChatId: "c1",
                sourceMessageId: "msg1",
                sourceQuote: "I like flat whites"
            ),
            expiresAt: expectedDate,
            archivedAt: nil,
            archiveReason: nil,
            supersededBy: nil,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
        #expect(inferred == [expected])
        #expect(confirmed == [expected])
        #expect(archived == [expected])
        #expect(full == [expected])

        let requests = transport.requests
        #expect(requests.count == 4)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/memory")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == "secret")
        let firstQuery = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(firstQuery == [
            URLQueryItem(name: "botId", value: "b1"),
            URLQueryItem(name: "confidence", value: "inferred"),
            URLQueryItem(name: "limit", value: "200"),
        ])

        #expect(requests[1].headers["X-Taps-Admin-Token"] == nil)
        let secondQuery = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(secondQuery == [
            URLQueryItem(name: "botId", value: "b1"),
            URLQueryItem(name: "confidence", value: "confirmed"),
            URLQueryItem(name: "limit", value: "200"),
        ])

        let thirdQuery = try #require(URLComponents(url: requests[2].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(thirdQuery == [
            URLQueryItem(name: "botId", value: "b1"),
            URLQueryItem(name: "status", value: "archived"),
            URLQueryItem(name: "limit", value: "200"),
        ])

        #expect(requests[3].headers["X-Taps-Admin-Token"] == "tok")
        let fullQuery = try #require(URLComponents(url: requests[3].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(fullQuery == [
            URLQueryItem(name: "botId", value: "b1"),
            URLQueryItem(name: "scope", value: "shared"),
            URLQueryItem(name: "status", value: "active"),
            URLQueryItem(name: "confidence", value: "confirmed"),
            URLQueryItem(name: "path", value: "world/lena"),
            URLQueryItem(name: "q", value: "tea time"),
            URLQueryItem(name: "includeExpired", value: "true"),
            URLQueryItem(name: "limit", value: "5"),
        ])
        #expect(requests[3].url.absoluteString.contains("tea%20time"))
    }

    @Test func getMemoryRequestsAndDecodes() async throws {
        let record = memoryRecordJSON()
        let transport = ScriptedTransport(data: { request in
            (Data("{\"memory\":\(record)}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let memory = try await client.getMemory(id: "m1", botId: "b1", adminToken: "tok")
        #expect(memory.id == "m1")
        #expect(memory.title == "Coffee order")

        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.url.path == "/v1/memory/m1")
        #expect(request.headers["X-Taps-Admin-Token"] == "tok")
        let query = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query == [URLQueryItem(name: "botId", value: "b1")])
    }

    @Test func createMemoryEncodesBodyWithAndWithoutExpiry() async throws {
        let record = memoryRecordJSON(id: "m9", confidence: "confirmed", origin: "user")
        let transport = ScriptedTransport(data: { request in
            (
                Data("{\"memory\":\(record)}".utf8),
                makeHTTPResponse(url: request.url, status: 201)
            )
        })
        let client = TapsClient(address: address, transport: transport)

        let plain = try await client.createMemory(
            MemoryCreate(
                botId: "b1",
                path: "world/lena",
                title: "Lena",
                body: "Allergic to hazelnuts.",
                expiresAt: nil
            ),
            adminToken: "tok"
        )
        let expiring = try await client.createMemory(
            MemoryCreate(
                botId: "b1",
                path: "workstreams/trip",
                title: "Trip",
                body: "Five days in Lisbon.",
                expiresAt: "2027-03-20"
            )
        )
        #expect(plain.id == "m9")
        #expect(expiring.id == "m9")

        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].method == "POST")
        #expect(requests[0].url.path == "/v1/memory")
        #expect(requests[0].headers["Content-Type"] == "application/json")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == "tok")
        let firstBody = try decodeJSONObject(requests[0].body)
        #expect(firstBody == [
            "botId": .string("b1"),
            "path": .string("world/lena"),
            "title": .string("Lena"),
            "body": .string("Allergic to hazelnuts."),
        ])
        let secondBody = try decodeJSONObject(requests[1].body)
        #expect(secondBody == [
            "botId": .string("b1"),
            "path": .string("workstreams/trip"),
            "title": .string("Trip"),
            "body": .string("Five days in Lisbon."),
            "expiresAt": .string("2027-03-20"),
        ])
    }

    @Test func updateMemorySendsOnlyChangedFields() async throws {
        let record = memoryRecordJSON(id: "m1", title: "New", expiresAt: nil)
        let transport = ScriptedTransport(data: { request in
            (Data("{\"memory\":\(record)}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        _ = try await client.updateMemory(
            id: "m1",
            botId: "b1",
            MemoryPatch(title: "New", expiresAt: .remove),
            adminToken: "tok"
        )
        _ = try await client.updateMemory(
            id: "m1",
            botId: "b1",
            MemoryPatch(body: "Updated", expiresAt: .set("2027-03-20"))
        )
        _ = try await client.updateMemory(
            id: "m1",
            botId: nil,
            MemoryPatch(expiresAt: .keep)
        )

        let requests = transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].method == "PATCH")
        #expect(requests[0].url.path == "/v1/memory/m1")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == "tok")
        let query = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query == [URLQueryItem(name: "botId", value: "b1")])
        let firstBody = try decodeJSONObject(requests[0].body)
        #expect(firstBody == [
            "title": .string("New"),
            "expiresAt": .null,
        ])
        let secondBody = try decodeJSONObject(requests[1].body)
        #expect(secondBody == [
            "body": .string("Updated"),
            "expiresAt": .string("2027-03-20"),
        ])
        let thirdBody = try decodeJSONObject(requests[2].body)
        #expect(thirdBody.isEmpty)
        #expect(requests[2].url.query == nil)
    }

    @Test func itemActionRequestsAndDelete204() async throws {
        let record = memoryRecordJSON()
        let transport = ScriptedTransport(data: { request in
            switch request.method {
            case "DELETE":
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            default:
                return (Data("{\"memory\":\(record)}".utf8), makeHTTPResponse(url: request.url))
            }
        })
        let client = TapsClient(address: address, transport: transport)

        _ = try await client.confirmMemory(id: "m1", botId: "b1", adminToken: "tok")
        _ = try await client.archiveMemory(id: "m1", botId: "b1", adminToken: "tok")
        _ = try await client.restoreMemory(id: "m1", botId: "b1", adminToken: "tok")
        try await client.deleteMemory(id: "m1", botId: "b1", adminToken: "tok")

        let requests = transport.requests
        #expect(requests.count == 4)
        let expected: [(String, String)] = [
            ("POST", "/v1/memory/m1/confirm"),
            ("POST", "/v1/memory/m1/archive"),
            ("POST", "/v1/memory/m1/restore"),
            ("DELETE", "/v1/memory/m1"),
        ]
        for (index, pair) in expected.enumerated() {
            let request = requests[index]
            #expect(request.method == pair.0)
            #expect(request.url.path == pair.1)
            #expect(request.headers["X-Taps-Admin-Token"] == "tok")
            #expect(request.body.isEmpty)
            let query = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(query == [URLQueryItem(name: "botId", value: "b1")])
        }
    }

    @Test func settingsRequestsAndUpdates() async throws {
        let botSettings = memorySettingsJSON(botId: "b1")
        let globalSettings = memorySettingsJSON(botId: nil)
        let transport = ScriptedTransport(data: { request in
            if request.method == "GET" {
                return (Data("{\"settings\":\(botSettings)}".utf8), makeHTTPResponse(url: request.url))
            }
            if request.url.query?.contains("botId=") == true {
                return (Data("{\"settings\":\(botSettings)}".utf8), makeHTTPResponse(url: request.url))
            }
            return (Data("{\"settings\":\(globalSettings)}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let settings = try await client.memorySettings(botId: "b1", adminToken: "tok")
        #expect(settings.scopeKey == "b1")
        #expect(settings.botId == "b1")
        #expect(settings.learningPaused == false)
        #expect(settings.allowSensitive == false)
        #expect(settings.memoryProvider == "openai")
        #expect(settings.memoryModel == "gpt-5")
        #expect(settings.generation == 2)
        #expect(settings.forgetGeneration == 3)
        let watermark = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        #expect(settings.learningWatermark == watermark)
        #expect(settings.updatedAt == updated)

        _ = try await client.updateMemorySettings(
            botId: nil,
            MemorySettingsPatch(
                learningPaused: .set(true),
                allowSensitive: .set(false),
                model: .set(provider: "openai", model: "gpt-5")
            ),
            adminToken: "tok"
        )
        _ = try await client.updateMemorySettings(
            botId: "b1",
            MemorySettingsPatch(learningPaused: .clear, model: .clear)
        )

        let requests = transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/memory/settings")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == "tok")
        let getQuery = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(getQuery == [URLQueryItem(name: "botId", value: "b1")])

        #expect(requests[1].method == "PATCH")
        #expect(requests[1].url.path == "/v1/memory/settings")
        #expect(requests[1].url.query == nil)
        #expect(requests[1].headers["X-Taps-Admin-Token"] == "tok")
        let firstBody = try decodeJSONObject(requests[1].body)
        #expect(firstBody == [
            "learningPaused": .bool(true),
            "allowSensitive": .bool(false),
            "memoryProvider": .string("openai"),
            "memoryModel": .string("gpt-5"),
        ])

        #expect(requests[2].method == "PATCH")
        let patchQuery = try #require(URLComponents(url: requests[2].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(patchQuery == [URLQueryItem(name: "botId", value: "b1")])
        let secondBody = try decodeJSONObject(requests[2].body)
        #expect(secondBody == [
            "learningPaused": .null,
            "memoryProvider": .null,
            "memoryModel": .null,
        ])
        #expect(try decodeJSONObject(try JSONEncoder().encode(MemorySettingsPatch())).isEmpty)
    }

    @Test func exportMemoriesReturnsBytesAndQuery() async throws {
        let bytes = Data("{\"version\":2,\"memories\":[]}".utf8)
        let transport = ScriptedTransport(data: { request in
            (bytes, makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let exported = try await client.exportMemories(
            botId: "b1",
            includeArchived: true,
            includeShared: true,
            adminToken: "tok"
        )
        let defaults = try await client.exportMemories()
        #expect(exported == bytes)
        #expect(defaults == bytes)

        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/memory/export")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == "tok")
        #expect(requests[0].body.isEmpty)
        let query = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query == [
            URLQueryItem(name: "botId", value: "b1"),
            URLQueryItem(name: "includeArchived", value: "true"),
            URLQueryItem(name: "includeShared", value: "true"),
        ])
        let defaultQuery = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(defaultQuery == [
            URLQueryItem(name: "includeArchived", value: "true"),
            URLQueryItem(name: "includeShared", value: "true"),
        ])
    }

    @Test func decodesAllEnumsProvenanceAndSharedMemories() throws {
        let origins: [(String, MemoryOrigin)] = [
            ("user", .user),
            ("tool", .tool),
            ("auto", .auto),
            ("import", .imported),
        ]
        for (raw, expected) in origins {
            let record = try decodeModel(
                MemoryRecord.self,
                from: memoryRecordJSON(origin: raw)
            )
            #expect(record.provenance.origin == expected)
        }
        #expect(MemoryOrigin.user.displayLabel == "You")
        #expect(MemoryOrigin.tool.displayLabel == "Taps, when you asked")
        #expect(MemoryOrigin.auto.displayLabel == "Taps, by itself")
        #expect(MemoryOrigin.imported.displayLabel == "Imported")

        let reasons: [(String, MemoryArchiveReason)] = [
            ("manual", .manual),
            ("expired", .expired),
            ("duplicate", .duplicate),
            ("superseded", .superseded),
            ("obsolete", .obsolete),
            ("contradicted", .contradicted),
            ("stale", .stale),
        ]
        for (raw, expected) in reasons {
            let record = try decodeModel(
                MemoryRecord.self,
                from: memoryRecordJSON(
                    status: "archived",
                    confidence: "inferred",
                    archivedAt: "2026-01-03T03:04:05Z",
                    archiveReason: raw
                )
            )
            #expect(record.status == .archived)
            #expect(record.confidence == .inferred)
            #expect(record.archiveReason == expected)
            #expect(record.isVisibleInArchive == !expected.isHiddenInArchive)
        }

        let shared = try decodeModel(
            MemoryRecord.self,
            from: memoryRecordJSON(botId: nil)
        )
        #expect(shared.isShared)
        #expect(shared.botId == nil)
        let scoped = try decodeModel(
            MemoryRecord.self,
            from: memoryRecordJSON(botId: "b1")
        )
        #expect(!scoped.isShared)
        #expect(scoped.botId == "b1")
        #expect(scoped.provenance.sourceChatId == "c1")
        #expect(scoped.provenance.sourceMessageId == "msg1")
        #expect(scoped.provenance.sourceQuote == "I like flat whites")
    }
}
