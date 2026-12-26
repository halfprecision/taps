import Foundation

public struct ServerAddress: Hashable, Sendable {
    public let url: URL

    public init(_ text: String) throws {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.contains("://") {
            candidate = "http://" + candidate
        }
        guard !candidate.contains("?"),
              !candidate.contains("#"),
              var components = URLComponents(string: candidate) else {
            throw TapsClientError.invalidAddress
        }
        guard let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw TapsClientError.invalidAddress
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            throw TapsClientError.invalidAddress
        }
        guard let host = components.host?.lowercased(),
              !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }) else {
            throw TapsClientError.invalidAddress
        }
        components.scheme = scheme
        components.host = host
        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.percentEncodedPath = path
        guard let url = components.url else {
            throw TapsClientError.invalidAddress
        }
        self.url = url
    }
}
