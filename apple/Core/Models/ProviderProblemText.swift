import Foundation

public struct ProviderProblem: Equatable, Sendable {
    public let text: String
    public let isKey: Bool

    public init(text: String, isKey: Bool = false) {
        self.text = text
        self.isKey = isKey
    }
}

public enum ProviderProblemText {
    public static func describe(
        code: String,
        message: String?,
        name: String?,
        keySent: Bool
    ) -> ProviderProblem {
        let trimmedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let providerName = trimmedName.isEmpty ? "The provider" : trimmedName
        let trimmedMessage = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch code {
        case "provider_auth":
            if keySent {
                return ProviderProblem(
                    text: "\(providerName) did not accept this key. Check that you copied all of it.",
                    isKey: true
                )
            }
            if !trimmedMessage.isEmpty {
                return ProviderProblem(text: trimmedMessage)
            }
            return ProviderProblem(text: "\(providerName) asks for a sign-in or a key.")
        case "provider_rate_limited":
            return ProviderProblem(
                text: "\(providerName) is refusing requests for now. Check your limits there, then try again."
            )
        case "provider_credit":
            return ProviderProblem(text: "\(providerName) asks for more credit. Check your balance there.")
        case "provider_unreachable", "provider_unavailable", "provider_timeout":
            return ProviderProblem(
                text: "Your server could not reach \(trimmedName.isEmpty ? "the provider" : trimmedName). Try again in a moment."
            )
        case "model_not_usable":
            return ProviderProblem(text: "This model can't be used with Taps. Choose another one.")
        default:
            if !trimmedMessage.isEmpty {
                return ProviderProblem(text: trimmedMessage)
            }
            return ProviderProblem(text: "\(providerName) did not answer as expected.")
        }
    }
}
