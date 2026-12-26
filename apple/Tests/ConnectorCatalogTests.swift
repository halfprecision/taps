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
