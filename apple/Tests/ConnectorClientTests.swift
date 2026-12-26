import Foundation
import Testing
@testable import TapsCore

struct ConnectorServerErrorCase: Sendable {
    let status: Int
    let code: String
    let message: String
}

struct ConnectorClientTests {
    @Test func connectorRequestsUseExpectedVerbsPathsBodiesAndTimeouts() async throws {
        let address = try ServerAddress("http://connectors.test:8787")
        let connectorJSON = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"connected","lastError":null,"tools":[{"name":"issues","description":"Read issues","offeredAs":"mcp__github__issues"}],"url":"https://example.com/mcp","headers":[{"name":"X-Key","preview":"val...ue"}],"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let listingJSON = """
        {"connectors":[\(connectorJSON)],"canManageConnectors":true,"requiresAdminToken":false,"stdioConnectorsAllowed":true}
        """
        let transport = ScriptedTransport(data: { request in
            switch (request.method, request.url.path) {
            case ("GET", "/v1/connectors"):
                return (Data(listingJSON.utf8), makeHTTPResponse(url: request.url))
            case ("POST", "/v1/connectors"):
                return (
                    Data("{\"connector\":\(connectorJSON)}".utf8),
                    makeHTTPResponse(url: request.url, status: 201)
                )
            case ("PATCH", "/v1/connectors/github"):
                return (
                    Data("{\"connector\":\(connectorJSON)}".utf8),
                    makeHTTPResponse(url: request.url)
                )
            case ("DELETE", "/v1/connectors/github"):
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            case ("POST", "/v1/connectors/github/refresh"):
                return (
                    Data("{\"connector\":\(connectorJSON)}".utf8),
                    makeHTTPResponse(url: request.url)
                )
            default:
                return (Data("{}".utf8), makeHTTPResponse(url: request.url))
            }
        })
        let client = TapsClient(address: address, transport: transport)

        let listing = try await client.listConnectors()
        #expect(listing.connectors.map(\.id) == ["github"])
        #expect(listing.canManageConnectors)
        #expect(!listing.requiresAdminToken)
        #expect(listing.stdioConnectorsAllowed)

        let create = ConnectorCreate(
            name: "GitHub",
            id: "github",
            enabled: true,
            connection: .http(
                url: "https://example.com/mcp",
                headers: ["X-Key": "value-one"]
            )
        )
        let created = try await client.createConnector(create, adminToken: "create-token")
        #expect(created.id == "github")

        let patch = ConnectorPatch(name: "Renamed", enabled: false)
        let updated = try await client.updateConnector(
            id: "github",
            patch,
            adminToken: "update-token"
        )
        #expect(updated.id == "github")

        try await client.deleteConnector(id: "github", adminToken: "delete-token")

        let refreshed = try await client.refreshConnector(
            id: "github",
            adminToken: "refresh-token"
        )
        #expect(refreshed.id == "github")

        let requests = transport.requests
        #expect(requests.count == 5)

        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/connectors")
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].headers["Content-Type"] == nil)
        #expect(requests[0].headers["X-Taps-Admin-Token"] == nil)
        #expect(requests[0].body.isEmpty)
        #expect(requests[0].timeoutInterval == 30)

        #expect(requests[1].method == "POST")
        #expect(requests[1].url.path == "/v1/connectors")
        #expect(requests[1].headers["Accept"] == "application/json")
        #expect(requests[1].headers["Content-Type"] == "application/json")
        #expect(requests[1].headers["X-Taps-Admin-Token"] == "create-token")
        #expect(requests[1].timeoutInterval == 75)
        let createBody = try decodeJSONObject(requests[1].body)
        #expect(createBody == [
            "name": .string("GitHub"),
            "id": .string("github"),
            "enabled": .bool(true),
            "transport": .string("streamable-http"),
            "url": .string("https://example.com/mcp"),
            "headers": .object(["X-Key": .string("value-one")]),
        ])

        #expect(requests[2].method == "PATCH")
        #expect(requests[2].url.path == "/v1/connectors/github")
        #expect(requests[2].headers["Accept"] == "application/json")
        #expect(requests[2].headers["Content-Type"] == "application/json")
        #expect(requests[2].headers["X-Taps-Admin-Token"] == "update-token")
        #expect(requests[2].timeoutInterval == 75)
        let updateBody = try decodeJSONObject(requests[2].body)
        #expect(updateBody == [
            "name": .string("Renamed"),
            "enabled": .bool(false),
        ])

        #expect(requests[3].method == "DELETE")
        #expect(requests[3].url.path == "/v1/connectors/github")
        #expect(requests[3].headers["Accept"] == "application/json")
        #expect(requests[3].headers["Content-Type"] == nil)
        #expect(requests[3].headers["X-Taps-Admin-Token"] == "delete-token")
        #expect(requests[3].body.isEmpty)
        #expect(requests[3].timeoutInterval == 30)

        #expect(requests[4].method == "POST")
        #expect(requests[4].url.path == "/v1/connectors/github/refresh")
        #expect(requests[4].headers["Accept"] == "application/json")
        #expect(requests[4].headers["Content-Type"] == nil)
        #expect(requests[4].headers["X-Taps-Admin-Token"] == "refresh-token")
        #expect(requests[4].body.isEmpty)
        #expect(requests[4].timeoutInterval == 75)
    }

    @Test func createReturnsConnectorWithErrorStatus() async throws {
        let address = try ServerAddress("http://connectors.test:8787")
        let errorJSON = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"error","lastError":"Couldn't connect.","tools":[],"url":"https://example.com/mcp","headers":[],"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let transport = ScriptedTransport(data: { request in
            return (
                Data("{\"connector\":\(errorJSON)}".utf8),
                makeHTTPResponse(url: request.url, status: 201)
            )
        })
        let client = TapsClient(address: address, transport: transport)
        let created = try await client.createConnector(
            ConnectorCreate(
                name: "GitHub",
                connection: .http(url: "https://example.com/mcp", headers: [:])
            )
        )
        #expect(created.id == "github")
        #expect(created.status == .error)
        #expect(created.lastError == "Couldn't connect.")
    }

    @Test func connectorPathsAreEscapedAndKeepPrefix() async throws {
        let address = try ServerAddress("http://example.test:8787/api")
        let connectorJSON = """
        {"id":"a/b c","name":"Odd","transport":"stdio","enabled":true,"source":"managed","status":"connected","lastError":null,"tools":[],"command":"cmd","args":[],"env":[],"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let listingJSON = """
        {"connectors":[],"canManageConnectors":false,"requiresAdminToken":false,"stdioConnectorsAllowed":false}
        """
        let transport = ScriptedTransport(data: { request in
            if request.method == "DELETE" {
                return (Data(), makeHTTPResponse(url: request.url, status: 204))
            }
            if request.method == "GET" {
                return (Data(listingJSON.utf8), makeHTTPResponse(url: request.url))
            }
            return (
                Data("{\"connector\":\(connectorJSON)}".utf8),
                makeHTTPResponse(url: request.url)
            )
        })
        let client = TapsClient(address: address, transport: transport)
        _ = try await client.listConnectors()
        _ = try await client.updateConnector(id: "a/b c", ConnectorPatch(name: "New"))
        try await client.deleteConnector(id: "a/b c")
        _ = try await client.refreshConnector(id: "a/b c")

        let urls = transport.requests.map { $0.url.absoluteString }
        #expect(urls == [
            "http://example.test:8787/api/v1/connectors",
            "http://example.test:8787/api/v1/connectors/a%2Fb%20c",
            "http://example.test:8787/api/v1/connectors/a%2Fb%20c",
            "http://example.test:8787/api/v1/connectors/a%2Fb%20c/refresh",
        ])
    }

    @Test(arguments: [
        ConnectorServerErrorCase(
            status: 400,
            code: "headers_required",
            message: "Enter the headers again."
        ),
        ConnectorServerErrorCase(
            status: 401,
            code: "admin_token_required",
            message: "This server needs an admin token."
        ),
        ConnectorServerErrorCase(
            status: 401,
            code: "admin_token_invalid",
            message: "The admin token is not correct."
        ),
        ConnectorServerErrorCase(
            status: 403,
            code: "config_readonly",
            message: "Connector settings are read-only on this server."
        ),
        ConnectorServerErrorCase(
            status: 403,
            code: "connector_read_only",
            message: "This connector is set in the server's configuration."
        ),
        ConnectorServerErrorCase(
            status: 403,
            code: "stdio_connectors_disabled",
            message: "Local command connectors are not allowed on this server."
        ),
        ConnectorServerErrorCase(
            status: 404,
            code: "not_found",
            message: "Not found."
        ),
        ConnectorServerErrorCase(
            status: 409,
            code: "connector_exists",
            message: "A connector with this id already exists."
        ),
        ConnectorServerErrorCase(
            status: 409,
            code: "connector_disabled",
            message: "This connector is turned off."
        ),
        ConnectorServerErrorCase(
            status: 409,
            code: "too_many_connectors",
            message: "This server already has the maximum number of connectors."
        ),
    ])
    func mapsServerErrors(_ testCase: ConnectorServerErrorCase) async throws {
        let address = try ServerAddress("http://example.test:8787")
        let body = Data(
            "{\"error\":\"\(testCase.code)\",\"message\":\"\(testCase.message)\"}".utf8
        )
        let transport = ScriptedTransport(data: { request in
            (body, makeHTTPResponse(url: request.url, status: testCase.status))
        })
        let client = TapsClient(address: address, transport: transport)
        do {
            _ = try await client.updateConnector(
                id: "github",
                ConnectorPatch(name: "New"),
                adminToken: "secret-token"
            )
            Issue.record("Expected \(testCase.code) error")
        } catch let error as TapsClientError {
            #expect(error == .server(
                status: testCase.status,
                code: testCase.code,
                message: testCase.message
            ))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test(arguments: [
        URLError.Code.timedOut,
        URLError.Code.networkConnectionLost,
        URLError.Code.cannotConnectToHost,
        URLError.Code.notConnectedToInternet,
    ])
    func mapsUnreachableErrors(_ code: URLError.Code) async throws {
        let address = try ServerAddress("http://example.test:8787")
        let transport = ScriptedTransport(data: { _ in
            throw URLError(code)
        })
        let client = TapsClient(address: address, transport: transport)
        do {
            _ = try await client.listConnectors()
            Issue.record("Expected unreachable error for \(code)")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(code))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
