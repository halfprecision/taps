import Foundation
import Testing
@testable import TapsCore

struct ConnectorCatalogTests {
    @Test func catalogueHasUniqueIdsAndEveryAssetName() {
        let all = ConnectorCatalog.all
        #expect(all.count == 12)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.first?.id == "gmail")
        #expect(all.last?.id == "dropbox")
        for info in all {
            #expect(info.imageName == "Connectors/" + info.id)
            #expect(!info.name.isEmpty)
            #expect(!info.summary.isEmpty)
        }
    }

    @Test func presetsHaveExpectedDetails() throws {
        #expect(ConnectorService.presets.map(\.id) == [
            "github", "linear", "notion", "home-assistant",
        ])
        let github = try #require(ConnectorService.preset(id: "github"))
        #expect(github.name == "GitHub")
        #expect(github.url == "https://api.githubcopilot.com/mcp/")
        #expect(github.keyUrl?.absoluteString == "https://github.com/settings/personal-access-tokens")
        #expect(github.hint == "“Read issues” is enough to start.")
        #expect(!github.needsAddress)
        #expect(github.hasKeyPage)

        let linear = try #require(ConnectorService.preset(id: "linear"))
        #expect(linear.url == "https://mcp.linear.app/mcp")
        #expect(linear.keyUrl?.absoluteString == "https://linear.app/settings/account/security")
        #expect(linear.hint == "A read-only key is enough to start.")

        let notion = try #require(ConnectorService.preset(id: "notion"))
        #expect(notion.url == "https://mcp.notion.com/mcp")
        #expect(notion.keyUrl?.absoluteString == "https://www.notion.so/profile/integrations")
        #expect(notion.hint == "A workspace owner has to make it.")

        let home = try #require(ConnectorService.preset(id: "home-assistant"))
        #expect(home.url == nil)
        #expect(home.needsAddress)
        #expect(home.placeholder == "http://homeassistant.local:8123/api/mcp")
        #expect(home.keyUrl == nil)
        #expect(!home.hasKeyPage)
        #expect(home.hint == "Make a long-lived access token in your Home Assistant profile, under Security.")
        #expect(ConnectorService.authorizationHeaders(key: "secret") == [
            "Authorization": "Bearer secret",
        ])
        #expect(ConnectorService.match(host: "MCP.LINEAR.APP")?.id == "linear")
        #expect(ConnectorService.match(host: "example.com") == nil)
    }

    @Test func catalogueMarksSignInServicesAndReasons() throws {
        let github = try #require(ConnectorCatalog.all.first { $0.id == "github" })
        #expect(!github.needsSignIn)
        #expect(github.reason.isEmpty)
        for id in ["gmail", "google-calendar", "google-drive"] {
            let info = try #require(ConnectorCatalog.all.first { $0.id == id })
            #expect(info.needsSignIn)
            #expect(info.reason == "Google doesn't hand out simple keys for this. Taps can't open such a sign-in yet.")
        }
        let slack = try #require(ConnectorCatalog.all.first { $0.id == "slack" })
        #expect(slack.needsSignIn)
        #expect(slack.reason == "Slack only lets apps in through its own sign-in page. Taps can't open such a sign-in yet.")
        for id in ["linear", "notion", "home-assistant"] {
            let info = try #require(ConnectorCatalog.all.first { $0.id == id })
            #expect(!info.needsSignIn)
        }
    }

    @Test func searchIsCaseInsensitiveAndFiltersByCategory() {
        #expect(ConnectorCatalog.search("GITH", category: nil).map(\.id) == ["github"])
        #expect(ConnectorCatalog.search("google calendar", category: nil).map(\.id) == ["google-calendar"])
        #expect(ConnectorCatalog.search("draft mail", category: nil).map(\.id) == ["gmail", "outlook"])
        #expect(ConnectorCatalog.search("", category: .music).map(\.id) == ["spotify"])
        #expect(ConnectorCatalog.search("mail", category: .mail).map(\.id) == ["gmail", "outlook"])
        #expect(ConnectorCatalog.search("  slack  ", category: .work).map(\.id) == ["slack"])
        #expect(ConnectorCatalog.search("zzz", category: nil).isEmpty)
        #expect(ConnectorInfo.Category.allCases.map(\.title) == [
            "Mail", "Calendar", "Home", "Files", "Work", "Music",
        ])
    }
}
