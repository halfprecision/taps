import Foundation
import Testing
@testable import TapsCore

struct TapsClientTests {
    private func clientError(
        address: ServerAddress,
        status: Int,
        body: Data,
        headers: [String: String] = [:]
    ) async -> TapsClientError? {
        let transport = ScriptedTransport(data: { request in
            (body, makeHTTPResponse(url: request.url, status: status, headers: headers))
        })
        let client = TapsClient(address: address, transport: transport)
        do {
            _ = try await client.bots()
            return nil
        } catch let error as TapsClientError {
            return error
        } catch {
            return nil
        }
    }

    @Test func healthAndProvidersRequestsAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { request in
            let json: String
            if request.url.path == "/health" {
                json = #"{"status":"ok","version":"0.0.1","uptimeSeconds":12}"#
            } else {
                json = #"{"providers":[{"id":"local"},{"id":"remote"}]}"#
            }
            return (Data(json.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let health = try await client.health()
        #expect(health == ServerHealth(status: "ok", version: "0.0.1", uptimeSeconds: 12))
        let providers = try await client.providers()
        #expect(providers == [Provider(id: "local"), Provider(id: "remote")])

        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/health")
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].headers["Content-Type"] == nil)
        #expect(requests[0].body.isEmpty)
        #expect(requests[0].timeoutInterval == 30)
        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/providers")
        #expect(requests[1].headers["Accept"] == "application/json")
        #expect(requests[1].body.isEmpty)
    }

    @Test func pageListRequestsAndQueryEncoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        let itemJSON = fixturePageItemJSON(
            id: "p1",
            botId: "b1",
            chatId: "c1",
            title: "Report",
            summary: "Summary",
            contentType: "json-blocks",
            version: 2
        )
        let transport = ScriptedTransport(data: { request in
            let json = "{\"pages\":[\(itemJSON)]}"
            return (Data(json.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let expected = fixturePageItem(
            id: "p1",
            botId: "b1",
            chatId: "c1",
            title: "Report",
            summary: "Summary",
            contentType: .jsonBlocks,
            version: 2,
            created: created.timeIntervalSince1970,
            updated: updated.timeIntervalSince1970
        )

        let plain = try await client.listPages()
        #expect(plain == [expected])
        let full = try await client.listPages(
            botId: "b1",
            chatId: "c 2",
            query: "hello world",
            limit: 10
        )
        #expect(full == [expected])
        let specialQuery = "a+b & c=d?#%é/"
        let special = try await client.listPages(query: specialQuery)
        #expect(special == [expected])

        let requests = transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/pages")
        #expect(requests[0].url.query == nil)
        #expect(requests[0].url.absoluteString == "http://example.test:8787/v1/pages")
        #expect(requests[0].body.isEmpty)

        #expect(requests[1].url.path == "/v1/pages")
        let fullQuery = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(fullQuery.count == 4)
        #expect(fullQuery[0].name == "botId")
        #expect(fullQuery[0].value == "b1")
        #expect(fullQuery[1].name == "chatId")
        #expect(fullQuery[1].value == "c 2")
        #expect(fullQuery[2].name == "q")
        #expect(fullQuery[2].value == "hello world")
        #expect(fullQuery[3].name == "limit")
        #expect(fullQuery[3].value == "10")
        #expect(requests[1].url.absoluteString.contains("hello%20world"))

        let specialURL = requests[2].url
        let components = try #require(URLComponents(url: specialURL, resolvingAgainstBaseURL: false))
        let encodedQuery = try #require(components.percentEncodedQuery)
        #expect(encodedQuery.contains("%2B"))
        #expect(encodedQuery.contains("%26"))
        #expect(encodedQuery.contains("%23"))
        #expect(encodedQuery.contains("%25"))
        #expect(!encodedQuery.contains("+"))
        #expect(!specialURL.absoluteString.contains("+"))
        let specialItems = try #require(components.queryItems)
        #expect(specialItems.count == 1)
        #expect(specialItems[0].name == "q")
        #expect(specialItems[0].value == specialQuery)
    }

    @Test func pageRecordRequestsAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        let recordJSON = fixturePageRecordJSON(
            id: "p1",
            botId: "b1",
            chatId: "c1",
            title: "Report",
            summary: "Summary",
            contentType: "markdown",
            version: 1,
            content: "Body"
        )
        let transport = ScriptedTransport(data: { request in
            switch request.method {
            case "GET", "PATCH":
                return (Data("{\"page\":\(recordJSON)}".utf8), makeHTTPResponse(url: request.url))
            case "POST":
                return (
                    Data("{\"page\":\(recordJSON)}".utf8),
                    makeHTTPResponse(url: request.url, status: 201)
                )
            case "DELETE":
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            default:
                return (Data("{}".utf8), makeHTTPResponse(url: request.url))
            }
        })
        let client = TapsClient(address: address, transport: transport)
        let expected = fixturePageRecord(
            id: "p1",
            botId: "b1",
            chatId: "c1",
            title: "Report",
            summary: "Summary",
            contentType: .markdown,
            version: 1,
            content: "Body",
            created: created.timeIntervalSince1970,
            updated: updated.timeIntervalSince1970
        )

        let record = try await client.getPage(id: "a/b c")
        #expect(record == expected)
        #expect(record.id == "p1")
        let createdRecord = try await client.createPage(
            PageCreate(botId: "b1", title: "Report", content: "Body")
        )
        #expect(createdRecord == expected)
        let patched = try await client.updatePage(id: "p1", PageUpdate(title: "Renamed"))
        #expect(patched == expected)
        let patchedWithVersion = try await client.updatePage(
            id: "p1",
            PageUpdate(summary: "New summary", content: "New body", expectedVersion: 2)
        )
        #expect(patchedWithVersion == expected)
        try await client.deletePage(id: "p1")

        let requests = transport.requests
        #expect(requests.count == 5)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.absoluteString == "http://example.test:8787/v1/pages/a%2Fb%20c")
        #expect(requests[0].body.isEmpty)

        #expect(requests[1].method == "POST")
        #expect(requests[1].url.path == "/v1/pages")
        #expect(requests[1].headers["Content-Type"] == "application/json")
        let createBody = try decodeJSONObject(requests[1].body)
        #expect(createBody == [
            "botId": .string("b1"),
            "title": .string("Report"),
            "content": .string("Body"),
        ])

        #expect(requests[2].method == "PATCH")
        #expect(requests[2].url.path == "/v1/pages/p1")
        #expect(requests[2].headers["Content-Type"] == "application/json")
        let updateBody = try decodeJSONObject(requests[2].body)
        #expect(updateBody == ["title": .string("Renamed")])

        #expect(requests[3].method == "PATCH")
        #expect(requests[3].url.path == "/v1/pages/p1")
        let updateWithVersionBody = try decodeJSONObject(requests[3].body)
        #expect(updateWithVersionBody == [
            "summary": .string("New summary"),
            "content": .string("New body"),
            "expectedVersion": .number(2),
        ])

        #expect(requests[4].method == "DELETE")
        #expect(requests[4].url.path == "/v1/pages/p1")
        #expect(requests[4].body.isEmpty)
        #expect(requests[4].headers["Content-Type"] == nil)
    }

    @Test func pageErrorResponsesAndUnreachable() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { request in
            switch (request.method, request.url.path) {
            case ("GET", "/v1/pages/missing"):
                return (
                    Data(#"{"error":"not_found","message":"Not found."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 404)
                )
            case ("PATCH", "/v1/pages/p1"):
                return (
                    Data(#"{"error":"version_conflict","message":"The page is at version 3, not 2."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 409)
                )
            case ("POST", "/v1/pages"):
                return (
                    Data(#"{"error":"invalid_request","message":"Bad field."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 400)
                )
            default:
                return (Data("{}".utf8), makeHTTPResponse(url: request.url))
            }
        })
        let client = TapsClient(address: address, transport: transport)

        do {
            _ = try await client.getPage(id: "missing")
            Issue.record("Expected a 404 error")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "Not found."))
        }

        do {
            _ = try await client.updatePage(
                id: "p1",
                PageUpdate(title: "New", expectedVersion: 2)
            )
            Issue.record("Expected a version conflict")
        } catch let error as TapsClientError {
            #expect(error == .server(
                status: 409,
                code: "version_conflict",
                message: "The page is at version 3, not 2."
            ))
        }

        do {
            _ = try await client.createPage(
                PageCreate(botId: "b1", title: "Title", content: "Body")
            )
            Issue.record("Expected a 400 error")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 400, code: "invalid_request", message: "Bad field."))
        }

        let offline = ScriptedTransport(data: { _ in
            throw URLError(.cannotConnectToHost)
        })
        let offlineClient = TapsClient(address: address, transport: offline)
        do {
            _ = try await offlineClient.listPages()
            Issue.record("Expected an unreachable error")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(.cannotConnectToHost))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func pageRevisionRequestsAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        let revisionItemJSON = fixturePageRevisionItemJSON(
            pageId: "p1",
            version: 3,
            title: "Old",
            summary: "Old summary",
            contentType: "json-blocks",
            author: "assistant"
        )
        let revisionJSON = fixturePageRevisionJSON(
            pageId: "p1",
            version: 3,
            title: "Old",
            summary: "Old summary",
            contentType: "json-blocks",
            author: "assistant",
            content: "old content"
        )
        let transport = ScriptedTransport(data: { request in
            if request.url.path.hasSuffix("/revisions/3") {
                let json = "{\"revision\":\(revisionJSON)}"
                return (Data(json.utf8), makeHTTPResponse(url: request.url))
            }
            let json = "{\"revisions\":[\(revisionItemJSON)]}"
            return (Data(json.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let expectedItem = fixturePageRevisionItem(
            pageId: "p1",
            version: 3,
            title: "Old",
            summary: "Old summary",
            contentType: .jsonBlocks,
            author: .assistant,
            created: created.timeIntervalSince1970
        )

        let all = try await client.listPageRevisions(pageId: "p1")
        #expect(all == [expectedItem])
        let paged = try await client.listPageRevisions(pageId: "p1", limit: 10, before: 20)
        #expect(paged == [expectedItem])
        let revision = try await client.getPageRevision(pageId: "p1", version: 3)
        #expect(revision == fixturePageRevision(
            pageId: "p1",
            version: 3,
            title: "Old",
            summary: "Old summary",
            contentType: .jsonBlocks,
            author: .assistant,
            content: "old content",
            created: created.timeIntervalSince1970
        ))

        let requests = transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/pages/p1/revisions")
        #expect(requests[0].url.query == nil)
        #expect(requests[0].body.isEmpty)

        #expect(requests[1].url.path == "/v1/pages/p1/revisions")
        let query = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.count == 2)
        #expect(query[0].name == "limit")
        #expect(query[0].value == "10")
        #expect(query[1].name == "before")
        #expect(query[1].value == "20")

        #expect(requests[2].method == "GET")
        #expect(requests[2].url.path == "/v1/pages/p1/revisions/3")
        #expect(requests[2].url.query == nil)
        #expect(requests[2].body.isEmpty)
    }

    @Test func botRequestsAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let botJSON = """
        {"id":"b1","name":"Taps","instructions":"i","provider":"local","model":"m1","createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let transport = ScriptedTransport(data: { request in
            let json: String
            switch (request.method, request.url.path) {
            case ("GET", "/v1/bots"):
                json = "{\"bots\":[\(botJSON)]}"
            case ("GET", "/v1/bots/b1"):
                json = "{\"bot\":\(botJSON)}"
            case ("POST", "/v1/bots"), ("PATCH", "/v1/bots/b1"):
                json = "{\"bot\":\(botJSON)}"
            default:
                json = "{}"
            }
            let status = request.method == "POST" ? 201 : 200
            return (Data(json.utf8), makeHTTPResponse(url: request.url, status: status))
        })
        let client = TapsClient(address: address, transport: transport)
        let date = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let expectedBot = Bot(
            id: "b1",
            name: "Taps",
            instructions: "i",
            provider: "local",
            model: "m1",
            createdAt: date,
            updatedAt: date
        )

        let bots = try await client.bots()
        #expect(bots == [expectedBot])
        let bot = try await client.bot(id: "b1")
        #expect(bot == expectedBot)
        let created = try await client.createBot(
            name: "Taps",
            instructions: "i",
            provider: "local",
            model: "m1"
        )
        #expect(created == expectedBot)
        let updated = try await client.updateBot(id: "b1", BotPatch(name: "New", model: "m2"))
        #expect(updated == expectedBot)

        let requests = transport.requests
        #expect(requests.count == 4)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/bots")
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].body.isEmpty)

        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/bots/b1")
        #expect(requests[1].body.isEmpty)

        #expect(requests[2].method == "POST")
        #expect(requests[2].url.path == "/v1/bots")
        #expect(requests[2].headers["Content-Type"] == "application/json")
        let createBody = try decodeJSONObject(requests[2].body)
        #expect(createBody == [
            "name": .string("Taps"),
            "instructions": .string("i"),
            "provider": .string("local"),
            "model": .string("m1"),
        ])

        #expect(requests[3].method == "PATCH")
        #expect(requests[3].url.path == "/v1/bots/b1")
        #expect(requests[3].headers["Content-Type"] == "application/json")
        let patchBody = try decodeJSONObject(requests[3].body)
        #expect(patchBody == [
            "name": .string("New"),
            "model": .string("m2"),
        ])
    }

    @Test func botPatchOmitsNilFields() throws {
        let empty = try JSONEncoder().encode(BotPatch())
        let emptyObject = try decodeJSONObject(empty)
        #expect(emptyObject.isEmpty)
        let patch = BotPatch(instructions: "Do it", provider: "remote")
        let patchData = try JSONEncoder().encode(patch)
        let decoded = try decodeJSONObject(patchData)
        #expect(decoded == [
            "instructions": .string("Do it"),
            "provider": .string("remote"),
        ])
    }

    @Test func chatRequestsAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let chatJSON = """
        {"id":"c1","botId":"b1","title":"Main chat","createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let transport = ScriptedTransport(data: { request in
            let json: String
            if request.method == "GET", request.url.path == "/v1/chats" {
                json = "{\"chats\":[\(chatJSON)]}"
            } else {
                json = "{\"chat\":\(chatJSON)}"
            }
            return (Data(json.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let date = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let expectedChat = Chat(
            id: "c1",
            botId: "b1",
            title: "Main chat",
            createdAt: date,
            updatedAt: date
        )

        let allChats = try await client.chats()
        #expect(allChats == [expectedChat])
        let botChats = try await client.chats(botId: "b 1")
        #expect(botChats == [expectedChat])
        let chat = try await client.chat(id: "c1")
        #expect(chat == expectedChat)
        let created = try await client.createChat(botId: "b1", title: "Main chat")
        #expect(created == expectedChat)
        let renamed = try await client.renameChat(id: "c1", title: "Renamed")
        #expect(renamed == expectedChat)

        let requests = transport.requests
        #expect(requests.count == 5)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/chats")
        #expect(requests[0].url.query == nil)

        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/chats")
        let botQuery = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(botQuery.count == 1)
        #expect(botQuery[0].name == "botId")
        #expect(botQuery[0].value == "b 1")

        #expect(requests[2].method == "GET")
        #expect(requests[2].url.path == "/v1/chats/c1")
        #expect(requests[2].body.isEmpty)

        #expect(requests[3].method == "POST")
        #expect(requests[3].url.path == "/v1/chats")
        #expect(requests[3].headers["Content-Type"] == "application/json")
        let createChatBody = try decodeJSONObject(requests[3].body)
        #expect(createChatBody == [
            "botId": .string("b1"),
            "title": .string("Main chat"),
        ])

        #expect(requests[4].method == "PATCH")
        #expect(requests[4].url.path == "/v1/chats/c1")
        let renameChatBody = try decodeJSONObject(requests[4].body)
        #expect(renameChatBody == ["title": .string("Renamed")])
    }

    @Test func messagesRequestsAndPaging() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let messageJSON = """
        {"id":"m1","chatId":"c1","turnId":"t1","seq":1,"role":"user","status":"complete","blocks":[{"type":"text","text":"Hi"}],"createdAt":"2026-01-02T03:04:05Z","completedAt":null}
        """
        let transport = ScriptedTransport(data: { request in
            let json = "{\"messages\":[\(messageJSON)],\"nextBefore\":42}"
            return (Data(json.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let firstPage = try await client.messages(chatId: "c1")
        #expect(firstPage.nextBefore == 42)
        #expect(firstPage.messages.count == 1)
        #expect(firstPage.messages.first?.id == "m1")
        #expect(firstPage.messages.first?.role == .user)
        #expect(firstPage.messages.first?.text == "Hi")

        let secondPage = try await client.messages(chatId: "c1", limit: 10, before: 20)
        #expect(secondPage.messages.count == 1)

        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/chats/c1/messages")
        let firstQuery = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(firstQuery.count == 1)
        #expect(firstQuery[0].name == "limit")
        #expect(firstQuery[0].value == "50")

        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/chats/c1/messages")
        let secondQuery = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(secondQuery.count == 2)
        #expect(secondQuery[0].name == "limit")
        #expect(secondQuery[0].value == "10")
        #expect(secondQuery[1].name == "before")
        #expect(secondQuery[1].value == "20")
    }

    @Test func pathPrefixIsKeptAndIDsAreEscaped() async throws {
        let address = try ServerAddress("http://example.test:8787/api")
        let botJSON = """
        {"id":"x","name":"n","instructions":"","provider":"p","model":"m","createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let transport = ScriptedTransport(data: { request in
            (Data("{\"bot\":\(botJSON)}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        _ = try await client.bot(id: "a/b c")
        let url = try #require(transport.requests.first?.url)
        #expect(url.absoluteString == "http://example.test:8787/api/v1/bots/a%2Fb%20c")
    }

    @Test func mapsHTTPErrorResponses() async throws {
        let address = try ServerAddress("http://example.test:8787")

        let badRequest = await clientError(
            address: address,
            status: 400,
            body: Data(#"{"error":"invalid_request","message":"Bad."}"#.utf8)
        )
        #expect(badRequest == TapsClientError.server(status: 400, code: "invalid_request", message: "Bad."))

        let notFound = await clientError(
            address: address,
            status: 404,
            body: Data(#"{"error":"not_found","message":"Not found."}"#.utf8)
        )
        #expect(notFound == TapsClientError.server(status: 404, code: "not_found", message: "Not found."))

        let conflict = await clientError(
            address: address,
            status: 409,
            body: Data(#"{"error":"turn_in_progress","message":"A turn is running."}"#.utf8)
        )
        #expect(conflict == TapsClientError.turnInProgress)

        let otherConflict = await clientError(
            address: address,
            status: 409,
            body: Data(#"{"error":"shutting_down","message":"Busy."}"#.utf8)
        )
        #expect(otherConflict == TapsClientError.server(status: 409, code: "shutting_down", message: "Busy."))

        let tooLarge = await clientError(address: address, status: 413, body: Data())
        #expect(tooLarge == TapsClientError.server(status: 413, code: nil, message: nil))

        let gateway = await clientError(
            address: address,
            status: 502,
            body: Data("<html>Bad Gateway</html>".utf8)
        )
        #expect(gateway == TapsClientError.server(status: 502, code: nil, message: nil))

        let malformed = await clientError(
            address: address,
            status: 200,
            body: Data("not json".utf8)
        )
        if let malformed, case .invalidResponse = malformed {
            // Expected.
        } else {
            Issue.record("Expected invalidResponse, got \(String(describing: malformed))")
        }
    }

    @Test func mapsTransportErrors() async throws {
        let address = try ServerAddress("http://example.test:8787")

        let offlineTransport = ScriptedTransport(data: { _ in
            throw URLError(.cannotConnectToHost)
        })
        let offlineClient = TapsClient(address: address, transport: offlineTransport)
        do {
            _ = try await offlineClient.bots()
            Issue.record("Expected offline error")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(.cannotConnectToHost))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let cancelledTransport = ScriptedTransport(data: { _ in
            throw URLError(.cancelled)
        })
        let cancelledClient = TapsClient(address: address, transport: cancelledTransport)
        do {
            _ = try await cancelledClient.bots()
            Issue.record("Expected cancellation error")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func providerManagementRequestsAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let providerJSON = """
        {"id":"my-api","name":"My API","kind":"chat-completions","available":true,"source":"managed","enabled":true,"baseUrl":"https://api.example.com/v1","hasApiKey":true,"apiKeyPreview":"abc...wxyz","defaultModel":"m1"}
        """
        let listingJSON = """
        {"providers":[\(providerJSON)],"canManageProviders":true,"requiresAdminToken":true,"cliProviders":[{"kind":"codex-cli","name":"Codex","available":true}]}
        """
        let transport = ScriptedTransport(data: { request in
            switch (request.method, request.url.path) {
            case ("GET", "/v1/providers"):
                return (Data(listingJSON.utf8), makeHTTPResponse(url: request.url))
            case ("POST", "/v1/providers"):
                return (
                    Data("{\"provider\":\(providerJSON)}".utf8),
                    makeHTTPResponse(url: request.url, status: 201)
                )
            case ("PATCH", "/v1/providers/my-api"):
                return (Data("{\"provider\":\(providerJSON)}".utf8), makeHTTPResponse(url: request.url))
            case ("DELETE", "/v1/providers/my-api"):
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            default:
                return (Data("{}".utf8), makeHTTPResponse(url: request.url))
            }
        })
        let client = TapsClient(address: address, transport: transport)

        let listing = try await client.providerListing()
        #expect(listing.providers.map(\.id) == ["my-api"])
        #expect(listing.canManageProviders)
        #expect(listing.requiresAdminToken)
        #expect(listing.supportsManagement)
        #expect(listing.commandProviders == [
            CommandProvider(kind: "codex-cli", name: "Codex", available: true),
        ])

        let created = try await client.createProvider(
            ProviderCreate(
                kind: "chat-completions",
                name: "My API",
                baseUrl: "https://api.example.com/v1",
                apiKey: "key-value",
                defaultModel: "m1"
            ),
            adminToken: "secret-token"
        )
        #expect(created.id == "my-api")
        #expect(created.displayName == "My API")
        #expect(created.isManaged)

        let fakeKey = "sk-" + String(repeating: "test-", count: 4) + "9f2a"
        let updated = try await client.updateProvider(
            id: "my-api",
            ProviderPatch(name: "New", apiKey: .set(fakeKey), defaultModel: .remove),
            adminToken: nil
        )
        #expect(updated.id == "my-api")

        try await client.deleteProvider(id: "my-api", adminToken: "delete-token")

        let requests = transport.requests
        #expect(requests.count == 4)

        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/providers")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == nil)
        #expect(requests[0].body.isEmpty)

        #expect(requests[1].method == "POST")
        #expect(requests[1].url.path == "/v1/providers")
        #expect(requests[1].headers["X-Taps-Admin-Token"] == "secret-token")
        #expect(requests[1].headers["Content-Type"] == "application/json")
        let createBody = try decodeJSONObject(requests[1].body)
        #expect(createBody == [
            "kind": .string("chat-completions"),
            "name": .string("My API"),
            "baseUrl": .string("https://api.example.com/v1"),
            "apiKey": .string("key-value"),
            "defaultModel": .string("m1"),
        ])

        #expect(requests[2].method == "PATCH")
        #expect(requests[2].url.path == "/v1/providers/my-api")
        #expect(requests[2].headers["X-Taps-Admin-Token"] == nil)
        #expect(requests[2].headers["Content-Type"] == "application/json")
        let patchBody = try decodeJSONObject(requests[2].body)
        #expect(patchBody == [
            "name": .string("New"),
            "apiKey": .string(fakeKey),
            "defaultModel": .null,
        ])

        #expect(requests[3].method == "DELETE")
        #expect(requests[3].url.path == "/v1/providers/my-api")
        #expect(requests[3].headers["X-Taps-Admin-Token"] == "delete-token")
        #expect(requests[3].body.isEmpty)
        #expect(requests[3].headers["Content-Type"] == nil)
    }
}
