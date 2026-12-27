import Foundation

extension TapsClient {
    public func search(
        query: String,
        types: [SearchResultType]? = nil,
        limit: Int? = nil,
        adminToken: String? = nil
    ) async throws -> SearchResponse {
        var queryItems: [URLQueryItem] = [URLQueryItem(name: "q", value: query)]
        if let types {
            let joined = types.map(\.queryName).joined(separator: ",")
            queryItems.append(URLQueryItem(name: "types", value: joined))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let url = Self.pageURL(
            address.url.appending(components: "v1", "search"),
            queryItems: queryItems
        )
        let request = makeRequest(method: "GET", url: url, adminToken: adminToken)
        return try await send(request, as: SearchResponse.self)
    }
}
