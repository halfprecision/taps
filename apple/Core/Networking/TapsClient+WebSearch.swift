import Foundation

extension TapsClient {
    public func webSearchSettings(adminToken: String? = nil) async throws -> WebSearchConfigResponse {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "web"),
            adminToken: adminToken
        )
        return try await send(request, as: WebSearchConfigResponse.self)
    }

    public func updateWebSearchSettings(
        _ patch: WebSearchSettingsPatch,
        adminToken: String? = nil
    ) async throws -> WebSearchConfigResponse {
        let body: Data
        do {
            body = try JSONEncoder().encode(patch)
        } catch {
            throw TapsClientError.invalidResponse("Could not encode the request body.")
        }
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "web"),
            body: body,
            adminToken: adminToken
        )
        return try await send(request, as: WebSearchConfigResponse.self)
    }
}
