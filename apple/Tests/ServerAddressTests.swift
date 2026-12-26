import Foundation
import Testing
@testable import TapsCore

struct ServerAddressTests {
    @Test func trimsWhitespaceAndDefaultsToHTTP() throws {
        let address = try ServerAddress("  localhost:8787  ")
        #expect(address.url.absoluteString == "http://localhost:8787")
    }

    @Test func normalizesCaseSchemeHostAndTrailingSlashes() throws {
        let a = try ServerAddress("LOCALHOST:8787/")
        let b = try ServerAddress("http://localhost:8787")
        #expect(a == b)
        #expect(a.url == b.url)
        #expect(a.url.absoluteString == "http://localhost:8787")
    }

    @Test func keepsSchemePortAndPathPrefix() throws {
        let address = try ServerAddress("  HTTPS://Example.COM:9443/base/path///  ")
        #expect(address.url.absoluteString == "https://example.com:9443/base/path")
    }

    @Test func rejectsInvalidAddresses() {
        let invalid = [
            "",
            "   ",
            "ftp://example.com",
            "http://",
            "http:///path",
            "http://user@example.com",
            "http://user:pass@example.com",
            "http://example.com/?q=1",
            "http://example.com/#fragment",
            "http://exa mple.com",
        ]
        for text in invalid {
            do {
                _ = try ServerAddress(text)
                Issue.record("Expected \(text) to be invalid")
            } catch let error as TapsClientError {
                #expect(error == .invalidAddress)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }
}
