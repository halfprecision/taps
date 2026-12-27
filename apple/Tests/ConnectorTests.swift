import Foundation
import Testing
@testable import TapsCore

struct ConnectorTests {
    @Test func decodesManagedHTTPConnector() throws {
        let json = """
        {"id":"github","name":" GitHub ","transport":"streamable-http","enabled":true,"source":"managed","status":"connected","lastError":null,"tools":[{"name":"issues","description":"Read issues","offeredAs":"mcp__github__issues"},{"name":"search","offeredAs":"mcp__github__search"},{"name":"write","description":null,"offeredAs":"mcp__github__write"}],"url":"https://example.com/mcp","headers":[{"name":"X-Key","preview":"val...ue"}],"createdAt":"2026-01-02T03:04:05.678Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let connector = try decodeModel(Connector.self, from: json)
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.678Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        #expect(connector == Connector(
            id: "github",
            name: " GitHub ",
            transport: .streamableHTTP,
            enabled: true,
            supportsApproval: false,
            source: .managed,
            status: .connected,
            lastError: nil,
            tools: [
                ConnectorTool(
                    name: "issues",
                    description: "Read issues",
                    offeredAs: "mcp__github__issues"
                ),
                ConnectorTool(name: "search", offeredAs: "mcp__github__search"),
                ConnectorTool(
                    name: "write",
                    description: "",
                    offeredAs: "mcp__github__write"
                ),
            ],
            url: "https://example.com/mcp",
            headers: [ConnectorKeyPreview(name: "X-Key", preview: "val...ue")],
            command: nil,
            args: nil,
            env: nil,
            createdAt: created,
            updatedAt: updated
        ))
        #expect(connector.displayName == "GitHub")
        #expect(connector.isManaged)
    }

    @Test func decodesConfigAndManagedStdioShapes() throws {
        let configJSON = """
        {"id":"notes","name":"Notes","transport":"streamable-http","enabled":false,"source":"config","status":"disabled","lastError":"Local command connectors are turned off on this server."}
        """
        let config = try decodeModel(Connector.self, from: configJSON)
        #expect(config == Connector(
            id: "notes",
            name: "Notes",
            transport: .streamableHTTP,
            enabled: false,
            supportsApproval: false,
            source: .config,
            status: .disabled,
            lastError: "Local command connectors are turned off on this server."
        ))
        #expect(config.tools.isEmpty)
        #expect(config.url == nil)
        #expect(config.headers == nil)
        #expect(config.command == nil)
        #expect(config.args == nil)
        #expect(config.env == nil)
        #expect(config.createdAt == nil)
        #expect(config.updatedAt == nil)
        #expect(!config.isManaged)

        let stdioJSON = """
        {"id":"files","name":"Files","transport":"stdio","enabled":true,"source":"managed","status":"disconnected","lastError":null,"tools":[],"command":"files-mcp","args":["--read-only","--flag"],"env":[{"name":"FILES_TOKEN","preview":"..."}],"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05.678Z"}
        """
        let stdio = try decodeModel(Connector.self, from: stdioJSON)
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.678Z")
        #expect(stdio == Connector(
            id: "files",
            name: "Files",
            transport: .stdio,
            enabled: true,
            supportsApproval: false,
            source: .managed,
            status: .disconnected,
            lastError: nil,
            tools: [],
            url: nil,
            headers: nil,
            command: "files-mcp",
            args: ["--read-only", "--flag"],
            env: [ConnectorKeyPreview(name: "FILES_TOKEN", preview: "...")],
            createdAt: created,
            updatedAt: updated
        ))
    }

    @Test func decodesStatusesTransportsSourcesAndUnknowns() throws {
        let transports: [(String, ConnectorTransport)] = [
            ("streamable-http", .streamableHTTP),
            ("stdio", .stdio),
            ("websocket", .unknown("websocket")),
        ]
        for (text, expected) in transports {
            #expect(ConnectorTransport(text) == expected)
            #expect(expected.text == text)
            let decoded = try decodeModel(ConnectorTransport.self, from: "\"\(text)\"")
            #expect(decoded == expected)
        }

        let sources: [(String, ConnectorSource)] = [
            ("config", .config),
            ("managed", .managed),
            ("future", .unknown("future")),
        ]
        for (text, expected) in sources {
            #expect(ConnectorSource(text) == expected)
            #expect(expected.text == text)
            let decoded = try decodeModel(ConnectorSource.self, from: "\"\(text)\"")
            #expect(decoded == expected)
        }

        let statuses: [(String, ConnectorStatus)] = [
            ("connected", .connected),
            ("error", .error),
            ("disabled", .disabled),
            ("disconnected", .disconnected),
            ("paused", .unknown("paused")),
        ]
        for (text, expected) in statuses {
            #expect(ConnectorStatus(text) == expected)
            #expect(expected.text == text)
            let decoded = try decodeModel(ConnectorStatus.self, from: "\"\(text)\"")
            #expect(decoded == expected)
            let connectorJSON = """
            {"id":"example","name":"Example","transport":"streamable-http","enabled":true,"source":"config","status":"\(text)"}
            """
            let connector = try decodeModel(Connector.self, from: connectorJSON)
            #expect(connector.status == expected)
            #expect(connector.tools.isEmpty)
        }

        let unknownJSON = """
        {"id":"future","name":"Future","transport":"websocket","enabled":false,"source":"other","status":"paused"}
        """
        let connector = try decodeModel(Connector.self, from: unknownJSON)
        #expect(connector.transport == .unknown("websocket"))
        #expect(connector.source == .unknown("other"))
        #expect(connector.status == .unknown("paused"))
    }

    @Test func decodesListingFlagsAndRequiresEveryFlag() throws {
        let connectorJSON = """
        {"id":"notes","name":"Notes","transport":"streamable-http","enabled":true,"source":"config","status":"connected"}
        """
        let listingJSON = """
        {"connectors":[\(connectorJSON)],"canManageConnectors":true,"requiresAdminToken":true,"stdioConnectorsAllowed":true}
        """
        let listing = try decodeModel(ConnectorListing.self, from: listingJSON)
        #expect(listing.connectors.map(\.id) == ["notes"])
        #expect(listing.canManageConnectors)
        #expect(listing.requiresAdminToken)
        #expect(listing.stdioConnectorsAllowed)

        let missingFlagJSONs = [
            #"{"canManageConnectors":true,"requiresAdminToken":false,"stdioConnectorsAllowed":false}"#,
            #"{"connectors":[],"requiresAdminToken":false,"stdioConnectorsAllowed":false}"#,
            #"{"connectors":[],"canManageConnectors":true,"stdioConnectorsAllowed":false}"#,
            #"{"connectors":[],"canManageConnectors":true,"requiresAdminToken":false}"#,
        ]
        for json in missingFlagJSONs {
            do {
                _ = try decodeModel(ConnectorListing.self, from: json)
                Issue.record("Expected decoding to fail for \(json)")
            } catch {
                // A missing required key is expected.
            }
        }
    }

    @Test func encodesAndDecodesApprovalModes() throws {
        let cases: [(String, ConnectorApprovalMode, String, String)] = [
            ("changes", .changes, "Changes", "Before it changes something"),
            ("always", .always, "Always", "Before everything it does"),
            ("never", .never, "Never", "It never asks"),
        ]
        for (text, mode, title, detail) in cases {
            #expect(ConnectorApprovalMode(text) == mode)
            #expect(mode.text == text)
            #expect(mode.title == title)
            #expect(mode.detail == detail)
            #expect(!mode.isUnknown)
            let decoded = try decodeModel(ConnectorApprovalMode.self, from: "\"\(text)\"")
            #expect(decoded == mode)
        }
        let unknown = ConnectorApprovalMode("sometimes")
        #expect(unknown == .unknown("sometimes"))
        #expect(unknown.text == "sometimes")
        #expect(unknown.title == "sometimes")
        #expect(unknown.detail == "")
        #expect(unknown.isUnknown)
        let decodedUnknown = try decodeModel(ConnectorApprovalMode.self, from: "\"sometimes\"")
        #expect(decodedUnknown == .unknown("sometimes"))
    }

    @Test func decodesConnectorApprovalMissingWrongTypeAndUnknown() throws {
        let base = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"connected"}
        """
        let old = try decodeModel(Connector.self, from: base)
        #expect(old.approval == .changes)
        #expect(!old.supportsApproval)

        let withApproval = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"connected","approval":"always"}
        """
        let approved = try decodeModel(Connector.self, from: withApproval)
        #expect(approved.approval == .always)
        #expect(approved.supportsApproval)

        let wrongType = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"connected","approval":5}
        """
        let survivedNumber = try decodeModel(Connector.self, from: wrongType)
        #expect(survivedNumber.approval == .changes)
        #expect(!survivedNumber.supportsApproval)

        let wrongObject = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"connected","approval":{"mode":"always"}}
        """
        let survivedObject = try decodeModel(Connector.self, from: wrongObject)
        #expect(survivedObject.approval == .changes)
        #expect(!survivedObject.supportsApproval)

        let unknownApproval = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"source":"managed","status":"connected","approval":"sometimes"}
        """
        let future = try decodeModel(Connector.self, from: unknownApproval)
        #expect(future.approval == .unknown("sometimes"))
        #expect(future.supportsApproval)
    }

    @Test func encodesConnectorPatchApprovalOnlyWhenSet() throws {
        let plain = ConnectorPatch(name: "GitHub")
        let plainBody = try decodeJSONObject(JSONEncoder().encode(plain))
        #expect(plainBody == ["name": .string("GitHub")])
        #expect(!plainBody.keys.contains("approval"))

        let emptyApproval = ConnectorPatch()
        #expect(emptyApproval.isEmpty)

        let approval = ConnectorPatch(approval: .always)
        #expect(!approval.isEmpty)
        #expect(approval.isApprovalOnly)
        let approvalBody = try decodeJSONObject(JSONEncoder().encode(approval))
        #expect(approvalBody == ["approval": .string("always")])

        let never = ConnectorPatch(approval: .never)
        let neverBody = try decodeJSONObject(JSONEncoder().encode(never))
        #expect(neverBody == ["approval": .string("never")])

        let mixed = ConnectorPatch(name: "GitHub", approval: .changes)
        let mixedBody = try decodeJSONObject(JSONEncoder().encode(mixed))
        #expect(mixedBody == [
            "name": .string("GitHub"),
            "approval": .string("changes"),
        ])
        #expect(!mixed.isApprovalOnly)
    }

    @Test func encodesConnectorCreateForBothTransports() throws {
        let http = ConnectorCreate(
            name: "GitHub",
            id: "github",
            enabled: false,
            connection: .http(
                url: "https://example.com/mcp",
                headers: ["X-Key": "value-one"]
            )
        )
        let httpBody = try decodeJSONObject(JSONEncoder().encode(http))
        #expect(httpBody == [
            "name": .string("GitHub"),
            "id": .string("github"),
            "enabled": .bool(false),
            "transport": .string("streamable-http"),
            "url": .string("https://example.com/mcp"),
            "headers": .object(["X-Key": .string("value-one")]),
        ])

        let httpEmpty = ConnectorCreate(
            name: "Plain",
            connection: .http(url: "https://example.com/mcp", headers: [:])
        )
        let httpEmptyBody = try decodeJSONObject(JSONEncoder().encode(httpEmpty))
        #expect(httpEmptyBody == [
            "name": .string("Plain"),
            "transport": .string("streamable-http"),
            "url": .string("https://example.com/mcp"),
        ])

        let stdio = ConnectorCreate(
            name: "Files",
            id: "files",
            enabled: true,
            connection: .stdio(
                command: "files-mcp",
                args: ["--read-only"],
                env: ["FILES_TOKEN": "value-one"]
            )
        )
        let stdioBody = try decodeJSONObject(JSONEncoder().encode(stdio))
        #expect(stdioBody == [
            "name": .string("Files"),
            "id": .string("files"),
            "enabled": .bool(true),
            "transport": .string("stdio"),
            "command": .string("files-mcp"),
            "args": .array([.string("--read-only")]),
            "env": .object(["FILES_TOKEN": .string("value-one")]),
        ])

        let stdioEmpty = ConnectorCreate(
            name: "Empty",
            connection: .stdio(command: "files-mcp", args: [], env: [:])
        )
        let stdioEmptyBody = try decodeJSONObject(JSONEncoder().encode(stdioEmpty))
        #expect(stdioEmptyBody == [
            "name": .string("Empty"),
            "transport": .string("stdio"),
            "command": .string("files-mcp"),
        ])
    }

    @Test func encodesConnectorPatchValues() throws {
        let empty = ConnectorPatch()
        #expect(empty.isEmpty)
        let emptyBody = try decodeJSONObject(JSONEncoder().encode(empty))
        #expect(emptyBody.isEmpty)

        let emptyMerge = ConnectorPatch(headers: .merge([:]), env: .merge([:]))
        #expect(emptyMerge.isEmpty)
        let emptyMergeBody = try decodeJSONObject(JSONEncoder().encode(emptyMerge))
        #expect(emptyMergeBody.isEmpty)

        let merged = ConnectorPatch(
            name: "GitHub",
            enabled: false,
            url: "https://example.com/next",
            headers: .merge(["X-One": "value-one", "X-Two": nil])
        )
        #expect(!merged.isEmpty)
        let mergedBody = try decodeJSONObject(JSONEncoder().encode(merged))
        #expect(mergedBody == [
            "name": .string("GitHub"),
            "enabled": .bool(false),
            "url": .string("https://example.com/next"),
            "headers": .object([
                "X-One": .string("value-one"),
                "X-Two": .null,
            ]),
        ])

        let removed = ConnectorPatch(headers: .removeAll, env: .removeAll)
        #expect(!removed.isEmpty)
        let removedBody = try decodeJSONObject(JSONEncoder().encode(removed))
        #expect(removedBody == [
            "headers": .null,
            "env": .null,
        ])

        let clearedArgs = ConnectorPatch(command: "files-mcp", args: [])
        #expect(!clearedArgs.isEmpty)
        let clearedArgsBody = try decodeJSONObject(JSONEncoder().encode(clearedArgs))
        #expect(clearedArgsBody == [
            "command": .string("files-mcp"),
            "args": .array([]),
        ])

        let envMerge = ConnectorPatch(env: .merge(["FILES_TOKEN": "value-one", "OLD": nil]))
        let envMergeBody = try decodeJSONObject(JSONEncoder().encode(envMerge))
        #expect(envMergeBody == [
            "env": .object([
                "FILES_TOKEN": .string("value-one"),
                "OLD": .null,
            ]),
        ])

        #expect(!ConnectorPatch(headers: .merge(["X-One": nil])).isEmpty)
        #expect(!ConnectorPatch(name: "Name").isEmpty)
        #expect(!ConnectorPatch(enabled: true).isEmpty)
        #expect(!ConnectorPatch(url: "https://example.com").isEmpty)
        #expect(!ConnectorPatch(command: "cmd").isEmpty)
        #expect(!ConnectorPatch(args: ["--flag"]).isEmpty)
    }
}
