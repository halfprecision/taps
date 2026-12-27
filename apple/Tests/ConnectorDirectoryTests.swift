import Foundation
import Testing
@testable import TapsCore

struct ConnectorDirectoryTests {
    private func connector(
        id: String = "custom",
        name: String = "Custom",
        source: ConnectorSource = .managed,
        status: ConnectorStatus = .connected,
        tools: [ConnectorTool] = []
    ) -> Connector {
        Connector(
            id: id,
            name: name,
            transport: .streamableHTTP,
            enabled: true,
            source: source,
            status: status,
            tools: tools
        )
    }

    private func connector(
        url: String,
        name: String = "My server"
    ) -> Connector {
        Connector(
            id: "custom",
            name: name,
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .connected,
            url: url
        )
    }

    @Test func matchesPresetHosts() {
        #expect(ConnectorDirectory.match(connector(url: "https://api.githubcopilot.com/mcp/"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(url: "https://API.GITHUBCOPILOT.COM/other"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(url: "https://mcp.linear.app/mcp"))?.id == "linear")
        #expect(ConnectorDirectory.match(connector(url: "https://mcp.notion.com/mcp"))?.id == "notion")
        #expect(ConnectorDirectory.match(connector(url: "https://example.com/mcp")) == nil)
        #expect(ConnectorDirectory.match(connector(url: "not a url")) == nil)
        #expect(ConnectorDirectory.match(connector(url: "http://homeassistant.local:8123/api/mcp")) == nil)
        #expect(ConnectorDirectory.match(connector(
            url: "https://example.com/mcp",
            name: "GitHub"
        ))?.id == "github")
    }

    @Test func matchesNamesAndIDs() {
        #expect(ConnectorDirectory.match(connector(name: "GitHub"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(name: "github-2"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(name: "GitHub MCP server"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(name: "google_drive"))?.id == "google-drive")
        #expect(ConnectorDirectory.match(connector(name: "Google Drive"))?.id == "google-drive")
        #expect(ConnectorDirectory.match(connector(name: "GitHub 2 server"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(name: "Slack connector"))?.id == "slack")
        #expect(ConnectorDirectory.match(connector(id: "github", name: "My notes"))?.id == "github")
        #expect(ConnectorDirectory.match(connector(id: "github", name: "Notion"))?.id == "notion")

        #expect(ConnectorDirectory.match(connector(name: "Linear algebra")) == nil)
        #expect(ConnectorDirectory.match(connector(name: "My GitHub notes")) == nil)
        #expect(ConnectorDirectory.match(connector(name: "githubtwo")) == nil)
        #expect(ConnectorDirectory.match(connector(name: "   ")) == nil)
        #expect(ConnectorDirectory.match(connector(id: "", name: "---")) == nil)
    }

    @Test func buildsServerEntriesWithSummariesAndNotes() {
        let connectedNone = connector(
            id: "none",
            name: "  Custom  ",
            source: .managed,
            status: .connected
        )
        let entryNone = ConnectorDirectory.entry(for: connectedNone)
        #expect(entryNone.id == "server:none")
        #expect(entryNone.name == "Custom")
        #expect(entryNone.summary == "No tools")
        #expect(entryNone.note == "Added on your server.")
        #expect(entryNone.imageName == nil)
        #expect(!entryNone.isAttention)
        #expect(!entryNone.isDimmed)

        let tool = ConnectorTool(name: "one", offeredAs: "mcp__one__one")
        let connectedOne = connector(
            id: "github",
            name: "GitHub",
            source: .managed,
            status: .connected,
            tools: [tool]
        )
        let entryOne = ConnectorDirectory.entry(for: connectedOne)
        #expect(entryOne.summary == "1 tool")
        #expect(entryOne.imageName == "Connectors/github")

        let connectedMany = connector(
            id: "many",
            name: "Many",
            source: .config,
            status: .connected,
            tools: [tool, tool, tool]
        )
        let entryMany = ConnectorDirectory.entry(for: connectedMany)
        #expect(entryMany.summary == "3 tools")
        #expect(entryMany.note == "Set in the server's configuration.")

        let errored = ConnectorDirectory.entry(for: connector(status: .error))
        #expect(errored.summary == "Couldn't connect")
        #expect(errored.note == "Added on your server.")
        #expect(errored.isAttention)

        let authError = Connector(
            id: "auth",
            name: "Auth",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .error,
            lastError: "The connector refused the credentials."
        )
        let authEntry = ConnectorDirectory.entry(for: authError)
        #expect(authEntry.summary == "Key no longer works")
        #expect(authEntry.isAttention)

        let disabled = ConnectorDirectory.entry(for: connector(status: .disabled))
        #expect(disabled.summary == "Turned off")

        let disconnected = ConnectorDirectory.entry(
            for: connector(status: .disconnected)
        )
        #expect(disconnected.summary == "Not connected yet")

        let unknown = ConnectorDirectory.entry(
            for: connector(source: .unknown("future"), status: .unknown("paused"))
        )
        #expect(unknown.summary == "Status unknown")
        #expect(unknown.note == "On your server.")
    }

    @Test func buildsPlannedEntries() throws {
        let info = try #require(ConnectorCatalog.all.first { $0.id == "github" })
        let entry = ConnectorDirectory.entry(for: info)
        #expect(entry.id == "planned:github")
        #expect(entry.name == "GitHub")
        #expect(entry.summary == info.summary)
        #expect(entry.note == "You can't connect this from the app yet.")
        #expect(entry.imageName == "Connectors/github")
    }

    @Test func serverSearchAndCategoryFilterInServerOrder() {
        let github = connector(
            id: "gh",
            name: "GitHub",
            tools: [ConnectorTool(name: "list_issues", offeredAs: "mcp__gh__list_issues")]
        )
        let cafe = connector(
            id: "cafe",
            name: "Café Notes",
            tools: [ConnectorTool(name: "search_docs", offeredAs: "mcp__cafe__search_docs")]
        )
        let custom = connector(
            id: "custom",
            name: "Custom",
            tools: [ConnectorTool(name: "run_tool", offeredAs: "mcp__custom__run_tool")]
        )
        let all = [github, custom, cafe]

        #expect(ConnectorDirectory.server(all, search: "", category: nil).map(\.id) == [
            "server:gh",
            "server:custom",
            "server:cafe",
        ])
        #expect(ConnectorDirectory.server(all, search: "  git  ", category: nil).map(\.id) == [
            "server:gh",
        ])
        #expect(ConnectorDirectory.server(all, search: "pull requests", category: nil).map(\.id) == [
            "server:gh",
        ])
        #expect(ConnectorDirectory.server(all, search: "list_issues", category: nil).map(\.id) == [
            "server:gh",
        ])
        #expect(ConnectorDirectory.server(all, search: "SEARCH_DOCS", category: nil).map(\.id) == [
            "server:cafe",
        ])
        #expect(ConnectorDirectory.server(all, search: "cafe", category: nil).map(\.id) == [
            "server:cafe",
        ])
        #expect(ConnectorDirectory.server(all, search: "custom", category: .work).isEmpty)
        #expect(ConnectorDirectory.server(all, search: "", category: .work).map(\.id) == [
            "server:gh",
        ])
        #expect(ConnectorDirectory.server(all, search: "", category: .mail).isEmpty)
        #expect(ConnectorDirectory.server(all, search: "zzz", category: nil).isEmpty)
    }

    @Test func plannedHidesMatchedConnectors() {
        let github = connector(name: "GitHub")
        let withoutMatch = ConnectorDirectory.planned([], search: "", category: nil)
        #expect(withoutMatch.count == ConnectorCatalog.all.count)
        #expect(withoutMatch.map(\.id).contains("planned:github"))
        #expect(withoutMatch.allSatisfy {
            $0.note == "You can't connect this from the app yet."
        })

        let planned = ConnectorDirectory.planned([github], search: "", category: nil)
        #expect(planned.count == ConnectorCatalog.all.count - 1)
        #expect(!planned.contains { $0.id == "planned:github" })
        #expect(planned.contains { $0.id == "planned:gmail" })

        #expect(ConnectorDirectory.planned([github], search: "git", category: nil).isEmpty)
        #expect(ConnectorDirectory.planned([], search: "git", category: nil).map(\.id) == [
            "planned:github",
        ])

        let work = ConnectorDirectory.planned([github], search: "", category: .work)
        #expect(!work.contains { $0.id == "planned:github" })
        #expect(work.contains { $0.id == "planned:slack" })
    }

    @Test func connectableAndSignInEntriesSplitTheCatalogue() throws {
        let github = connector(name: "GitHub")
        let connectable = ConnectorDirectory.connectable([], search: "", category: nil)
        #expect(connectable.map(\.id) == [
            "planned:home-assistant",
            "planned:notion",
            "planned:github",
            "planned:linear",
        ])
        #expect(connectable.allSatisfy { !$0.isAttention && !$0.isDimmed })
        #expect(ConnectorDirectory.connectable([github], search: "git", category: nil).isEmpty)

        let signIn = ConnectorDirectory.needsSignIn([github], search: "", category: nil)
        #expect(signIn.count == 8)
        #expect(!signIn.contains { $0.id == "planned:github" })
        #expect(signIn.contains { $0.id == "planned:gmail" })
        #expect(signIn.allSatisfy {
            $0.summary == "Needs a sign-in page" && $0.isDimmed && !$0.isAttention
        })
        #expect(ConnectorDirectory.needsSignIn([], search: "mail", category: .mail).map(\.id) == [
            "planned:gmail",
            "planned:outlook",
        ])
        #expect(ConnectorDirectory.needsSignIn([], search: "", category: .calendar).map(\.id) == [
            "planned:google-calendar",
        ])
    }

    @Test func lookupResolvesPrefixedIDsIgnoringSearchAndCategory() throws {
        let one = connector(id: "one", name: "Custom")
        let serverEntry = ConnectorDirectory.entry(id: "server:one", connectors: [one])
        #expect(serverEntry == ConnectorDirectory.entry(for: one))

        let info = try #require(ConnectorCatalog.all.first { $0.id == "github" })
        let plannedEntry = ConnectorDirectory.entry(id: "planned:github", connectors: [])
        #expect(plannedEntry == ConnectorDirectory.entry(for: info))
        #expect(ConnectorDirectory.entry(
            id: "planned:github",
            connectors: [connector(name: "GitHub")]
        ) == nil)

        #expect(ConnectorDirectory.entry(id: "server:missing", connectors: [one]) == nil)
        #expect(ConnectorDirectory.entry(id: "planned:missing", connectors: [one]) == nil)
        #expect(ConnectorDirectory.entry(id: "github", connectors: [one]) == nil)
    }
}
