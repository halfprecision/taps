import Foundation
import Observation
import SwiftUI
import TapsCore

@MainActor
@Observable
final class DemoAppearanceState {
    var choice: AppearanceChoice

    init(choice: AppearanceChoice) {
        self.choice = choice
    }
}

@MainActor
@Observable
final class DemoFeedbackState {
    var count = 0
}

@MainActor
final class DemoRuntimeBox {
    weak var runtime: DemoRuntime?
}

private struct DemoComponents {
    let seed: DemoSeed
    let service: DemoService
    let session: SessionModel
    let connectors: ConnectorsModel
    let webSearch: WebSearchSettingsModel
    let settings: DemoSettings
    let memoryStore: DemoMemoryStore
    let activity: ActivityIndex
    let workspace: Workspace
    let controls: DemoControls
}

@MainActor
@Observable
final class DemoRuntime {
    static let demoAddress: ServerAddress = {
        do {
            return try ServerAddress("https://demo.invalid")
        } catch {
            preconditionFailure("The demo address is invalid.")
        }
    }()

    private(set) var options: DemoOptions
    private(set) var seed: DemoSeed
    private(set) var generation: Int
    private(set) var clock: DemoClock
    private(set) var service: DemoService
    private(set) var session: SessionModel
    private(set) var connectors: ConnectorsModel
    private(set) var webSearch: WebSearchSettingsModel
    private(set) var settings: DemoSettings
    private(set) var memoryStore: DemoMemoryStore
    let flickStore: FlickStore
    private(set) var activity: ActivityIndex
    private(set) var workspace: Workspace
    private(set) var controls: DemoControls
    private(set) var hasStarted = false

    let appearanceState: DemoAppearanceState
    private(set) var feedbackState: DemoFeedbackState

    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let box: DemoRuntimeBox
    @ObservationIgnored private var watchTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var projectionToken: UUID?
    @ObservationIgnored private var appliedRevision = -1

    var appearance: AppearanceChoice {
        get {
            appearanceState.choice
        }
        set {
            appearanceState.choice = newValue
            DemoOptions.saveAppearance(newValue)
        }
    }

    var scenario: DemoScenario {
        seed.scenario
    }

    var router: WorkspaceRouter {
        get {
            workspace.router
        }
        set {
            workspace.router = newValue
        }
    }

    var decisions: DecisionController {
        workspace.decisions
    }

    var feedbackCount: Int {
        feedbackState.count
    }

    init(
        options: DemoOptions,
        clock: DemoClock? = nil,
        startDate: Date = Date(),
        calendar: Calendar = Calendar.current,
        generation: Int = 1
    ) {
        let actualClock = clock ?? DemoClock(mode: .live)
        let flickStore = FlickStore(storage: DemoFlickStorage(defaults: DemoOptions.demoDefaults))
        let box = DemoRuntimeBox()
        let appearanceState = DemoAppearanceState(choice: options.appearance)
        let feedbackState = DemoFeedbackState()
        let built = Self.makeComponents(
            scenario: options.scenario,
            startDate: startDate,
            calendar: calendar,
            clock: actualClock,
            generation: generation,
            appearanceState: appearanceState,
            feedbackState: feedbackState,
            flickStore: flickStore,
            box: box
        )
        self.options = options
        self.calendar = calendar
        self.box = box
        self.appearanceState = appearanceState
        self.feedbackState = feedbackState
        self.generation = generation
        self.clock = actualClock
        self.seed = built.seed
        self.service = built.service
        self.session = built.session
        self.connectors = built.connectors
        self.webSearch = built.webSearch
        self.settings = built.settings
        self.memoryStore = built.memoryStore
        self.flickStore = flickStore
        self.activity = built.activity
        self.workspace = built.workspace
        self.controls = built.controls
        box.runtime = self
    }

    func start() async {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        let startedGeneration = generation
        let service = self.service
        let session = self.session
        let connectors = self.connectors
        let settings = self.settings
        let seed = self.seed
        let scenario = self.scenario
        if scenario == .offline {
            await service.setOnline(true)
        }
        await service.start()
        guard !Task.isCancelled, generation == startedGeneration else {
            return
        }
        let token = await service.addProjectionObserver { [weak self] snapshot in
            guard let self, self.generation == startedGeneration else {
                return
            }
            self.applyProjection(snapshot)
        }
        guard !Task.isCancelled, generation == startedGeneration else {
            await service.removeProjectionObserver(token)
            return
        }
        projectionToken = token
        watchTasks = [
            Task { @MainActor in
                await session.tasks.watch()
            },
            Task { @MainActor in
                await session.approvals.watch()
            },
        ]
        let initialSnapshot = await service.projectionSnapshot()
        guard !Task.isCancelled, generation == startedGeneration else {
            return
        }
        applyProjection(initialSnapshot)
        await session.refresh()
        guard !Task.isCancelled, generation == startedGeneration else {
            return
        }
        if let draft = seed.initialDraftText {
            session.mainChat.draftText = draft
        }
        await session.pageLibrary.load()
        await session.routines.load()
        await connectors.load()
        await settings.load()
        guard !Task.isCancelled, generation == startedGeneration else {
            return
        }
        if scenario == .offline {
            await service.setOnline(false)
        }
        guard !Task.isCancelled, generation == startedGeneration else {
            return
        }
        let finalSnapshot = await service.projectionSnapshot()
        guard !Task.isCancelled, generation == startedGeneration else {
            return
        }
        applyProjection(finalSnapshot)
    }

    func syncProjection() async {
        let snapshot = await service.projectionSnapshot()
        applyProjection(snapshot)
    }

    func applyProjection(_ snapshot: DemoProjectionSnapshot) {
        guard snapshot.generation == generation else {
            return
        }
        if snapshot.revision < appliedRevision {
            return
        }
        appliedRevision = snapshot.revision
        activity.applyProjection(
            tasks: snapshot.tasks,
            approvals: snapshot.approvals,
            latestSteps: snapshot.latestSteps,
            receipts: snapshot.receipts,
            outcomes: snapshot.outcomes,
            answeredElsewhere: snapshot.answeredElsewhere,
            answerSteps: snapshot.answerSteps
        )
    }

    func advance(to date: Date) async {
        await service.advanceClock(to: date)
        await syncProjection()
    }

    func advance(by interval: TimeInterval) async {
        let current = await clock.now()
        await advance(to: current.addingTimeInterval(interval))
    }

    @discardableResult
    func reconcileOnForeground(at date: Date? = nil) async -> DemoProjectionSnapshot {
        let target: Date
        if let date {
            target = date
        } else {
            target = await clock.now()
        }
        let snapshot = await service.reconcile(at: target)
        applyProjection(snapshot)
        if let openPage = session.pageLibrary.detail {
            await session.pageLibrary.loadDetail(id: openPage.id)
        }
        if let openRoutine = session.routines.openRoutine {
            await session.routines.loadDetail(id: openRoutine.id)
        }
        await session.tasks.load()
        await session.approvals.load()
        await session.refresh(includingRoutines: true)
        if memoryStore.hasLoaded {
            await memoryStore.refresh()
        }
        await syncProjection()
        return snapshot
    }

    var hasEdits: Bool {
        if !workspace.dirtyForms.dirtyRegistrations.isEmpty {
            return true
        }
        if !session.mainChat.draftText.isEmpty || !session.mainChat.stagedAttachments.isEmpty {
            return true
        }
        if let draft = session.draftChat,
           !draft.draftText.isEmpty || !draft.stagedAttachments.isEmpty {
            return true
        }
        for chat in session.sideChats {
            if let model = session.chatModel(forChatId: chat.id),
               !model.draftText.isEmpty || !model.stagedAttachments.isEmpty {
                return true
            }
        }
        if session.pageEditor.isEditing || session.pageEditor.hasChanges {
            return true
        }
        if memoryStore.hasUnsavedChanges || memoryStore.activeForm != nil {
            return true
        }
        return false
    }

    func reset(to newScenario: DemoScenario? = nil) async {
        let target = newScenario ?? scenario
        let oldService = service
        let oldWorkspace = workspace
        _ = oldWorkspace.router.dismissSheet(force: true)
        oldWorkspace.chrome?.resetNavigation()
        oldWorkspace.retire()
        let oldNow = await clock.now()
        for task in watchTasks {
            task.cancel()
        }
        watchTasks.removeAll()
        if let token = projectionToken {
            await oldService.removeProjectionObserver(token)
            projectionToken = nil
        }
        await oldService.shutdown()
        let nextGeneration = generation + 1
        let nextClock: DemoClock
        if clock.isManualClock {
            nextClock = DemoClock(mode: .manual(startingAt: oldNow))
        } else {
            nextClock = DemoClock(mode: .live)
        }
        let seedNow = clock.isManualClock ? oldNow : Date()
        let nextFeedback = DemoFeedbackState()
        let built = Self.makeComponents(
            scenario: target,
            startDate: seedNow,
            calendar: calendar,
            clock: nextClock,
            generation: nextGeneration,
            appearanceState: appearanceState,
            feedbackState: nextFeedback,
            flickStore: flickStore,
            box: box
        )
        generation = nextGeneration
        clock = nextClock
        feedbackState = nextFeedback
        seed = built.seed
        options = DemoOptions(appearance: options.appearance, scenario: target)
        service = built.service
        session = built.session
        connectors = built.connectors
        webSearch = built.webSearch
        settings = built.settings
        memoryStore = built.memoryStore
        activity = built.activity
        workspace = built.workspace
        controls = built.controls
        hasStarted = false
        appliedRevision = -1
        await start()
    }

    private static func makeComponents(
        scenario: DemoScenario,
        startDate: Date,
        calendar: Calendar,
        clock: DemoClock,
        generation: Int,
        appearanceState: DemoAppearanceState,
        feedbackState: DemoFeedbackState,
        flickStore: FlickStore,
        box: DemoRuntimeBox
    ) -> DemoComponents {
        let seed = DemoSeed.make(scenario: scenario, now: startDate, calendar: calendar)
        let service = DemoService(seed: seed, clock: clock, generation: generation)
        let tokenStore = MemoryAdminTokenStore()
        let address = demoAddress
        let assistant = Assistant(bot: seed.bot, mainChat: seed.mainChat)
        let session = SessionModel(assistant: assistant, service: service)
        let connectors = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        let webSearch = WebSearchSettingsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        let memoryStore = DemoMemoryStore(service: service, botId: seed.bot.id)
        let settings = DemoSettings(
            address: address,
            service: service,
            session: session,
            connectors: connectors,
            webSearch: webSearch
        )
        let activity = ActivityIndex()
        let router = WorkspaceRouter(
            selectedTab: .chat,
            chatPlace: .main,
            layout: WorkspaceLayout.resolve(windowWidth: 393)
        )
        let workspace = Workspace(
            session: session,
            connectors: connectors,
            webSearch: webSearch,
            settings: settings,
            memory: memoryStore,
            flick: flickStore,
            router: router,
            activity: activity,
            renameChat: { chatId, title in
                let chat = try await service.renameChat(id: chatId, title: title)
                await session.refresh(includingRoutines: false)
                return chat
            },
            loadFullFacts: { approvalId in
                try await service.fullFacts(id: approvalId)
            },
            reconcileDecision: { approvalId in
                await reconcileDecision(service: service, id: approvalId)
            },
            decisionReceipt: { approvalId in
                await service.receipt(for: approvalId)
            },
            answerApproval: { approval, answer in
                await session.approvals.answer(approval, with: answer)
            },
            decisionFeedback: {
                feedbackState.count += 1
            },
            now: {
                Date()
            },
            localSamples: {
                localSamples()
            },
            preparePreview: { kind in
                await preparePreview(kind, session: session)
            },
            demoGroup: nil,
            currentAppearance: {
                appearanceState.choice
            },
            connectorOffers: {
                seed.connectorOffers.map { offer in
                    ConnectorOffer(
                        id: offer.id,
                        name: offer.name,
                        summary: offer.summary,
                        detail: offer.detail,
                        address: offer.address,
                        available: offer.available,
                        note: offer.note
                    )
                }
            },
            changeAppearance: { choice in
                appearanceState.choice = choice
                DemoOptions.saveAppearance(choice)
            },
            resetDemo: { [box] in
                await box.runtime?.reset()
            },
            hasUnsavedEdits: { [box] in
                box.runtime?.hasEdits ?? false
            }
        )
        let controls = DemoControls(
            scenario: scenario,
            service: service,
            hasEdits: { [box] in
                box.runtime?.hasEdits ?? false
            },
            reset: { [box] scenario in
                await box.runtime?.reset(to: scenario)
            }
        )
        return DemoComponents(
            seed: seed,
            service: service,
            session: session,
            connectors: connectors,
            webSearch: webSearch,
            settings: settings,
            memoryStore: memoryStore,
            activity: activity,
            workspace: workspace,
            controls: controls
        )
    }

    private static func reconcileDecision(
        service: DemoService,
        id: String
    ) async -> DecisionReconciliation {
        let approval = await service.approval(id: id)
        let receipt = await service.receipt(for: id)
        let outcome = await service.outcome(for: id)
        let missing = approval == nil
        return DecisionReconciliation(
            approvalId: id,
            approval: approval,
            receipt: receipt,
            outcome: outcome,
            answeredElsewhere: receipt?.answeredElsewhere ?? false,
            missing: missing
        )
    }

    private static func localSamples() -> [LocalSample] {
        DemoSamples.all().map { sample in
            LocalSample(
                id: sample.id,
                title: sample.title,
                subtitle: sample.subtitle,
                kind: sample.kind == .photo ? .photo : .file,
                draft: sample.draft
            )
        }
    }

    private static func preparePreview(
        _ kind: LocalPreviewKind,
        session: SessionModel
    ) async -> LocalPreviewDocument? {
        switch kind {
        case .chatExport(let chatId):
            let model: ChatModel?
            if session.mainChat.chat?.id == chatId {
                model = session.mainChat
            } else {
                model = session.chatModel(forChatId: chatId)
            }
            guard let model else {
                return nil
            }
            let messages: [Message]
            do {
                messages = try await model.loadAllMessagesForExport()
            } catch is CancellationError {
                return nil
            } catch {
                return nil
            }
            let file = ChatExporter.markdownFile(title: model.title, messages: messages)
            return LocalPreviewDocument(
                filename: file.filename,
                title: model.title,
                contentTypeIdentifier: file.contentTypeIdentifier,
                data: file.data
            )
        case .pageExport(let pageId):
            await session.pageLibrary.loadDetail(id: pageId)
            guard let record = session.pageLibrary.detail, record.id == pageId else {
                return nil
            }
            let file = PageExporter.markdownFile(for: record)
            return LocalPreviewDocument(
                filename: file.filename,
                title: record.item.title,
                contentTypeIdentifier: file.contentTypeIdentifier,
                data: file.data
            )
        case .licences:
            let text = "Taps Demo\n\nThis demo includes no third-party components.\n\nSample pictures and text are drawn in memory.\n"
            return LocalPreviewDocument(
                filename: "licences.txt",
                title: "Licences",
                contentTypeIdentifier: "public.plain-text",
                data: Data(text.utf8)
            )
        case .sharedText(let title, let text):
            return LocalPreviewDocument(
                filename: "shared.txt",
                title: title,
                contentTypeIdentifier: "public.plain-text",
                data: Data(text.utf8)
            )
        case .sampleAttachment(let name):
            guard let sample = DemoSamples.all().first(where: { item in
                item.title == name || item.draft.filename == name
            }) else {
                return nil
            }
            let type = sample.draft.mimeType == "image/png"
                ? "public.png"
                : "public.plain-text"
            return LocalPreviewDocument(
                filename: sample.draft.filename,
                title: sample.title,
                contentTypeIdentifier: type,
                data: sample.draft.data
            )
        }
    }
}
