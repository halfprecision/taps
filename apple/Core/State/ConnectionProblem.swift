import Foundation

public enum ConnectionProblem: Equatable, Sendable {
    case invalidAddress
    case offline
    case needsSecureAddress
    case cannotReach
    case notTaps
    case server(String?)

    public init(_ error: any Error) {
        if let taps = error as? TapsClientError {
            self.init(taps)
            return
        }
        if let urlError = error as? URLError {
            self.init(urlError)
            return
        }
        self = .server(nil)
    }

    public init(_ error: TapsClientError) {
        switch error {
        case .invalidAddress:
            self = .invalidAddress
        case .unreachable(.notConnectedToInternet), .unreachable(.dataNotAllowed):
            self = .offline
        case .unreachable(.appTransportSecurityRequiresSecureConnection):
            self = .needsSecureAddress
        case .unreachable:
            self = .cannotReach
        case .connectionDropped:
            self = .cannotReach
        case .invalidResponse:
            self = .notTaps
        case .attachmentTooLarge(limitBytes: _):
            self = .server("The file is too big.")
        case .server(status: 404, code: _, message: _):
            self = .notTaps
        case .server(status: _, code: _, message: let message):
            self = .server(message)
        case .turnInProgress:
            self = .server(nil)
        }
    }

    public init(_ error: URLError) {
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed:
            self = .offline
        case .appTransportSecurityRequiresSecureConnection:
            self = .needsSecureAddress
        default:
            self = .cannotReach
        }
    }

    public var title: String {
        switch self {
        case .invalidAddress:
            return "That address doesn't look right"
        case .offline:
            return "You're offline"
        case .needsSecureAddress:
            return "This address needs https"
        case .cannotReach:
            return "Can't reach the server"
        case .notTaps:
            return "That isn't a Taps server"
        case .server:
            return "The server had a problem"
        }
    }

    public var advice: String {
        switch self {
        case .invalidAddress:
            return "Use something like \(SetupModel.addressExample)."
        case .offline:
            return "Taps will be here when you're back."
        case .needsSecureAddress:
            return "Plain http works for servers on your own network."
        case .cannotReach:
            return "Check that it is running and that this device is on the same network."
        case .notTaps:
            return "Something answered, but not Taps. Check the address."
        case .server(let message):
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
            return "Try again in a moment."
        }
    }
}
