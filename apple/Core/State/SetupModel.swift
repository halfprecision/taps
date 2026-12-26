import Foundation
import Observation

@MainActor
@Observable
public final class SetupModel {
    public enum Step: Equatable, Sendable {
        case address
        case assistant
    }

    public nonisolated static var defaultAddress: String {
        #if os(macOS)
        return "http://localhost:8787"
        #else
        return ""
        #endif
    }

    public nonisolated static var addressExample: String {
        #if os(macOS)
        return "http://localhost:8787"
        #else
        return "http://my-server:8787"
        #endif
    }

    public private(set) var step: Step
    public private(set) var showsWelcome: Bool

    private var addressStorage: String

    public var addressText: String {
        get {
            addressStorage
        }
        set {
            if newValue != addressStorage {
                problem = nil
            }
            addressStorage = newValue
        }
    }

    public private(set) var providers: [Provider]
    public private(set) var isWorking = false
    public private(set) var problem: ConnectionProblem?

    private let onConnect: @MainActor (String) async -> ConnectionProblem?
    private let onFinish: @MainActor (String, String) async -> ConnectionProblem?

    public init(
        step: Step = .address,
        addressText: String = SetupModel.defaultAddress,
        providers: [Provider] = [],
        showsWelcome: Bool = false,
        onConnect: @escaping @MainActor (String) async -> ConnectionProblem? = { _ in nil },
        onFinish: @escaping @MainActor (String, String) async -> ConnectionProblem? = { _, _ in nil }
    ) {
        self.step = step
        self.showsWelcome = showsWelcome
        self.addressStorage = addressText
        self.providers = providers
        self.onConnect = onConnect
        self.onFinish = onFinish
    }

    public var canContinue: Bool {
        switch step {
        case .address:
            return !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .assistant:
            return false
        }
    }

    public func begin() {
        showsWelcome = false
    }

    public func submit() async {
        guard step == .address, canContinue, !isWorking else {
            return
        }
        isWorking = true
        problem = nil
        let result = await onConnect(addressText)
        if let result {
            problem = result
        }
        isWorking = false
    }

    public func retry() async {
        guard !isWorking else {
            return
        }
        isWorking = true
        problem = nil
        let result = await onConnect(addressText)
        if let result {
            problem = result
        }
        isWorking = false
    }

    public func back() {
        switch step {
        case .assistant:
            step = .address
            problem = nil
        case .address:
            showsWelcome = true
        }
    }

    public func finish(provider: String, model: String) async -> ConnectionProblem? {
        guard !isWorking else {
            return .server(nil)
        }
        isWorking = true
        problem = nil
        let result = await onFinish(provider, model)
        if let result {
            problem = result
        }
        isWorking = false
        return result
    }
}
