import SwiftUI
import TapsCore

@MainActor
struct GuidedSetupView: View {
    let setup: SetupModel
    let manager: ProvidersModel
    @State private var model: ProviderSetupModel

    init(setup: SetupModel, manager: ProvidersModel) {
        self.setup = setup
        self.manager = manager
        _model = State(initialValue: ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { provider, modelID in
                await setup.finish(provider: provider, model: modelID)
            }
        ))
    }

    var body: some View {
        GuidedFlowView(
            model: model,
            headerTitle: nil,
            initialChoice: nil,
            onExit: {
                setup.back()
            },
            onFinished: nil
        )
    }
}

struct GuidedFlowView: View {
    let model: ProviderSetupModel
    let headerTitle: String?
    let initialChoice: ProviderSetupModel.Choice?
    let onExit: () -> Void
    let onFinished: (() -> Void)?

    @State private var requestTask: Task<Void, Never>?
    @State private var didStart = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 12)
                .padding(.bottom, 4)
            ScrollView {
                stepBody
                    .frame(maxWidth: 440, alignment: .leading)
                    .padding(.horizontal, Metrics.controlMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.hidden)
            .id(model.step)
            .transition(stepTransition)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.step)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsBottomBar {
                bottomBar
            }
        }
        .background(Palette.background.color.ignoresSafeArea())
        .interactiveDismissDisabled(isModelBusy)
        .task {
            await startFlow()
        }
        .onDisappear {
            requestTask?.cancel()
            model.cancel()
        }
        .onChange(of: model.isFinished) { _, finished in
            if finished {
                requestTask?.cancel()
                onFinished?()
            }
        }
    }

    @MainActor
    private func startFlow() async {
        guard !didStart else {
            return
        }
        didStart = true
        guard let initialChoice else {
            // Not a request task: looking goes on when a provider is chosen meanwhile.
            await model.start()
            return
        }
        run {
            await model.choose(initialChoice)
        }
    }

    private var header: some View {
        Group {
            if model.purpose == .firstRun {
                FlowHeader(onBack: handleBack) {
                    SetupProgress(current: progressCurrent, total: 5)
                }
            } else {
                FlowHeader(onBack: handleBack) {
                    Text(headerTitle ?? "Add a provider")
                        .font(TypeToken.sectionTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
    }

    private var progressCurrent: Int {
        switch model.step {
        case .choose:
            return 2
        case .key:
            return 3
        case .checking:
            return 4
        case .model:
            return 5
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        Group {
            switch model.step {
            case .choose:
                ChooseStepView(
                    model: model,
                    manager: model.manager,
                    purpose: model.purpose,
                    onStart: {
                        run {
                            await model.start()
                        }
                    },
                    onChoose: { choice in
                        run {
                            await model.choose(choice)
                        }
                    }
                )
            case .key:
                KeyStepView(
                    model: model,
                    manager: model.manager,
                    onContinue: {
                        run {
                            await model.continueFromKey()
                        }
                    }
                )
            case .checking:
                CheckingStepView(
                    model: model,
                    manager: model.manager,
                    purpose: model.purpose
                )
            case .model:
                ModelStepView(
                    model: model,
                    manager: model.manager
                )
            }
        }
    }

    private var stepTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    private var showsBottomBar: Bool {
        switch model.step {
        case .choose:
            return false
        case .key:
            return true
        case .checking:
            return checkingPillTitle != nil
        case .model:
            return true
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 10) {
            switch model.step {
            case .choose:
                EmptyView()
            case .key:
                PillButton(
                    title: keyPillTitle,
                    isWorking: keyIsWorking,
                    isEnabled: model.canContinue,
                    action: {
                        run {
                            await model.continueFromKey()
                        }
                    }
                )
            case .checking:
                if model.activity != .checking, let title = checkingPillTitle {
                    PillButton(
                        title: title,
                        isEnabled: true,
                        action: checkingPillAction
                    )
                }
            case .model:
                PillButton(
                    title: modelPillTitle,
                    isWorking: isModelBusy,
                    isEnabled: model.canContinue,
                    action: {
                        run {
                            await model.finish(use: true)
                        }
                    }
                )
                if showsOnlyAdd {
                    PillButton(
                        title: "Only add",
                        style: .secondary,
                        isEnabled: model.canContinue && !isModelBusy,
                        action: {
                            run {
                                await model.finish(use: false)
                            }
                        }
                    )
                }
            }
        }
        .padding(.horizontal, Metrics.controlMargin)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Palette.background.color.ignoresSafeArea(edges: .bottom))
    }

    private var keyIsWorking: Bool {
        model.purpose == .settings && model.activity == .checking
    }

    private var keyPillTitle: String {
        if model.purpose == .settings {
            return keyIsWorking ? "Checking" : "Check key"
        }
        return "Continue"
    }

    private var checkingPillTitle: String? {
        if model.activity == .checking {
            return nil
        }
        if model.problem != nil {
            return model.problemIsKey ? "Change the key" : "Try again"
        }
        if model.check != nil {
            return "Choose a model"
        }
        return nil
    }

    private func checkingPillAction() {
        if model.problem != nil {
            if model.problemIsKey {
                handleBack()
            } else {
                run {
                    await model.retryCheck()
                }
            }
        } else if model.check != nil {
            model.showModels()
        }
    }

    private var isModelBusy: Bool {
        model.activity == .trying || model.activity == .saving
    }

    private var modelPillTitle: String {
        if model.activity == .trying {
            return "Trying the model"
        }
        if model.activity == .saving {
            return "Saving"
        }
        if model.purpose == .firstRun {
            return "Start Taps"
        }
        return "Use for Taps"
    }

    private var isSavedProvider: Bool {
        switch model.choice {
        case .saved:
            return true
        case .detected(let detected):
            guard let providerID = detected.providerId else {
                return false
            }
            return (model.manager.listing?.providers ?? []).contains { provider in
                provider.id == providerID && provider.enabled != false
            }
        case .preset, .custom, .none:
            return false
        }
    }

    private var showsOnlyAdd: Bool {
        model.purpose == .settings && !model.onlyProvider && !isSavedProvider
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        requestTask?.cancel()
        requestTask = Task { @MainActor in
            await operation()
        }
    }

    private func handleBack() {
        if model.activity == .trying || model.activity == .saving {
            return
        }
        requestTask?.cancel()
        if model.step != .choose {
            model.manager.clearProblem()
        }
        if model.back() {
            return
        }
        onExit()
    }
}
