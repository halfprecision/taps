import Foundation
import SwiftUI
import TapsCore

private extension View {
    func providerFieldBox(background: ColorToken) -> some View {
        self
            .textFieldStyle(.plain)
            .tint(Palette.action.color)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                background.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
    }
}

struct ProvidersScreen: View {
    let app: AppModel
    let manager: ProvidersModel
    let settings: SettingsModel

    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .list

    enum Page: Equatable {
        case list
        case add(ProviderSetupModel.Choice?)
        case detail(String)
        case choosingModel(String)
    }

    private func listed(_ id: String) -> Provider? {
        manager.listing?.providers.first { $0.id == id }
    }

    var body: some View {
        Group {
            switch page {
            case .list:
                ProviderListView(
                    app: app,
                    manager: manager,
                    onClose: {
                        dismiss()
                    },
                    onAdd: {
                        page = .add(nil)
                    },
                    onEdit: { provider in
                        page = .detail(provider.id)
                    },
                    onOpenDetected: { detected in
                        page = .add(ProviderSetupModel.Choice.detected(detected))
                    },
                    onChooseModel: { provider in
                        page = .choosingModel(provider.id)
                    }
                )
            case .add(let initialChoice):
                ProviderFlowPage(
                    app: app,
                    manager: manager,
                    settings: settings,
                    initialChoice: initialChoice,
                    headerTitle: "Add a provider",
                    onBack: {
                        page = .list
                    },
                    onFinished: {
                        page = .list
                    }
                )
            case .detail(let id):
                if let provider = listed(id) {
                    ProviderDetailView(
                        app: app,
                        manager: manager,
                        settings: settings,
                        provider: provider,
                        onBack: {
                            page = .list
                        },
                        onUse: {
                            page = .choosingModel(id)
                        }
                    )
                } else {
                    missingProviderView
                }
            case .choosingModel(let id):
                if let provider = listed(id) {
                    ProviderFlowPage(
                        app: app,
                        manager: manager,
                        settings: settings,
                        initialChoice: ProviderSetupModel.Choice.saved(provider),
                        headerTitle: provider.displayName,
                        onBack: {
                            page = .list
                        },
                        onFinished: {
                            page = .list
                        }
                    )
                } else {
                    missingProviderView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.background.color.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var missingProviderView: some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: {
                page = .list
            }) {
                Text("Provider")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 12)
            Text("That provider no longer exists.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 24)
            Spacer(minLength: 0)
        }
    }
}

@MainActor
private struct ProviderFlowPage: View {
    let app: AppModel
    let manager: ProvidersModel
    let settings: SettingsModel
    let initialChoice: ProviderSetupModel.Choice?
    let headerTitle: String
    let onBack: () -> Void
    let onFinished: () -> Void

    @State private var model: ProviderSetupModel

    init(
        app: AppModel,
        manager: ProvidersModel,
        settings: SettingsModel,
        initialChoice: ProviderSetupModel.Choice?,
        headerTitle: String,
        onBack: @escaping () -> Void,
        onFinished: @escaping () -> Void
    ) {
        self.app = app
        self.manager = manager
        self.settings = settings
        self.initialChoice = initialChoice
        self.headerTitle = headerTitle
        self.onBack = onBack
        self.onFinished = onFinished
        let bot = app.session?.assistant.bot
        let current = bot.map {
            ProviderSetupModel.CurrentModel(provider: $0.provider, model: $0.model)
        }
        _model = State(initialValue: ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            current: current,
            onUse: { provider, model in
                await settings.use(provider: provider, model: model)
            }
        ))
    }

    var body: some View {
        GuidedFlowView(
            model: model,
            headerTitle: headerTitle,
            initialChoice: initialChoice,
            onExit: onBack,
            onFinished: onFinished
        )
    }
}

private struct ProviderListView: View {
    let app: AppModel
    let manager: ProvidersModel
    let onClose: () -> Void
    let onAdd: () -> Void
    let onEdit: (Provider) -> Void
    let onOpenDetected: (DetectedProvider) -> Void
    let onChooseModel: (Provider) -> Void

    private var activeProviderID: String {
        app.session?.assistant.bot.provider ?? ""
    }

    private var activeModel: String {
        app.session?.assistant.bot.model ?? ""
    }

    private var activeProvider: Provider? {
        manager.listing?.providers.first { $0.id == activeProviderID }
    }

    private var otherProviders: [Provider] {
        (manager.listing?.providers ?? []).filter { $0.id != activeProviderID }
    }

    private var foundOnServer: [DetectedProvider] {
        manager.detected.filter { $0.providerId == nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 12)
                .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let problem = manager.problem {
                        Text(problem)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if manager.isLoading && manager.listing == nil {
                        ProgressView()
                            .tint(Palette.textPrimary.color)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else {
                        activeCard
                        if !otherProviders.isEmpty {
                            otherCard
                        }
                        if !foundOnServer.isEmpty {
                            foundCard
                        }
                        if manager.canManage {
                            PillButton(title: "Add a provider", style: .secondary, action: onAdd)
                        } else {
                            Text("This server does not allow changes from the app.")
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await manager.load()
                await manager.loadDetected()
            }
        }
        .background(Palette.background.color.ignoresSafeArea())
        .interactiveDismissDisabled(manager.isWorking)
        .task {
            await manager.load()
            await manager.loadDetected()
        }
    }

    private var header: some View {
        ZStack {
            HStack {
                RoundButton(
                    systemName: "xmark",
                    label: "Close",
                    action: onClose
                )
                Spacer(minLength: 0)
                if manager.canManage {
                    RoundButton(
                        systemName: "plus",
                        label: "Add provider",
                        action: onAdd
                    )
                } else {
                    Color.clear
                        .frame(width: Metrics.roundButton, height: Metrics.roundButton)
                }
            }
            Text("Providers")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(minHeight: Metrics.roundButton)
    }

    private var activeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            groupTitle("Taps answers with")
            CardGroup {
                if let provider = activeProvider {
                    activeRow(provider)
                } else {
                    missingActiveRow
                }
            }
        }
    }

    private func activeRow(_ provider: Provider) -> some View {
        HStack(spacing: 8) {
            Button {
                onChooseModel(provider)
            } label: {
                HStack(spacing: 12) {
                    ProviderMark(preset: provider.preset, kind: provider.kind, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.displayName)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Text(activeModel)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                    Spacer(minLength: 0)
                    Text("Change model")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textHint.color)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if provider.isManaged {
                RoundButton(
                    systemName: "ellipsis",
                    label: "Edit \(provider.displayName)",
                    size: 32,
                    hitSize: Metrics.roundButton,
                    fill: Palette.selection.color,
                    action: {
                        onEdit(provider)
                    }
                )
            }
        }
    }

    private var missingActiveRow: some View {
        HStack(spacing: 12) {
            ProviderMark(preset: nil, kind: nil, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(activeProviderID)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                Text("No longer on the server")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var otherCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            groupTitle("Also connected")
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    SeparatedRows(otherProviders) { provider in
                        otherRow(provider)
                    }
                }
            }
        }
    }

    private func otherRow(_ provider: Provider) -> some View {
        Button {
            onEdit(provider)
        } label: {
            HStack(spacing: 12) {
                ProviderMark(preset: provider.preset, kind: provider.kind, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.leading)
                    if let caption = providerCaption(provider) {
                        Text(caption)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func providerCaption(_ provider: Provider) -> String? {
        if provider.enabled == false {
            return "Off"
        }
        if provider.available == false {
            return "Unavailable"
        }
        if let model = provider.defaultModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model
        }
        if !provider.isManaged {
            return "Set on the server"
        }
        return nil
    }

    private var foundCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            groupTitle("Found on your server")
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    SeparatedRows(foundOnServer) { detected in
                        foundRow(detected)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func foundRow(_ detected: DetectedProvider) -> some View {
        if detected.isUsable {
            Button {
                onOpenDetected(detected)
            } label: {
                foundRowContent(detected, usable: true)
            }
            .buttonStyle(.plain)
        } else {
            foundRowContent(detected, usable: false)
        }
    }

    private func foundRowContent(_ detected: DetectedProvider, usable: Bool) -> some View {
        HStack(spacing: 12) {
            ProviderMark(preset: detected.preset, kind: detected.kind, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(detected.name)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                Text(detectedCaption(detected))
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            if usable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(usable ? 1 : 0.5)
        .accessibilityElement(children: .combine)
    }

    private func detectedCaption(_ detected: DetectedProvider) -> String {
        switch detected.state {
        case .ready:
            return "Ready on your server"
        case .unverified:
            return "Found on your server"
        case .needsStep:
            if let message = detected.message,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
            return "Needs one step on your server"
        case .notAllowed:
            return "Found, but turned off on your server"
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ProviderDetailView: View {
    let app: AppModel
    let manager: ProvidersModel
    let settings: SettingsModel
    let provider: Provider
    let onBack: () -> Void
    let onUse: () -> Void

    @State private var draft: ProviderDraft
    @State private var showsDeleteConfirmation = false

    init(
        app: AppModel,
        manager: ProvidersModel,
        settings: SettingsModel,
        provider: Provider,
        onBack: @escaping () -> Void,
        onUse: @escaping () -> Void
    ) {
        self.app = app
        self.manager = manager
        self.settings = settings
        self.provider = provider
        self.onBack = onBack
        self.onUse = onUse
        _draft = State(initialValue: ProviderDraft(provider: provider))
    }

    private var isActive: Bool {
        app.session?.assistant.bot.provider == provider.id
    }

    private var isUsable: Bool {
        provider.available != false && provider.enabled != false
    }

    private var canEdit: Bool {
        provider.isManaged && manager.canManage
    }

    private var isAPI: Bool {
        draft.kind == "chat-completions" || draft.kind == "openai-responses"
    }

    private var savedKeyPreview: String? {
        guard provider.hasApiKey == true else {
            return nil
        }
        return provider.apiKeyPreview ?? "API key"
    }

    private var canSave: Bool {
        draft.canSave(isNew: false) && !manager.isWorking
    }

    private var statusText: String {
        if provider.enabled == false {
            return "Off"
        }
        if provider.available == false {
            return "Unavailable"
        }
        if !provider.isManaged {
            return "Set on the server"
        }
        return "Available"
    }

    var body: some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: onBack) {
                Text("Provider")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !isActive && isUsable {
                        PillButton(title: "Use for Taps", action: onUse)
                    }
                    providerHeader
                    if let problem = manager.problem {
                        Text(problem)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if canEdit {
                        editCard
                        if manager.needsAdminToken {
                            AdminTokenField(manager: manager, isEnabled: !manager.isWorking)
                        }
                        PillButton(
                            title: "Save",
                            style: .secondary,
                            isWorking: manager.isWorking,
                            isEnabled: canSave,
                            action: save
                        )
                        deleteButton
                    } else {
                        if manager.needsAdminToken {
                            AdminTokenField(manager: manager, isEnabled: !manager.isWorking)
                        }
                        Text(readOnlyText)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 440, alignment: .leading)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.background.color.ignoresSafeArea())
        .interactiveDismissDisabled(manager.isWorking)
        .onAppear {
            manager.clearProblem()
        }
        .onDisappear {
            manager.clearProblem()
            manager.tokenText = ""
        }
        .confirmationDialog(
            "Delete this provider?",
            isPresented: $showsDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete provider", role: .destructive) {
                Task {
                    await delete()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var providerHeader: some View {
        HStack(spacing: 14) {
            ProviderMark(preset: provider.preset, kind: provider.kind, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(provider.displayName)
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                    .accessibilityAddTraits(.isHeader)
                Text(statusText)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
    }

    private var readOnlyText: String {
        if !provider.isManaged {
            return "These are set in the server's configuration and can only be changed there."
        }
        return "This server does not allow changes from the app."
    }

    private var editCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 14) {
                if isAPI {
                    nameField
                    addressField
                    keyField
                    defaultModelField
                    if draft.supportsReasoningEffort {
                        reasoningEffortField
                    }
                } else {
                    nameField
                    defaultModelField
                }
                Toggle("On", isOn: $draft.enabled)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
            }
            .disabled(manager.isWorking)
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Name")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Name",
                text: $draft.name,
                prompt: Text("Name")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .providerFieldBox(background: Palette.surface)
            .plainFieldInput()
        }
    }

    private var addressField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Address")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Address",
                text: $draft.baseUrl,
                prompt: Text(SetupModel.addressExample)
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.code.font)
            .foregroundStyle(Palette.textPrimary.color)
            .providerFieldBox(background: Palette.surface)
            .urlFieldInput()
        }
    }

    private var keyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("API key")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            SecureField(
                "API key",
                text: $draft.apiKey,
                prompt: Text(savedKeyPreview ?? "API key")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .privacySensitive()
            .providerFieldBox(background: Palette.surface)
            .plainFieldInput()
            .disabled(draft.removesKey)
            if savedKeyPreview != nil {
                Text("Leave empty to keep the saved key.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                Toggle("Remove saved key", isOn: $draft.removesKey)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
            }
        }
    }

    private var defaultModelField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Default model")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Default model",
                text: $draft.defaultModel,
                prompt: Text("Default model")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .providerFieldBox(background: Palette.surface)
            .plainFieldInput()
        }
    }

    private var reasoningEffortBinding: Binding<ReasoningEffort?> {
        Binding(
            get: { draft.reasoningEffort },
            set: { draft.reasoningEffort = $0 }
        )
    }

    private var reasoningEffortField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reasoning effort")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            Picker("Reasoning effort", selection: reasoningEffortBinding) {
                Text("Default").tag(Optional<ReasoningEffort>.none)
                ForEach(ReasoningEffort.allCases) { effort in
                    Text(effort.displayName).tag(Optional(effort))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.textPrimary.color)
            .padding(.horizontal, 14)
            .frame(minHeight: 48, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            showsDeleteConfirmation = true
        } label: {
            Text("Delete provider")
                .font(TypeToken.body.font.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(.red)
        .disabled(manager.isWorking)
    }

    private func save() {
        guard canSave else {
            return
        }
        Task {
            if let saved = await manager.saveChecked(draft, editing: provider) {
                draft = ProviderDraft(provider: saved)
            }
        }
    }

    private func delete() async {
        guard !manager.isWorking else {
            return
        }
        if await manager.delete(provider) {
            onBack()
        }
    }
}

extension View {
    @ViewBuilder
    func providerSheetChrome() -> some View {
        #if os(macOS)
        self.frame(minWidth: 460, minHeight: 560)
        #else
        self.presentationBackground(Palette.background.color)
        #endif
    }
}
