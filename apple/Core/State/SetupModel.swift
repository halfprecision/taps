import Foundation
import Observation

@MainActor
@Observable
public final class SetupModel {
    public enum Step: Equatable, Sendable {
        case address
        case assistant
    }

    public private(set) var step: Step

    private var addressStorage: String
    private var selectedProviderStorage: String?
    private var modelTextStorage: String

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

    public var selectedProvider: String? {
        get {
            selectedProviderStorage
        }
        set {
            if newValue != selectedProviderStorage {
                problem = nil
            }
            selectedProviderStorage = newValue
        }
    }

    public var modelText: String {
        get {
            modelTextStorage
        }
        set {
            if newValue != modelTextStorage {
                problem = nil
            }
            modelTextStorage = newValue
        }
    }

    public private(set) var providers: [Provider]
    public private(set) var isWorking = false
    public private(set) var problem: ConnectionProblem?

    private let onConnect: @MainActor (String) async -> ConnectionProblem?
    private let onFinish: @MainActor (String, String) async -> ConnectionProblem?

    public init(
        step: Step = .address,
        addressText: String = "http://localhost:8787",
        providers: [Provider] = [],
        onConnect: @escaping @MainActor (String) async -> ConnectionProblem? = { _ in nil },
        onFinish: @escaping @MainActor (String, String) async -> ConnectionProblem? = { _, _ in nil }
    ) {
        self.step = step
        self.addressStorage = addressText
        self.providers = providers
        self.selectedProviderStorage = providers.first?.id
        self.modelTextStorage = ""
        self.onConnect = onConnect
        self.onFinish = onFinish
    }

    public var canContinue: Bool {
        switch step {
        case .address:
            return !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .assistant:
            guard let selectedProvider,
                  !selectedProvider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            let trimmedModel = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedModel.count >= 1 && trimmedModel.count <= 200
        }
    }

    public func submit() async {
        guard canContinue, !isWorking else {
            return
        }
        isWorking = true
        problem = nil
        let result = await runSubmit()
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
        guard step == .assistant else {
            return
        }
        step = .address
        problem = nil
    }

    public func use(_ provider: Provider) async {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        selectedProvider = provider.id
        modelText = provider.defaultModel ?? ""
        if canContinue {
            await submit()
        }
    }

    public func chooseProvider(_ id: String) {
        guard let provider = providers.first(where: { $0.id == id }) else {
            return
        }
        selectedProvider = id
        if let model = provider.defaultModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelText = model
        }
    }

    private func runSubmit() async -> ConnectionProblem? {
        switch step {
        case .address:
            return await onConnect(addressText)
        case .assistant:
            if providers.isEmpty {
                return await onConnect(addressText)
            }
            guard let selectedProvider else {
                return nil
            }
            return await onFinish(selectedProvider, modelText)
        }
    }
}
