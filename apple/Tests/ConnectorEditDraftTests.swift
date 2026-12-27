import Foundation
import Testing
@testable import TapsCore

struct ConnectorEditDraftTests {
    private func httpConnector(
        headers: [ConnectorKeyPreview]? = [
            ConnectorKeyPreview(name: "Authorization", preview: "git...1234"),
        ]
    ) -> Connector {
        Connector(
            id: "github",
            name: "GitHub",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .connected,
            url: "https://api.githubcopilot.com/mcp/",
            headers: headers
        )
    }

    @Test func startsFromConnectorAndExposesKeyAndHeaders() {
        let connector = httpConnector(headers: [
            ConnectorKeyPreview(name: "authorization", preview: "tok...9999"),
            ConnectorKeyPreview(name: "X-Workspace", preview: "wo...1234"),
        ])
        let draft = ConnectorEditDraft(connector: connector)
        #expect(draft.name == "GitHub")
        #expect(draft.address == "https://api.githubcopilot.com/mcp/")
        #expect(draft.newKey.isEmpty)
        #expect(!draft.removesKey)
        #expect(!draft.isStdio)
        #expect(draft.hasSavedKey)
        #expect(draft.keyPreview == "tok...9999")
        #expect(draft.keyHeaderName == "authorization")
        #expect(draft.otherHeaders == [
            ConnectorKeyPreview(name: "X-Workspace", preview: "wo...1234"),
        ])
        #expect(draft.problem() == nil)
        #expect(draft.patch().isEmpty)
    }

    @Test func sendsOnlyChangedFields() {
        var draft = ConnectorEditDraft(connector: httpConnector())
        draft.name = "Work GitHub"
        #expect(draft.patch() == ConnectorPatch(name: "Work GitHub"))

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.address = "https://api.githubcopilot.com/other"
        #expect(draft.problem() == nil)
        #expect(draft.patch() == ConnectorPatch(url: "https://api.githubcopilot.com/other"))

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.newKey = "  Bearer new-key  "
        #expect(draft.normalizedNewKey == "new-key")
        #expect(draft.problem() == nil)
        #expect(draft.patch() == ConnectorPatch(headers: .merge([
            "Authorization": "Bearer new-key",
        ])))

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.removesKey = true
        #expect(draft.problem() == nil)
        #expect(draft.patch() == ConnectorPatch(headers: .merge([
            "Authorization": nil,
        ])))

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.name = "Renamed"
        draft.address = "https://api.githubcopilot.com/next"
        draft.newKey = "new-key"
        #expect(draft.patch() == ConnectorPatch(
            name: "Renamed",
            url: "https://api.githubcopilot.com/next",
            headers: .merge(["Authorization": "Bearer new-key"])
        ))
    }

    @Test func changingOriginNeedsTheKeyAgain() {
        var draft = ConnectorEditDraft(connector: httpConnector())
        draft.address = "https://mcp.example.com/mcp"
        #expect(draft.problem() == "Enter the key again when you change the server.")

        draft.newKey = "new-key"
        #expect(draft.problem() == nil)
        #expect(draft.patch() == ConnectorPatch(
            url: "https://mcp.example.com/mcp",
            headers: .merge(["Authorization": "Bearer new-key"])
        ))

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.address = "http://api.githubcopilot.com/mcp/"
        #expect(draft.problem() == "Enter the key again when you change the server.")

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.address = "https://api.githubcopilot.com:8443/mcp/"
        #expect(draft.problem() == "Enter the key again when you change the server.")
    }

    @Test func changingOriginWithOtherHeadersAsksToAddAgain() {
        let connector = httpConnector(headers: [
            ConnectorKeyPreview(name: "Authorization", preview: "git...1234"),
            ConnectorKeyPreview(name: "X-Workspace", preview: "wo...1234"),
        ])
        var draft = ConnectorEditDraft(connector: connector)
        draft.address = "https://mcp.example.com/mcp"
        draft.newKey = "new-key"
        #expect(draft.problem() == "This connector has more headers. Remove it and add it again to change your server.")
        #expect(draft.patch() == ConnectorPatch(
            url: "https://mcp.example.com/mcp",
            headers: .merge([
                "Authorization": "Bearer new-key",
                "X-Workspace": nil,
            ])
        ))
    }

    @Test func changingOriginWithoutSavedHeadersKeepsKeyOptional() {
        var draft = ConnectorEditDraft(connector: httpConnector(headers: []))
        draft.address = "https://mcp.example.com/mcp"
        #expect(draft.problem() == nil)
        #expect(draft.patch() == ConnectorPatch(url: "https://mcp.example.com/mcp"))

        var headerOnly = ConnectorEditDraft(connector: httpConnector(headers: [
            ConnectorKeyPreview(name: "X-Workspace", preview: "wo...1234"),
        ]))
        headerOnly.address = "https://mcp.example.com/mcp"
        #expect(headerOnly.problem() == "This connector has more headers. Remove it and add it again to change your server.")
    }

    @Test func validatesNameAddressAndKey() {
        var draft = ConnectorEditDraft(connector: httpConnector())
        draft.name = "   "
        #expect(draft.problem() == "Enter a name.")
        draft.name = String(repeating: "a", count: 101)
        #expect(draft.problem() == "Keep the name to 100 characters or fewer.")

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.address = "ftp://example.com/mcp"
        #expect(draft.problem() == "Enter an http or https address.")
        draft.address = "https://example.com/mcp?x=1"
        #expect(draft.problem() == "Remove the query or fragment from the address.")
        draft.address = "https://user:pass@example.com/mcp"
        #expect(draft.problem() == "Remove the user name and password from the address.")
        draft.address = "https:///mcp"
        #expect(draft.problem() == "Enter an address with a host.")

        draft = ConnectorEditDraft(connector: httpConnector())
        draft.newKey = "bad\nkey"
        #expect(draft.problem() == "The key must contain only printable ASCII characters.")
    }

    @Test func stdioOnlyChangesTheName() {
        let connector = Connector(
            id: "files",
            name: "Files",
            transport: .stdio,
            enabled: true,
            source: .managed,
            status: .connected,
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "nope")],
            command: "files-mcp"
        )
        var draft = ConnectorEditDraft(connector: connector)
        #expect(draft.isStdio)
        draft.name = "Local files"
        draft.address = "not a url"
        draft.newKey = "ignored"
        draft.removesKey = true
        #expect(draft.problem() == nil)
        #expect(draft.patch() == ConnectorPatch(name: "Local files"))

        draft.name = ""
        #expect(draft.problem() == "Enter a name.")
    }
}
