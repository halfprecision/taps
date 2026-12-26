import Foundation

public enum TapsClientError: Error, Equatable, Sendable {
    case invalidAddress
    case unreachable(URLError.Code)
    case turnInProgress
    case server(status: Int, code: String?, message: String?)
    case invalidResponse(String)
    case connectionDropped
}
