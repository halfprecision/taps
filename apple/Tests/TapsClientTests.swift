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

    @Test func detectedProvidersAndProviderCheckRequests() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let detectedJSON = """
        {"detected":[{"id":"claude","kind":"claude-cli","preset":null,"name":"Claude","baseUrl":null,"state":"ready","reason":null,"message":null,"models":[{"id":"sonnet","name":"Sonnet"}],"suggestedModel":"sonnet","providerId":"claude-1"}]}
        """
        let passedJSON = """
        {"ok":true,"keyVerified":true,"reply":"not_tested","models":[{"id":"m1","name":"Model One"}],"suggestedModel":"m1","modelsTruncated":false}
        """
        let transport = ScriptedTransport(data: { request in
            if request.url.path == "/v1/providers/detected" {
                return (Data(detectedJSON.utf8), makeHTTPResponse(url: request.url))
            }
            return (Data(passedJSON.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let detected = try await client.detectedProviders()
        #expect(detected == [
            DetectedProvider(
                id: "claude",
                kind: "claude-cli",
                name: "Claude",
                state: .ready,
                models: [ProviderModelInfo(id: "sonnet", name: "Sonnet")],
                suggestedModel: "sonnet",
                providerId: "claude-1"
            ),
        ])

        let expectedResult = ProviderCheckResult(
            keyVerified: true,
            replied: false,
            models: [ProviderModelInfo(id: "m1", name: "Model One")],
            suggestedModel: "m1"
        )
        let first = try await client.checkProvider(ProviderCheck(
            kind: "chat-completions",
            baseUrl: "https://api.example.com/v1",
            model: "m1",
            apiKey: .set("value-one")
        ))
        #expect(first == .passed(expectedResult))
        let second = try await client.checkProvider(
            ProviderCheck(providerId: "api", model: "m1"),
            adminToken: "admin-secret"
        )
        #expect(second == .passed(expectedResult))

        let requests = transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/providers/detected")
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == nil)
        #expect(requests[0].body.isEmpty)
        #expect(requests[0].timeoutInterval == 30)

        #expect(requests[1].method == "POST")
        #expect(requests[1].url.path == "/v1/providers/test")
        #expect(requests[1].headers["Content-Type"] == "application/json")
        #expect(requests[1].headers["Accept"] == "application/json")
        #expect(requests[1].headers["X-Taps-Admin-Token"] == nil)
        #expect(requests[1].timeoutInterval == 60)
        let firstBody = try decodeJSONObject(requests[1].body)
        #expect(firstBody == [
            "kind": .string("chat-completions"),
            "baseUrl": .string("https://api.example.com/v1"),
            "model": .string("m1"),
            "apiKey": .string("value-one"),
        ])

        #expect(requests[2].method == "POST")
        #expect(requests[2].url.path == "/v1/providers/test")
        #expect(requests[2].headers["X-Taps-Admin-Token"] == "admin-secret")
        #expect(requests[2].timeoutInterval == 60)
        let secondBody = try decodeJSONObject(requests[2].body)
        #expect(secondBody == [
            "providerId": .string("api"),
            "model": .string("m1"),
        ])
    }

    private func expectedMultipart(
        boundary: String,
        filename: String,
        mimeType: String,
        data: Data,
        chatId: String? = nil
    ) -> Data {
        var body = Data()
        if let chatId {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data(
                "Content-Disposition: form-data; name=\"chatId\"\r\n\r\n".utf8
            ))
            body.append(Data(chatId.utf8))
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data(
            "Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8
        ))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    private func boundary(for request: RecordedRequest) throws -> String {
        let contentType = try #require(request.headers["Content-Type"])
        let prefix = "multipart/form-data; boundary="
        #expect(contentType.hasPrefix(prefix))
        let boundary = String(contentType.dropFirst(prefix.count))
        #expect(boundary.hasPrefix("taps-"))
        #expect(UUID(uuidString: String(boundary.dropFirst("taps-".count))) != nil)
        return boundary
    }

    private func uploadError(
        address: ServerAddress,
        status: Int,
        body: Data
    ) async -> TapsClientError? {
        let transport = ScriptedTransport(data: { request in
            (body, makeHTTPResponse(url: request.url, status: status))
        })
        let client = TapsClient(address: address, transport: transport)
        do {
            _ = try await client.uploadAttachment(
                filename: "notes.txt",
                mimeType: "text/plain",
                data: Data([1, 2, 3])
            )
            return nil
        } catch let error as TapsClientError {
            return error
        } catch {
            return nil
        }
    }

    @Test func uploadAttachmentSendsMultipartExactBytes() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let attachmentJSON = """
        {"id":"a1","chatId":"c1","messageId":null,"filename":"cat.png","mimeType":"image/png","sizeBytes":3,"sha256":"abc","createdAt":"2026-01-02T03:04:05Z"}
        """
        let transport = ScriptedTransport(data: { request in
            (
                Data("{\"attachment\":\(attachmentJSON)}".utf8),
                makeHTTPResponse(url: request.url, status: 201)
            )
        })
        let client = TapsClient(address: address, transport: transport)
        let bytes = Data([0x01, 0x02, 0x03])
        let created = try await client.uploadAttachment(
            filename: "cat.png",
            mimeType: "image/png",
            data: bytes
        )
        let createdDate = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        #expect(created == TapsCore.Attachment(
            id: "a1",
            chatId: "c1",
            messageId: nil,
            filename: "cat.png",
            mimeType: "image/png",
            sizeBytes: 3,
            sha256: "abc",
            createdAt: createdDate
        ))

        let withChat = try await client.uploadAttachment(
            filename: "cat.png",
            mimeType: "image/png",
            data: bytes,
            chatId: "c1"
        )
        #expect(withChat.id == "a1")

        let requests = transport.requests
        #expect(requests.count == 2)
        let first = requests[0]
        #expect(first.method == "POST")
        #expect(first.url.path == "/v1/attachments")
        #expect(first.headers["Accept"] == "application/json")
        #expect(first.timeoutInterval == 120)
        let firstBoundary = try boundary(for: first)
        #expect(first.body == expectedMultipart(
            boundary: firstBoundary,
            filename: "cat.png",
            mimeType: "image/png",
            data: bytes
        ))
        #expect(first.body.starts(with: Data("--\(firstBoundary)\r\n".utf8)))

        let second = requests[1]
        #expect(second.method == "POST")
        #expect(second.url.path == "/v1/attachments")
        #expect(second.headers["Accept"] == "application/json")
        #expect(second.timeoutInterval == 120)
        let secondBoundary = try boundary(for: second)
        #expect(secondBoundary != firstBoundary)
        #expect(second.body == expectedMultipart(
            boundary: secondBoundary,
            filename: "cat.png",
            mimeType: "image/png",
            data: bytes,
            chatId: "c1"
        ))
        #expect(second.body.starts(with: Data("--\(secondBoundary)\r\n".utf8)))
    }

    @Test func uploadAttachmentEscapesFilenameAndRejectsBadMimeType() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let attachmentJSON = """
        {"id":"a1","chatId":null,"messageId":null,"filename":"file","mimeType":"application/octet-stream","sizeBytes":1,"sha256":"abc","createdAt":"2026-01-02T03:04:05Z"}
        """
        let transport = ScriptedTransport(data: { request in
            (
                Data("{\"attachment\":\(attachmentJSON)}".utf8),
                makeHTTPResponse(url: request.url, status: 201)
            )
        })
        let client = TapsClient(address: address, transport: transport)
        _ = try await client.uploadAttachment(
            filename: "a\"b\r\nc.png",
            mimeType: "image/png; charset=utf-8",
            data: Data([1])
        )
        _ = try await client.uploadAttachment(
            filename: "x.bin",
            mimeType: "image/png \u{1F600}",
            data: Data([2])
        )
        let requests = transport.requests
        #expect(requests.count == 2)
        let firstBody = String(decoding: requests[0].body, as: UTF8.self)
        #expect(firstBody.contains("filename=\"a%22b%0D%0Ac.png\""))
        #expect(firstBody.contains("Content-Type: image/png; charset=utf-8\r\n\r\n"))
        #expect(!firstBody.contains("filename=\"a\"b"))
        let secondBody = String(decoding: requests[1].body, as: UTF8.self)
        #expect(secondBody.contains("Content-Type: application/octet-stream\r\n\r\n"))
    }

    @Test func uploadAttachmentMapsErrorStatuses() async throws {
        let address = try ServerAddress("http://example.test:8787")

        let refused = await uploadError(
            address: address,
            status: 413,
            body: Data(#"{"error":"payload_too_large","message":"Too big."}"#.utf8)
        )
        #expect(refused == TapsClientError.server(
            status: 413,
            code: "payload_too_large",
            message: "Too big."
        ))

        let bad = await uploadError(
            address: address,
            status: 400,
            body: Data(#"{"error":"invalid_request","message":"Bad."}"#.utf8)
        )
        #expect(bad == TapsClientError.server(
            status: 400,
            code: "invalid_request",
            message: "Bad."
        ))

        let missing = await uploadError(
            address: address,
            status: 404,
            body: Data(#"{"error":"not_found","message":"Not found."}"#.utf8)
        )
        #expect(missing == TapsClientError.server(
            status: 404,
            code: "not_found",
            message: "Not found."
        ))
    }

    @Test func uploadAttachmentRefusesOversizedDataLocally() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { request in
            (Data(), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let data = Data(repeating: 0, count: AttachmentDraft.maxBytes + 1)
        do {
            _ = try await client.uploadAttachment(
                filename: "big.bin",
                mimeType: "application/octet-stream",
                data: data
            )
            Issue.record("Expected attachmentTooLarge")
        } catch let error as TapsClientError {
            #expect(error == .attachmentTooLarge(limitBytes: AttachmentDraft.maxBytes))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func attachmentDownloadDeleteAndURL() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bytes = Data([9, 8, 7])
        let transport = ScriptedTransport(data: { request in
            switch (request.method, request.url.path) {
            case ("GET", "/v1/attachments/a1"):
                return (bytes, makeHTTPResponse(url: request.url))
            case ("DELETE", "/v1/attachments/a1"):
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            case ("GET", "/v1/attachments/missing"):
                return (
                    Data(#"{"error":"not_found","message":"Not found."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 404)
                )
            case ("DELETE", "/v1/attachments/missing"):
                return (
                    Data(#"{"error":"not_found","message":"Not found."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 404)
                )
            case ("DELETE", "/v1/attachments/used"):
                return (
                    Data(#"{"error":"attachment_in_use","message":"The attachment belongs to a message."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 409)
                )
            default:
                return (Data(), makeHTTPResponse(url: request.url))
            }
        })
        let client = TapsClient(address: address, transport: transport)

        let downloaded = try await client.downloadAttachment(id: "a1")
        #expect(downloaded == bytes)
        #expect(
            client.attachmentURL(id: "a b").absoluteString
                == "http://example.test:8787/v1/attachments/a%20b"
        )
        try await client.deleteAttachment(id: "a1")

        do {
            _ = try await client.downloadAttachment(id: "missing")
            Issue.record("Expected 404")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "Not found."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            try await client.deleteAttachment(id: "missing")
            Issue.record("Expected 404")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "Not found."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            try await client.deleteAttachment(id: "used")
            Issue.record("Expected attachment_in_use")
        } catch let error as TapsClientError {
            #expect(error == .server(
                status: 409,
                code: "attachment_in_use",
                message: "The attachment belongs to a message."
            ))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let requests = transport.requests
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/attachments/a1")
        #expect(requests[0].headers["Accept"] == "*/*")
        #expect(requests[0].timeoutInterval == 120)
        #expect(requests[0].headers["Content-Type"] == nil)
        #expect(requests[1].method == "DELETE")
        #expect(requests[1].url.path == "/v1/attachments/a1")
        #expect(requests[1].body.isEmpty)
        #expect(requests[1].headers["Content-Type"] == nil)
    }

    @Test func sendMessageBodyIncludesAttachmentsOnlyWhenPresent() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let completed = "id: 1\nevent: turn.completed\ndata: {\"type\":\"turn.completed\",\"turnId\":\"t1\"}\n\n"
        let transport = ScriptedTransport(stream: { request in
            makeStreamingResponse(url: request.url, chunks: [Data(completed.utf8)])
        })
        let client = TapsClient(address: address, transport: transport)
        _ = try await client.sendMessage(
            chatId: "c1",
            text: "  Hi  ",
            attachmentIds: ["a1", "a2"]
        )
        _ = try await client.sendMessage(
            chatId: "c1",
            text: "   ",
            attachmentIds: ["a1"]
        )
        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].headers["X-Taps-Disconnect-Grace"] == "1")
        #expect(requests[1].headers["X-Taps-Disconnect-Grace"] == "1")
        let withText = try decodeJSONObject(requests[0].body)
        #expect(withText == [
            "text": .string("  Hi  "),
            "attachmentIds": .array([.string("a1"), .string("a2")]),
        ])
        let blankText = try decodeJSONObject(requests[1].body)
        #expect(blankText == [
            "attachmentIds": .array([.string("a1")]),
        ])
    }

    @Test func cancelTurnSendsPostToTurnCancelEndpoint() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { request in
            (Data(), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        try await client.cancelTurn(id: "t1")
        let requests = transport.requests
        #expect(requests.count == 1)
        #expect(requests[0].method == "POST")
        #expect(requests[0].url.path == "/v1/turns/t1/cancel")
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].body.isEmpty)
    }

    @Test func taskModelsDecodeListItemsRecordsEventsAndUnknowns() throws {
        let withValuesJSON = fixtureTaskJSON(
            id: "t2",
            botId: "b1",
            chatId: "c1",
            title: "Work",
            status: "waiting_approval",
            summary: "Summary",
            error: TaskFailure(code: "provider_error", message: "Boom"),
            createdAt: "2026-01-02T03:04:05.123Z",
            updatedAt: "2026-01-02T03:04:06Z",
            startedAt: "2026-01-02T03:04:05.500Z",
            completedAt: "2026-01-02T03:04:07Z"
        )
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.123Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        let started = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.500Z")
        let completed = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:07Z")
        let withValues = try decodeModel(TaskListItem.self, from: withValuesJSON)
        #expect(withValues == TaskListItem(
            id: "t2",
            botId: "b1",
            chatId: "c1",
            title: "Work",
            status: .waitingApproval,
            summary: "Summary",
            error: TaskFailure(code: "provider_error", message: "Boom"),
            createdAt: created,
            updatedAt: updated,
            startedAt: started,
            completedAt: completed
        ))

        let withNulls = try decodeModel(TaskListItem.self, from: fixtureTaskJSON())
        #expect(withNulls == fixtureTask())
        #expect(withNulls.chatId == nil)
        #expect(withNulls.summary == nil)
        #expect(withNulls.error == nil)
        #expect(withNulls.startedAt == nil)
        #expect(withNulls.completedAt == nil)

        let unknownStatus = try decodeModel(TaskStatus.self, from: #""paused""#)
        #expect(unknownStatus == .unknown)
        #expect(!unknownStatus.isFinished)
        #expect(TaskStatus.completed.isFinished)
        #expect(TaskStatus.failed.isFinished)
        #expect(TaskStatus.canceled.isFinished)
        #expect(!TaskStatus.queued.isFinished)
        #expect(!TaskStatus.running.isFinished)
        #expect(!TaskStatus.waitingApproval.isFinished)

        let recordJSON = fixtureTaskRecordJSON(
            id: "t1",
            status: "completed",
            prompt: "Do it",
            result: "Done"
        )
        let record = try decodeModel(TaskRecord.self, from: recordJSON)
        #expect(record.item == fixtureTask(id: "t1", status: .completed))
        #expect(record.prompt == "Do it")
        #expect(record.result == "Done")
        #expect(record.id == "t1")

        let nullResult = try decodeModel(TaskRecord.self, from: fixtureTaskRecordJSON(result: nil))
        #expect(nullResult.result == nil)

        let eventJSON = fixtureTaskEventJSON(
            id: 3,
            taskId: "t1",
            type: "progress",
            message: "Working"
        )
        let event = try decodeModel(TaskEventRecord.self, from: eventJSON)
        #expect(event == fixtureTaskEvent(
            id: 3,
            taskId: "t1",
            kind: .progress,
            message: "Working"
        ))
        let unknownEvent = try decodeModel(
            TaskEventRecord.self,
            from: fixtureTaskEventJSON(id: 4, taskId: "t1", type: "future", message: "Hm")
        )
        #expect(unknownEvent.kind == .unknown)
        #expect(unknownEvent.id == 4)

        let detailJSON = "{\"task\":\(recordJSON),\"events\":[\(eventJSON)]}"
        let detail = try decodeModel(TaskDetail.self, from: detailJSON)
        #expect(detail.task == record)
        #expect(detail.events == [event])
    }

    @Test func taskRequestsQueriesCreateCancelAndStreams() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let recordJSON = fixtureTaskRecordJSON(id: "t1", status: "queued")
        let detailJSON = "{\"task\":\(recordJSON),\"events\":[]}"
        let transport = ScriptedTransport(
            data: { request in
                switch (request.method, request.url.path) {
                case ("GET", "/v1/tasks"):
                    return (
                        Data("{\"tasks\":[\(fixtureTaskJSON())]}".utf8),
                        makeHTTPResponse(url: request.url)
                    )
                case ("GET", "/v1/tasks/t1"):
                    return (Data(detailJSON.utf8), makeHTTPResponse(url: request.url))
                case ("POST", "/v1/tasks"):
                    return (
                        Data("{\"task\":\(recordJSON)}".utf8),
                        makeHTTPResponse(url: request.url, status: 201)
                    )
                case ("POST", "/v1/tasks/t1/cancel"):
                    return (
                        Data("{\"task\":\(recordJSON)}".utf8),
                        makeHTTPResponse(url: request.url)
                    )
                default:
                    return (Data("{}".utf8), makeHTTPResponse(url: request.url))
                }
            },
            stream: { request in
                return makeStreamingResponse(
                    url: request.url,
                    chunks: [taskCompletedSSE(taskJSON: fixtureTaskJSON(status: "completed"))]
                )
            }
        )
        let client = TapsClient(address: address, transport: transport)

        let unfiltered = try await client.listTasks()
        #expect(unfiltered == [fixtureTask()])
        let filtered = try await client.listTasks(
            botId: "b 1&2",
            status: .waitingApproval,
            limit: 200
        )
        #expect(filtered == [fixtureTask()])

        let detail = try await client.getTask(id: "t1")
        #expect(detail.task.item == fixtureTask())
        #expect(detail.events.isEmpty)

        let createdWithoutChat = try await client.createTask(
            botId: "b1",
            title: "Task",
            prompt: "Do the thing"
        )
        #expect(createdWithoutChat.item == fixtureTask())
        let createdWithChat = try await client.createTask(
            botId: "b1",
            title: "Task",
            prompt: "Do the thing",
            chatId: "c1"
        )
        #expect(createdWithChat.prompt == "Do the thing")

        let cancelled = try await client.cancelTask(id: "t1")
        #expect(cancelled.id == "t1")

        let taskStream = try await client.streamTaskEvents(id: "t1")
        var taskEvents: [TaskStreamEvent] = []
        for try await event in taskStream {
            taskEvents.append(event)
        }
        #expect(taskEvents == [.completed(fixtureTask(status: .completed))])

        let allStream = try await client.streamAllTaskEvents(botId: "b 1")
        allStream.stop()

        let requests = transport.requests
        #expect(requests.count == 8)

        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/tasks")
        #expect(requests[0].url.query == nil)

        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/tasks")
        let query = try #require(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.count == 3)
        #expect(query[0].name == "botId")
        #expect(query[0].value == "b 1&2")
        #expect(query[1].name == "status")
        #expect(query[1].value == "waiting_approval")
        #expect(query[2].name == "limit")
        #expect(query[2].value == "200")

        #expect(requests[2].method == "GET")
        #expect(requests[2].url.path == "/v1/tasks/t1")
        #expect(requests[2].body.isEmpty)

        #expect(requests[3].method == "POST")
        #expect(requests[3].url.path == "/v1/tasks")
        #expect(requests[3].headers["Content-Type"] == "application/json")
        let firstBody = try decodeJSONObject(requests[3].body)
        #expect(firstBody == [
            "botId": .string("b1"),
            "title": .string("Task"),
            "prompt": .string("Do the thing"),
        ])
        #expect(firstBody["chatId"] == nil)

        let secondBody = try decodeJSONObject(requests[4].body)
        #expect(secondBody == [
            "botId": .string("b1"),
            "title": .string("Task"),
            "prompt": .string("Do the thing"),
            "chatId": .string("c1"),
        ])

        #expect(requests[5].method == "POST")
        #expect(requests[5].url.path == "/v1/tasks/t1/cancel")
        #expect(requests[5].body.isEmpty)
        #expect(requests[5].headers["Content-Type"] == nil)

        #expect(requests[6].method == "GET")
        #expect(requests[6].url.path == "/v1/tasks/t1/events")
        #expect(requests[6].url.query == nil)
        #expect(requests[6].headers["Accept"] == "text/event-stream")
        #expect(requests[6].timeoutInterval == 60)

        #expect(requests[7].method == "GET")
        #expect(requests[7].url.path == "/v1/tasks/events")
        let streamQuery = try #require(URLComponents(url: requests[7].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(streamQuery.count == 1)
        #expect(streamQuery[0].name == "botId")
        #expect(streamQuery[0].value == "b 1")
        #expect(requests[7].headers["Accept"] == "text/event-stream")
        #expect(requests[7].timeoutInterval == 60)
    }

    @Test func taskErrorsMapToTapsClientErrors() async throws {
        let address = try ServerAddress("http://example.test:8787")

        let conflictTransport = ScriptedTransport(data: { request in
            return (
                Data(#"{"error":"task_finished","message":"The task has already finished."}"#.utf8),
                makeHTTPResponse(url: request.url, status: 409)
            )
        })
        let conflictClient = TapsClient(address: address, transport: conflictTransport)
        do {
            _ = try await conflictClient.cancelTask(id: "t1")
            Issue.record("Expected task_finished")
        } catch let error as TapsClientError {
            #expect(error == .server(
                status: 409,
                code: "task_finished",
                message: "The task has already finished."
            ))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let notFoundTransport = ScriptedTransport(data: { request in
            return (
                Data(#"{"error":"not_found","message":"Not found."}"#.utf8),
                makeHTTPResponse(url: request.url, status: 404)
            )
        })
        let notFoundClient = TapsClient(address: address, transport: notFoundTransport)
        do {
            _ = try await notFoundClient.getTask(id: "missing")
            Issue.record("Expected not found")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "Not found."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let badRequestTransport = ScriptedTransport(data: { request in
            return (
                Data(#"{"error":"invalid_request","message":"Bad."}"#.utf8),
                makeHTTPResponse(url: request.url, status: 400)
            )
        })
        let badRequestClient = TapsClient(address: address, transport: badRequestTransport)
        do {
            _ = try await badRequestClient.listTasks()
            Issue.record("Expected bad request")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 400, code: "invalid_request", message: "Bad."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let offlineTransport = ScriptedTransport(data: { _ in
            throw URLError(.cannotConnectToHost)
        })
        let offlineClient = TapsClient(address: address, transport: offlineTransport)
        do {
            _ = try await offlineClient.listTasks()
            Issue.record("Expected unreachable")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(.cannotConnectToHost))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func taskStreamJSON404IsServerError() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let recorder = CancelRecorder()
        let transport = ScriptedTransport(stream: { request in
            return makeStreamingResponse(
                url: request.url,
                status: 404,
                headers: ["Content-Type": "application/json"],
                chunks: [Data(#"{"error":"not_found","message":"Not found."}"#.utf8)],
                cancel: { recorder.cancel() }
            )
        })
        let client = TapsClient(address: address, transport: transport)
        do {
            _ = try await client.streamTaskEvents(id: "missing")
            Issue.record("Expected server error")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "Not found."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(recorder.wasCancelled)
    }

    @Test func deleteTaskSendsDeleteAndMapsErrors() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { request in
            if request.url.path == "/v1/tasks/missing" {
                return (
                    Data(#"{"error":"not_found","message":"Not found."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 404)
                )
            }
            return (Data(), makeHTTPResponse(url: request.url, status: 204))
        })
        let client = TapsClient(address: address, transport: transport)
        try await client.deleteTask(id: "t1")
        do {
            try await client.deleteTask(id: "missing")
            Issue.record("Expected not found")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "Not found."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].method == "DELETE")
        #expect(requests[0].url.path == "/v1/tasks/t1")
        #expect(requests[0].body.isEmpty)
        #expect(requests[0].headers["Content-Type"] == nil)
    }

    @Test func routineRequestsQueriesBodiesAndDecoding() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let routineJSON = """
        {"id":"r1","botId":"b1","title":"Morning","prompt":"Summarize","schedule":{"type":"cron","expression":"0 7 * * *"},"timeZone":"Europe/Oslo","enabled":true,"nextRunAt":"2026-01-03T06:00:00Z","lastRun":null,"createdAt":"2026-01-01T10:00:00Z","updatedAt":"2026-01-01T10:00:00Z"}
        """
        let runJSON = """
        {"id":"run1","routineId":"r1","taskId":"t1","trigger":"scheduled","status":"skipped","scheduledFor":"2026-01-02T06:00:00Z","skipReason":"still_running","summary":null,"errorMessage":null,"startedAt":"2026-01-02T06:00:01Z","completedAt":"2026-01-02T06:00:01Z"}
        """
        let taskJSON = fixtureTaskRecordJSON(
            id: "t9",
            title: "Morning",
            status: "queued",
            prompt: "Summarize",
            routineId: "r1"
        )
        let transport = ScriptedTransport(data: { request in
            let method = request.method
            let path = request.url.path
            switch (method, path) {
            case ("GET", "/v1/routines"):
                return (Data("{\"routines\":[\(routineJSON)]}".utf8), makeHTTPResponse(url: request.url))
            case ("POST", "/v1/routines"):
                return (
                    Data("{\"routine\":\(routineJSON)}".utf8),
                    makeHTTPResponse(url: request.url, status: 201)
                )
            case ("GET", "/v1/routines/r1"):
                return (Data("{\"routine\":\(routineJSON)}".utf8), makeHTTPResponse(url: request.url))
            case ("PATCH", "/v1/routines/r1"):
                return (Data("{\"routine\":\(routineJSON)}".utf8), makeHTTPResponse(url: request.url))
            case ("DELETE", "/v1/routines/r1"):
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            case ("POST", "/v1/routines/r1/run"):
                return (
                    Data("{\"task\":\(taskJSON)}".utf8),
                    makeHTTPResponse(url: request.url, status: 201)
                )
            case ("GET", "/v1/routines/r1/runs"):
                return (Data("{\"runs\":[\(runJSON)]}".utf8), makeHTTPResponse(url: request.url))
            default:
                return (
                    Data(#"{"error":"not_found","message":"Not found."}"#.utf8),
                    makeHTTPResponse(url: request.url, status: 404)
                )
            }
        })
        let client = TapsClient(address: address, transport: transport)

        let routines = try await client.listRoutines(botId: "b1", limit: 10)
        #expect(routines.map(\.id) == ["r1"])
        let single = try await client.getRoutine(id: "r1")
        #expect(single.id == "r1")
        let created = try await client.createRoutine(RoutineCreate(
            botId: "b1",
            title: "Morning",
            prompt: "Summarize",
            schedule: .cron(expression: "0 7 * * *"),
            timeZone: "Europe/Oslo"
        ))
        #expect(created.schedule == .cron(expression: "0 7 * * *"))
        let updated = try await client.updateRoutine(
            id: "r1",
            RoutinePatch(title: "Renamed", enabled: false)
        )
        #expect(updated.id == "r1")
        try await client.deleteRoutine(id: "r1")
        let task = try await client.runRoutine(id: "r1")
        #expect(task.id == "t9")
        #expect(task.item.routineId == "r1")
        #expect(task.prompt == "Summarize")
        let runs = try await client.listRoutineRuns(id: "r1", limit: 5)
        #expect(runs.map(\.id) == ["run1"])
        #expect(runs.first?.status == .skipped)
        #expect(runs.first?.skipReason == .stillRunning)

        let requests = transport.requests
        #expect(requests.count == 7)

        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/routines")
        let listQuery = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(listQuery.count == 2)
        #expect(listQuery[0].name == "botId")
        #expect(listQuery[0].value == "b1")
        #expect(listQuery[1].name == "limit")
        #expect(listQuery[1].value == "10")
        #expect(requests[0].headers["Accept"] == "application/json")

        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/routines/r1")

        #expect(requests[2].method == "POST")
        #expect(requests[2].url.path == "/v1/routines")
        #expect(requests[2].headers["Content-Type"] == "application/json")
        let createBody = try decodeJSONObject(requests[2].body)
        #expect(createBody == [
            "botId": .string("b1"),
            "title": .string("Morning"),
            "prompt": .string("Summarize"),
            "schedule": .object([
                "type": .string("cron"),
                "expression": .string("0 7 * * *"),
            ]),
            "timeZone": .string("Europe/Oslo"),
        ])

        #expect(requests[3].method == "PATCH")
        #expect(requests[3].url.path == "/v1/routines/r1")
        let patchBody = try decodeJSONObject(requests[3].body)
        #expect(patchBody == [
            "title": .string("Renamed"),
            "enabled": .bool(false),
        ])

        #expect(requests[4].method == "DELETE")
        #expect(requests[4].url.path == "/v1/routines/r1")
        #expect(requests[4].body.isEmpty)

        #expect(requests[5].method == "POST")
        #expect(requests[5].url.path == "/v1/routines/r1/run")
        #expect(requests[5].body.isEmpty)

        #expect(requests[6].method == "GET")
        #expect(requests[6].url.path == "/v1/routines/r1/runs")
        let runQuery = try #require(URLComponents(url: requests[6].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(runQuery.count == 1)
        #expect(runQuery[0].name == "limit")
        #expect(runQuery[0].value == "5")
    }

    @Test func routineListOmitsEmptyQuery() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { request in
            (Data("{\"routines\":[]}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let routines = try await client.listRoutines()
        #expect(routines.isEmpty)
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "http://example.test:8787/v1/routines")
        #expect(request.url.query == nil)
    }
}
