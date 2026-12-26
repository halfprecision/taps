import Foundation
import Testing
@testable import TapsCore

struct ServerAddressStoreTests {
    @Test func roundTripsAndIgnoresUnreadableValues() throws {
        let suite = "TapsTests.\(UUID().uuidString)"
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let store = UserDefaultsServerAddressStore(suiteName: suite)
        let address = try ServerAddress("http://localhost:8787/")

        #expect(store.load() == nil)
        store.save(address)
        #expect(store.load() == address)

        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set("ftp://example.test", forKey: "serverAddress")
        #expect(store.load() == nil)

        defaults.set(Data([0xFF, 0x00]), forKey: "serverAddress")
        #expect(store.load() == nil)
    }
}
