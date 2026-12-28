import Foundation
import Observation

@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable, Sendable {
        case starting
        case setup
        case ready
        case unavailable(ConnectionProblem)
    }

    public private(set) var phase: Phase = .starting
    public private(set) var session: SessionModel?
    public private(set) var setup: SetupModel?
    public private(set) var providerManager: ProvidersModel?
    public private(set) var connectorManager: ConnectorsModel?
    public private(set) var webSearchSettings: WebSearchSettingsModel?
    public let navigation: NavigationModel
    public private(set) var serverAddress: ServerAddress?

    @ObservationIgnored private var settingsStorage: SettingsModel?
    private let addressStore: any ServerAddressStore
    private let mainChatStore: any MainChatStore
    private let makeService: @Sendable (ServerAddress) -> any TapsService
    private let adminTokenStore: any AdminTokenStore
    @ObservationIgnored private var currentService: (any TapsService)?
    @ObservationIgnored private var didLaunch = false
    @ObservationIgnored private var generation = 0

    public init(
        addressStore: any ServerAddressStore,
        mainChatStore: any MainChatStore,
        makeService: @escaping @Sendable (ServerAddress) -> any TapsService,
        adminTokenStore: any AdminTokenStore = MemoryAdminTokenStore()
    ) {
        self.addressStore = addressStore
        self.mainChatStore = mainChatStore
        self.makeService = makeService
        self.adminTokenStore = adminTokenStore
        self.navigation = NavigationModel()
    }

    public var isReady: Bool {
        if case .ready = phase {
            return true
        }
        return false
    }

    public var settings: SettingsModel {
        if let settingsStorage {
            return settingsStorage
        }
        let model = SettingsModel(app: self)
        settingsStorage = model
        return model
    }

    public var canStopOpenAnswer: Bool {
        guard let model = openChatModel else {
            return false
        }
        return model.activity == .sending || model.activity == .answering
    }

    public func stopOpenAnswer() {
        openChatModel?.stop()
    }

    public func launch() async {
        guard !didLaunch else {
            return
        }
        didLaunch = true
        guard let address = addressStore.load() else {
            phase = .setup
            setup = makeSetup(step: .address, addressText: nil, providers: [], showsWelcome: true)
            return
        }
        let outcome = await attemptStart(address: address)
        if outcome == .cancelled {
            didLaunch = false
        }
    }

    public func retry() async {
        guard case .unavailable(let problem) = phase else {
            return
        }
        guard let address = addressStore.load() ?? serverAddress else {
            phase = .setup
            setup = makeSetup(step: .address, addressText: nil, providers: [], showsWelcome: true)
            return
        }
        phase = .starting
        let outcome = await attemptStart(address: address)
        if outcome == .cancelled {
            phase = .unavailable(problem)
        }
    }

    public func changeServer() {
        guard case .unavailable = phase else {
            return
        }
        let address = addressStore.load() ?? serverAddress
        stopOldSession()
        phase = .setup
        setup = makeSetup(
            step: .address,
            addressText: address?.url.absoluteString,
            providers: [],
            showsWelcome: false
        )
    }

    public func connect(to text: String) async -> ConnectionProblem? {
        generation += 1
        let currentGeneration = generation
        let address: ServerAddress
        do {
            address = try ServerAddress(text)
        } catch {
            return ConnectionProblem.invalidAddress
        }
        let service = makeService(address)
        do {
            let health = try await service.health()
            guard currentGeneration == generation else {
                return nil
            }
            guard health.status == "ok" else {
                return ConnectionProblem.notTaps
            }
            let starter = AssistantStarter(
                address: address,
                service: service,
                store: mainChatStore
            )
            let result = try await starter.start()
            guard currentGeneration == generation else {
                return nil
            }
            addressStore.save(address)
            stopOldSession()
            setService(service, for: address)
            switch result {
            case .ready(let assistant):
                makeSession(assistant: assistant, service: service)
                setup = nil
                phase = .ready
            case .needsSetup(let providers):
                session = nil
                phase = .setup
                setup = makeSetup(
                    step: .assistant,
                    addressText: address.url.absoluteString,
                    providers: providers,
                    showsWelcome: false
                )
            }
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            guard currentGeneration == generation else {
                return nil
            }
            return ConnectionProblem(error)
        }
    }

    public func finishSetup(provider: String, model: String) async -> ConnectionProblem? {
        generation += 1
        let currentGeneration = generation
        guard let address = serverAddress, let service = currentService else {
            return ConnectionProblem.notTaps
        }
        let starter = AssistantStarter(
            address: address,
            service: service,
            store: mainChatStore
        )
        do {
            let assistant = try await starter.setUp(provider: provider, model: model)
            guard currentGeneration == generation else {
                return nil
            }
            stopOldSession()
            makeSession(assistant: assistant, service: service)
            setup = nil
            phase = .ready
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            guard currentGeneration == generation else {
                return nil
            }
            return ConnectionProblem(error)
        }
    }

    public func resume() async {
        switch phase {
        case .ready:
            if let session {
                await session.refresh(includingRoutines: false)
                if session.tasks.hasLoaded {
                    await session.tasks.load()
                }
                if session.routines.hasLoaded {
                    await session.routines.load()
                }
                if session.memory.hasLoaded || navigation.isShowingMemory {
                    await session.memory.refresh()
                }
            }
        case .unavailable:
            await retry()
        case .starting, .setup:
            break
        }
    }

    public func newChat() {
        guard isReady, let session else {
            return
        }
        _ = session.startDraft()
        navigation.openDraft()
    }

    func health() async throws -> ServerHealth {
        guard let serverAddress else {
            throw TapsClientError.invalidAddress
        }
        let service = currentService ?? makeService(serverAddress)
        return try await service.health()
    }

    private enum StartOutcome: Equatable {
        case finished
        case cancelled
        case superseded
    }

    private var openChatModel: ChatModel? {
        guard let session else {
            return nil
        }
        return session.chatModel(for: navigation.chatPlace)
    }

    private func attemptStart(address: ServerAddress) async -> StartOutcome {
        generation += 1
        let currentGeneration = generation
        let service = makeService(address)
        let starter = AssistantStarter(
            address: address,
            service: service,
            store: mainChatStore
        )
        do {
            let result = try await starter.start()
            if Task.isCancelled {
                return .cancelled
            }
            guard currentGeneration == generation else {
                return .superseded
            }
            setService(service, for: address)
            switch result {
            case .ready(let assistant):
                makeSession(assistant: assistant, service: service)
                setup = nil
                phase = .ready
            case .needsSetup(let providers):
                stopOldSession()
                session = nil
                phase = .setup
                setup = makeSetup(
                    step: .assistant,
                    addressText: address.url.absoluteString,
                    providers: providers,
                    showsWelcome: true
                )
            }
            return .finished
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled {
                return .cancelled
            }
            guard currentGeneration == generation else {
                return .superseded
            }
            setService(nil, for: address)
            phase = .unavailable(ConnectionProblem(error))
            return .finished
        }
    }

    private func setService(_ service: (any TapsService)?, for address: ServerAddress) {
        serverAddress = address
        currentService = service
        if let service {
            providerManager = ProvidersModel(
                address: address,
                service: service,
                tokenStore: adminTokenStore
            )
            connectorManager = ConnectorsModel(
                address: address,
                service: service,
                tokenStore: adminTokenStore
            )
            webSearchSettings = WebSearchSettingsModel(
                address: address,
                service: service,
                tokenStore: adminTokenStore
            )
        } else {
            providerManager = nil
            connectorManager = nil
            webSearchSettings = nil
        }
    }

    private func makeSession(assistant: Assistant, service: any TapsService) {
        let newSession = SessionModel(
            assistant: assistant,
            service: service,
            adminToken: { [weak self] in
                guard let self, let address = self.serverAddress else {
                    return nil
                }
                return self.adminTokenStore.token(for: address)
            },
            address: serverAddress,
            tokenStore: adminTokenStore
        )
        newSession.onChatCreated = { [weak self] chat in
            guard let self else {
                return
            }
            if self.navigation.section == .chat {
                if case .draft = self.navigation.chatPlace {
                    self.navigation.openSideChat(id: chat.id)
                }
            }
        }
        session = newSession
        navigation.hasUnsavedEdits = { [weak newSession] in
            let pageChanges = newSession?.pageEditor.hasChanges ?? false
            let memoryChanges = newSession?.memory.hasUnsavedChanges ?? false
            return pageChanges || memoryChanges
        }
        navigation.reset()
    }

    private func stopOldSession() {
        session?.stopAll()
        session = nil
        navigation.hasUnsavedEdits = { false }
    }

    private func makeSetup(
        step: SetupModel.Step,
        addressText: String?,
        providers: [Provider],
        showsWelcome: Bool
    ) -> SetupModel {
        SetupModel(
            step: step,
            addressText: addressText ?? SetupModel.defaultAddress,
            providers: providers,
            showsWelcome: showsWelcome,
            onConnect: { [weak self] text in
                guard let self else {
                    return nil
                }
                return await self.connect(to: text)
            },
            onFinish: { [weak self] provider, model in
                guard let self else {
                    return nil
                }
                return await self.finishSetup(provider: provider, model: model)
            }
        )
    }
}
