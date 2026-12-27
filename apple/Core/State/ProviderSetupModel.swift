import Foundation
import Observation

@MainActor
@Observable
public final class ProviderSetupModel {
    public enum Purpose: Equatable, Sendable {
        case firstRun
        case settings
    }

    public enum Step: Equatable, Sendable {
        case choose
        case key
        case checking
        case model
    }

    public enum Activity: Equatable, Sendable {
        case idle
        case looking
        case checking
        case trying
        case saving
    }

    public enum Choice: Equatable, Sendable {
        case preset(ProviderPreset)
        case detected(DetectedProvider)
        case saved(Provider)
        case custom
    }

    public struct CurrentModel: Equatable, Sendable {
        public let provider: String
        public let model: String

        public init(provider: String, model: String) {
            self.provider = provider
            self.model = model
        }
    }

    public let manager: ProvidersModel
    public let purpose: Purpose
    public let current: CurrentModel?

    public private(set) var step: Step = .choose
    public private(set) var activity: Activity = .idle
    public private(set) var choice: Choice?
    public private(set) var problem: String?
    public private(set) var problemIsKey = false
    public private(set) var check: ProviderCheckResult?
    public private(set) var models: [ProviderModelInfo] = []
    public private(set) var isFinished = false
    public var customKind: String = "chat-completions"
    public var reasoningEffort: ReasoningEffort? = nil

    @ObservationIgnored private let onUse: @MainActor (_ provider: String, _ model: String) async -> ConnectionProblem?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastCheck: ProviderCheck?
    @ObservationIgnored private var lastCheckKeySent = false
    @ObservationIgnored private var verifiedModel: String?
    @ObservationIgnored private var isResetting = false

    private var keyStorage = ""
    private var nameStorage = ""
    private var addressStorage = ""
    private var modelStorage = ""
    private var selectedModelStorage: String?
    private var typesModelStorage = false
    private var searchStorage = ""

    public init(
        manager: ProvidersModel,
        purpose: Purpose,
        current: CurrentModel? = nil,
        onUse: @escaping @MainActor (_ provider: String, _ model: String) async -> ConnectionProblem?
    ) {
        self.manager = manager
        self.purpose = purpose
        self.current = current
        self.onUse = onUse
    }

    public var keyText: String {
        get {
            keyStorage
        }
        set {
            guard newValue != keyStorage else {
                return
            }
            keyStorage = newValue
            if !isResetting {
                clearAfterFieldEdit()
            }
        }
    }

    public var nameText: String {
        get {
            nameStorage
        }
        set {
            guard newValue != nameStorage else {
                return
            }
            nameStorage = newValue
            if !isResetting {
                clearAfterFieldEdit()
            }
        }
    }

    public var addressText: String {
        get {
            addressStorage
        }
        set {
            guard newValue != addressStorage else {
                return
            }
            addressStorage = newValue
            if !isResetting {
                clearAfterFieldEdit()
            }
        }
    }

    public var modelText: String {
        get {
            modelStorage
        }
        set {
            guard newValue != modelStorage else {
                return
            }
            modelStorage = newValue
            if !isResetting {
                clearModelProblem()
            }
        }
    }

    public var selectedModel: String? {
        get {
            selectedModelStorage
        }
        set {
            guard newValue != selectedModelStorage else {
                return
            }
            selectedModelStorage = newValue
            if !isResetting {
                clearModelProblem()
            }
        }
    }

    public var typesModel: Bool {
        get {
            typesModelStorage
        }
        set {
            guard newValue != typesModelStorage else {
                return
            }
            typesModelStorage = newValue
            if !isResetting {
                clearModelProblem()
            }
        }
    }

    public var searchText: String {
        get {
            searchStorage
        }
        set {
            searchStorage = newValue
        }
    }

    public var savedChoices: [Provider] {
        guard purpose == .firstRun else {
            return []
        }
        let reusableIDs = Set(
            manager.detected.filter { $0.isUsable }.compactMap { $0.providerId }
        )
        return (manager.listing?.providers ?? []).filter { provider in
            provider.available != false
                && provider.enabled != false
                && !reusableIDs.contains(provider.id)
        }
    }

    public var detectedChoices: [DetectedProvider] {
        switch purpose {
        case .firstRun:
            return manager.detected
        case .settings:
            return manager.detected.filter { $0.providerId == nil }
        }
    }

    public var presetChoices: [ProviderPreset] {
        guard manager.canManage else {
            return []
        }
        let hasOllamaDetected = manager.detected.contains { $0.preset == "ollama" }
        return manager.presets.filter { preset in
            if preset.id == "ollama" && hasOllamaDetected {
                return false
            }
            return true
        }
    }

    public var offersCustom: Bool {
        manager.canManage
    }

    public var filteredModels: [ProviderModelInfo] {
        let query = searchStorage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return models
        }
        return models.filter { info in
            info.name.range(of: query, options: [.caseInsensitive]) != nil
                || info.id.range(of: query, options: [.caseInsensitive]) != nil
        }
    }

    public var chosenModel: String? {
        let raw = typesModelStorage ? modelStorage : (selectedModelStorage ?? "")
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var effectiveKind: String {
        switch choice {
        case .preset(let preset):
            return preset.kind
        case .detected(let detected):
            return detected.kind
        case .saved(let provider):
            return provider.kind ?? "chat-completions"
        case .custom:
            return customKind
        case .none:
            return "chat-completions"
        }
    }

    private var reasoningEffortForDraft: ReasoningEffort? {
        effectiveKind == "openai-responses" ? reasoningEffort : nil
    }

    public var canContinue: Bool {
        guard activity == .idle else {
            return false
        }
        switch step {
        case .choose, .checking:
            return false
        case .key:
            guard !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            switch choice {
            case .preset(let preset):
                if preset.needsKey && keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
                return true
            case .custom:
                return !nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .detected, .saved, .none:
                return false
            }
        case .model:
            guard let chosen = chosenModel else {
                return false
            }
            return chosen.count >= 1 && chosen.count <= 200
        }
    }

    public var onlyProvider: Bool {
        let ownID: String?
        switch choice {
        case .saved(let provider):
            ownID = provider.id
        case .detected(let detected):
            ownID = detected.providerId
        case .preset, .custom, .none:
            ownID = nil
        }
        let others = (manager.listing?.providers ?? []).filter { provider in
            provider.id != ownID
                && provider.enabled != false
                && provider.available != false
        }
        return others.isEmpty
    }

    public func start() async {
        let runGeneration = generation
        activity = .looking
        await manager.load()
        await manager.loadDetected()
        // Something may have been chosen while the server was still looking.
        guard runGeneration == generation else {
            return
        }
        activity = .idle
    }

    public func choose(_ choice: Choice) async {
        if case .detected(let detected) = choice, !detected.isUsable {
            return
        }
        generation += 1
        resetChoiceState()
        self.choice = choice
        activity = .idle
        switch choice {
        case .preset(let preset):
            isResetting = true
            nameStorage = preset.name
            addressStorage = preset.baseUrl
            isResetting = false
            step = .key
        case .custom:
            step = .key
        case .detected(let detected):
            isResetting = true
            models = detected.models
            let suggested = detected.suggestedModel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let suggestedValue = (suggested?.isEmpty ?? true) ? nil : suggested
            if detected.models.isEmpty {
                typesModelStorage = true
                modelStorage = suggestedValue ?? ""
                selectedModelStorage = suggestedValue
            } else {
                typesModelStorage = false
                selectedModelStorage = suggestedValue
            }
            isResetting = false
            step = .model
        case .saved(let provider):
            if manager.canCheck {
                step = .checking
                await performCheck(ProviderCheck(providerId: provider.id), keySent: false)
            } else {
                isResetting = true
                typesModelStorage = true
                modelStorage = provider.defaultModel ?? ""
                isResetting = false
                step = .model
            }
        }
    }

    public func continueFromKey() async {
        guard step == .key, canContinue else {
            return
        }
        guard manager.canCheck else {
            check = nil
            models = []
            selectedModelStorage = nil
            problem = nil
            problemIsKey = false
            lastCheck = nil
            lastCheckKeySent = false
            typesModelStorage = true
            step = .model
            return
        }
        let trimmedAddress = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let keySent = !trimmedKey.isEmpty
        let providerCheck = ProviderCheck(
            kind: effectiveKind,
            baseUrl: trimmedAddress,
            apiKey: keySent ? .set(trimmedKey) : .keep,
            reasoningEffort: reasoningEffortForDraft
        )
        if purpose == .firstRun {
            step = .checking
        }
        await performCheck(providerCheck, keySent: keySent)
    }

    public func retryCheck() async {
        guard activity == .idle, let lastCheck else {
            return
        }
        await performCheck(lastCheck, keySent: lastCheckKeySent)
    }

    public func showModels() {
        guard step == .checking, check != nil, activity == .idle else {
            return
        }
        step = .model
    }

    public func finish(use: Bool) async {
        guard step == .model, activity == .idle, let chosen = chosenModel, chosen.count <= 200 else {
            return
        }
        let runGeneration = generation
        problem = nil
        problemIsKey = false
        let existing = resolvedSavedProvider()
        if manager.canCheck && verifiedModel != chosen {
            activity = .trying
            let providerCheck = finishCheck(existing: existing, model: chosen)
            let keySent = finishKeySent(existing: existing)
            let outcome = await manager.check(providerCheck)
            guard runGeneration == generation else {
                return
            }
            switch outcome {
            case .passed:
                verifiedModel = chosen
            case .refused(let code, let message):
                let described = ProviderProblemText.describe(
                    code: code,
                    message: message,
                    name: effectiveName,
                    keySent: keySent
                )
                problem = described.text
                problemIsKey = described.isKey
                activity = .idle
                return
            case .failed(let message):
                problem = message
                problemIsKey = false
                activity = .idle
                return
            case .needsAdminToken:
                problem = manager.problem ?? "Enter the admin token."
                problemIsKey = false
                activity = .idle
                return
            case .cancelled:
                activity = .idle
                return
            }
        }
        guard runGeneration == generation else {
            return
        }
        var savedProvider = existing
        if let existing {
            choice = .saved(existing)
        }
        if savedProvider == nil {
            activity = .saving
            let draft = makeDraft(model: chosen)
            let saved = await manager.save(draft, editing: nil)
            guard runGeneration == generation else {
                return
            }
            guard let saved else {
                if Task.isCancelled {
                    activity = .idle
                    return
                }
                problem = manager.problem ?? "The provider could not be saved."
                problemIsKey = false
                activity = .idle
                return
            }
            choice = .saved(saved)
            savedProvider = saved
        }
        guard let provider = savedProvider else {
            activity = .idle
            return
        }
        if use {
            activity = .saving
            let result = await onUse(provider.id, chosen)
            guard runGeneration == generation else {
                return
            }
            if let result {
                problem = "\(result.title). \(result.advice)"
                problemIsKey = false
                activity = .idle
                return
            }
        }
        clearSecrets()
        activity = .idle
        isFinished = true
    }

    @discardableResult
    public func back() -> Bool {
        if activity == .trying || activity == .saving {
            return true
        }
        guard step != .choose else {
            return false
        }
        generation += 1
        activity = .idle
        problem = nil
        problemIsKey = false
        switch step {
        case .choose:
            return false
        case .key:
            step = .choose
            isResetting = true
            keyStorage = ""
            isResetting = false
            clearAfterFieldEdit()
            return true
        case .checking, .model:
            step = predecessorStep()
            return true
        }
    }

    public func cancel() {
        generation += 1
        activity = .idle
        clearSecrets()
        manager.tokenText = ""
    }

    private func performCheck(_ providerCheck: ProviderCheck, keySent: Bool) async {
        let runGeneration = generation
        lastCheck = providerCheck
        lastCheckKeySent = keySent
        check = nil
        models = []
        selectedModelStorage = nil
        verifiedModel = nil
        problem = nil
        problemIsKey = false
        activity = .checking
        let outcome = await manager.check(providerCheck)
        guard runGeneration == generation else {
            return
        }
        switch outcome {
        case .passed(let result):
            applyCheckResult(result)
            activity = .idle
            if purpose == .settings {
                step = .model
            }
        case .refused(let code, let message):
            let described = ProviderProblemText.describe(
                code: code,
                message: message,
                name: effectiveName,
                keySent: keySent
            )
            problem = described.text
            problemIsKey = described.isKey
            activity = .idle
        case .failed(let message):
            problem = message
            problemIsKey = false
            activity = .idle
        case .needsAdminToken:
            problem = manager.problem ?? "Enter the admin token."
            problemIsKey = false
            activity = .idle
        case .cancelled:
            activity = .idle
        }
    }

    private func applyCheckResult(_ result: ProviderCheckResult) {
        check = result
        models = result.models
        problem = nil
        problemIsKey = false
        searchStorage = ""
        let ids = Set(result.models.map(\.id))
        let saved = resolvedSavedProvider()
        var candidate: String?
        if let current,
           let saved,
           current.provider == saved.id,
           ids.contains(current.model) {
            candidate = current.model
        }
        if candidate == nil,
           let savedModel = saved?.defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !savedModel.isEmpty,
           ids.contains(savedModel) {
            candidate = savedModel
        }
        if candidate == nil,
           let suggested = result.suggestedModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suggested.isEmpty,
           ids.contains(suggested) {
            candidate = suggested
        }
        if result.models.isEmpty {
            typesModelStorage = true
            selectedModelStorage = nil
        } else {
            typesModelStorage = false
            selectedModelStorage = candidate
        }
    }

    private func resolvedSavedProvider() -> Provider? {
        switch choice {
        case .saved(let provider):
            return provider
        case .detected(let detected):
            guard let providerId = detected.providerId else {
                return nil
            }
            return (manager.listing?.providers ?? []).first { provider in
                provider.id == providerId && provider.enabled != false
            }
        case .preset, .custom, .none:
            return nil
        }
    }

    private var effectiveName: String? {
        switch choice {
        case .preset, .custom, .none:
            return nameText
        case .detected(let detected):
            return detected.name
        case .saved(let provider):
            return provider.name ?? provider.id
        }
    }

    private func finishCheck(existing: Provider?, model: String) -> ProviderCheck {
        if let existing {
            return ProviderCheck(providerId: existing.id, model: model)
        }
        switch choice {
        case .saved(let provider):
            return ProviderCheck(providerId: provider.id, model: model)
        case .detected(let detected):
            if detected.kind == "chat-completions" || detected.kind == "openai-responses" {
                let baseUrl = detected.baseUrl ?? addressText.trimmingCharacters(in: .whitespacesAndNewlines)
                return ProviderCheck(
                    kind: detected.kind,
                    baseUrl: baseUrl,
                    model: model,
                    reasoningEffort: reasoningEffortForDraft
                )
            }
            return ProviderCheck(kind: detected.kind, model: model)
        case .preset, .custom, .none:
            let trimmedKey = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedAddress = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
            return ProviderCheck(
                kind: effectiveKind,
                baseUrl: trimmedAddress,
                model: model,
                apiKey: trimmedKey.isEmpty ? .keep : .set(trimmedKey),
                reasoningEffort: reasoningEffortForDraft
            )
        }
    }

    private func finishKeySent(existing: Provider?) -> Bool {
        if existing != nil {
            return false
        }
        switch choice {
        case .preset, .custom, .none:
            return !keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .detected, .saved:
            return false
        }
    }

    private func makeDraft(model: String) -> ProviderDraft {
        var draft = ProviderDraft()
        switch choice {
        case .preset, .custom, .none:
            draft.kind = effectiveKind
            draft.name = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.baseUrl = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.apiKey = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.enabled = true
            draft.reasoningEffort = reasoningEffortForDraft
        case .detected(let detected):
            draft.kind = detected.kind
            draft.name = detected.name
            draft.baseUrl = detected.baseUrl ?? ""
            draft.apiKey = ""
            draft.enabled = true
            draft.reasoningEffort = reasoningEffortForDraft
        case .saved(let provider):
            draft = ProviderDraft(provider: provider)
            draft.enabled = true
            draft.reasoningEffort = provider.reasoningEffort ?? reasoningEffortForDraft
        }
        draft.removesKey = false
        draft.defaultModel = model
        return draft
    }

    private func predecessorStep() -> Step {
        switch choice {
        case .preset, .custom:
            return .key
        case .detected, .saved, .none:
            return .choose
        }
    }

    private func resetChoiceState() {
        isResetting = true
        keyStorage = ""
        nameStorage = ""
        addressStorage = ""
        modelStorage = ""
        selectedModelStorage = nil
        typesModelStorage = false
        searchStorage = ""
        isResetting = false
        check = nil
        problem = nil
        problemIsKey = false
        models = []
        lastCheck = nil
        lastCheckKeySent = false
        verifiedModel = nil
        isFinished = false
        customKind = "chat-completions"
        reasoningEffort = nil
    }

    private func clearAfterFieldEdit() {
        check = nil
        problem = nil
        problemIsKey = false
        models = []
        selectedModelStorage = nil
        lastCheck = nil
        lastCheckKeySent = false
        verifiedModel = nil
    }

    private func clearModelProblem() {
        problem = nil
        problemIsKey = false
    }

    private func clearSecrets() {
        isResetting = true
        keyStorage = ""
        isResetting = false
    }
}
