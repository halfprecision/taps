import Foundation
import Observation

@MainActor
@Observable
public final class ConnectorAddModel {
    public enum Target: Equatable, Sendable {
        case preset(ConnectorPreset)
        case custom

        public var identifier: String {
            switch self {
            case .preset(let preset):
                return "preset:" + preset.id
            case .custom:
                return "custom"
            }
        }
    }

    public enum Step: Equatable, Sendable {
        case choose
        case details(Target)
        case connecting
        case connected(Connector)
        case needsAttention(Connector)
    }

    public let manager: ConnectorsModel
    public private(set) var step: Step = .choose
    public private(set) var target: Target?
    public private(set) var problem: String?
    public private(set) var isFinished = false

    private var addressStorage = ""
    private var keyStorage = ""
    private var nameStorage = ""

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isResetting = false

    public init(manager: ConnectorsModel, target: Target? = nil) {
        self.manager = manager
        if let target {
            self.target = target
            self.step = .details(target)
            configureFields(for: target)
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
                clearProblem()
            }
        }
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
                clearProblem()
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
                clearProblem()
            }
        }
    }

    public var preset: ConnectorPreset? {
        if case .preset(let preset) = target {
            return preset
        }
        return nil
    }

    public var isCustom: Bool {
        if case .custom = target {
            return true
        }
        return false
    }

    public var isConnecting: Bool {
        if case .connecting = step {
            return true
        }
        return false
    }

    public var effectiveName: String {
        let trimmed = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        switch target {
        case .preset(let preset):
            return preset.name
        case .custom:
            return ConnectorValidation.host(of: addressStorage) ?? ""
        case .none:
            return ""
        }
    }

    public var targetName: String {
        switch target {
        case .preset(let preset):
            return preset.name
        case .custom:
            let name = effectiveName
            return name.isEmpty ? "your server" : name
        case .none:
            return "your server"
        }
    }

    public var stepKey: String {
        switch step {
        case .choose:
            return "choose"
        case .details(let target):
            return "details:" + target.identifier
        case .connecting:
            return "connecting"
        case .connected(let connector):
            return "connected:" + connector.id
        case .needsAttention(let connector):
            return "attention:" + connector.id
        }
    }

    public var canConnect: Bool {
        validationProblem() == nil
    }

    public func validationProblem() -> String? {
        guard let target else {
            return "Choose what to connect."
        }
        if let addressProblem = ConnectorValidation.addressProblem(addressText) {
            return addressProblem
        }
        let keyRequired: Bool
        switch target {
        case .preset:
            keyRequired = true
        case .custom:
            keyRequired = false
        }
        if let keyProblem = ConnectorValidation.keyProblem(keyText, required: keyRequired) {
            return keyProblem
        }
        return ConnectorValidation.nameProblem(effectiveName)
    }

    public func choose(_ target: Target) {
        guard !isConnecting else {
            return
        }
        generation += 1
        isFinished = false
        problem = nil
        manager.clearProblem()
        self.target = target
        configureFields(for: target)
        step = .details(target)
    }

    public func choosePreset(_ preset: ConnectorPreset) {
        choose(.preset(preset))
    }

    public func chooseCustom() {
        choose(.custom)
    }

    public func clearProblem() {
        problem = nil
        manager.clearProblem()
    }

    public func reset() {
        generation += 1
        isFinished = false
        isResetting = true
        addressStorage = ""
        keyStorage = ""
        nameStorage = ""
        isResetting = false
        target = nil
        problem = nil
        manager.clearProblem()
        manager.tokenText = ""
        step = .choose
    }

    public func cancel() {
        generation += 1
        isResetting = true
        keyStorage = ""
        isResetting = false
        problem = nil
        manager.clearProblem()
        manager.tokenText = ""
    }

    @discardableResult
    public func back() -> Bool {
        if isConnecting {
            return true
        }
        switch step {
        case .choose:
            return false
        case .details:
            generation += 1
            clearKeyStorage()
            target = nil
            problem = nil
            manager.clearProblem()
            step = .choose
            return true
        case .connecting, .connected, .needsAttention:
            return false
        }
    }

    public func connect() async {
        guard !isConnecting else {
            return
        }
        if case .needsAttention(let connector) = step {
            await retry(connector)
            return
        }
        guard case .details(let target) = step else {
            return
        }
        if let firstProblem = validationProblem() {
            problem = firstProblem
            return
        }
        let address = ConnectorValidation.normalizedAddress(addressText)
        let key = ConnectorValidation.normalizedKey(keyText)
        let headers: [String: String]
        if key.isEmpty {
            headers = [:]
        } else {
            headers = ConnectorService.authorizationHeaders(key: key)
        }
        let create = ConnectorCreate(
            name: effectiveName,
            enabled: true,
            connection: .http(url: address, headers: headers)
        )
        let runGeneration = generation
        problem = nil
        manager.clearProblem()
        step = .connecting
        let beforeIDs = Set(manager.connectors.map(\.id))
        let created = await manager.create(create)
        guard runGeneration == generation else {
            return
        }
        if let created {
            applyCreated(created)
            return
        }
        if Task.isCancelled {
            if case .connecting = step {
                step = .details(target)
            }
            return
        }
        let matches = manager.connectors.filter { connector in
            !beforeIDs.contains(connector.id)
                && ConnectorValidation.normalizedAddress(connector.url ?? "") == address
        }
        if matches.count == 1, let adopted = matches.first {
            applyCreated(adopted)
            return
        }
        if case .connecting = step {
            step = .details(target)
        }
        problem = manager.problem ?? "The connector could not be added."
    }

    public func retry() async {
        await connect()
    }

    public func keep() {
        guard case .needsAttention = step else {
            return
        }
        clearKeyStorage()
        problem = nil
        manager.clearProblem()
        isFinished = true
    }

    @discardableResult
    public func remove() async -> Bool {
        guard case .needsAttention(let connector) = step else {
            return false
        }
        let runGeneration = generation
        problem = nil
        manager.clearProblem()
        let deleted = await manager.delete(connector)
        guard runGeneration == generation else {
            return false
        }
        if deleted {
            clearKeyStorage()
            problem = nil
            isFinished = true
            return true
        }
        problem = manager.problem ?? "The connector could not be removed."
        return false
    }

    private func configureFields(for target: Target) {
        isResetting = true
        switch target {
        case .preset(let preset):
            addressStorage = preset.defaultAddress ?? ""
            keyStorage = ""
            nameStorage = preset.name
        case .custom:
            addressStorage = ""
            keyStorage = ""
            nameStorage = ""
        }
        isResetting = false
    }

    private func clearKeyStorage() {
        isResetting = true
        keyStorage = ""
        isResetting = false
    }

    private func applyCreated(_ connector: Connector) {
        manager.clearProblem()
        problem = nil
        if connector.status == .connected {
            clearKeyStorage()
            step = .connected(connector)
        } else {
            step = .needsAttention(connector)
        }
    }

    private func retry(_ connector: Connector) async {
        var draft = ConnectorEditDraft(connector: connector)
        draft.name = connector.name
        draft.address = addressText
        draft.newKey = keyText
        if let draftProblem = draft.problem() {
            problem = draftProblem
            return
        }
        let patch = draft.patch()
        let runGeneration = generation
        problem = nil
        manager.clearProblem()
        step = .connecting
        // Nothing changed, so there is nothing to save: just let the server try once more.
        let updated = patch.isEmpty
            ? await manager.refresh(connector)
            : await manager.update(connector, patch)
        guard runGeneration == generation else {
            return
        }
        if let updated {
            applyCreated(updated)
            return
        }
        if Task.isCancelled {
            if case .connecting = step {
                step = .needsAttention(connector)
            }
            return
        }
        if case .connecting = step {
            step = .needsAttention(connector)
        }
        problem = manager.problem ?? "The connector could not be updated."
    }
}
