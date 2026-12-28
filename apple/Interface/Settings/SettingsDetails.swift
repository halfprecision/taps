import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct SettingsDetails: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var loadAttempt = 0

    private var webSearch: WebSearchSettingsModel {
        workspace.webSearch
    }

    var body: some View {
        ScreenFrame(
            title: "Web search",
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl)
        ) {
            content
        }
        .task(id: loadAttempt) {
            await loadIfNeeded()
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        if webSearch.config == nil {
            await webSearch.load()
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if placeNavigation.canPop {
            RoundAction(
                symbol: .back,
                label: "Back",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.pop()
            }
        } else if placeNavigation.presentation == .sheet {
            RoundAction(
                symbol: .close,
                label: "Close",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.close()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if webSearch.isLoading && webSearch.config == nil {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if let config = webSearch.config {
            configuredView(config)
        } else if let problem = webSearch.problem {
            StateNote(
                kind: .error(message: ConnectionCopy.message(text: problem)),
                retry: {
                    loadAttempt += 1
                }
            )
        } else {
            StateNote(
                kind: .error(message: "Web search settings couldn't be loaded."),
                retry: {
                    loadAttempt += 1
                }
            )
        }
    }

    private func configuredView(_ config: WebSearchConfigResponse) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let problem = webSearch.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                        .padding(.bottom, Spacing.sm)
                }
                GroupLabel(title: "Search")
                SettingsGroup {
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        infoRow(
                            title: "Mode",
                            value: modeTitle(config.search.configuredProvider)
                        )
                    }
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        infoRow(
                            title: "Using",
                            value: modeTitle(config.search.activeProvider)
                        )
                    }
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        infoRow(
                            title: "Changes",
                            value: config.search.canManage
                                ? "Allowed on this server"
                                : "Read-only on this server"
                        )
                    }
                    SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                        infoRow(
                            title: "Admin token",
                            value: config.search.requiresAdminToken
                                ? "Needed"
                                : "Not needed"
                        )
                    }
                }
                Text(modeExplanation(config.search.configuredProvider))
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.md)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(title)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
            Text(value)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func modeTitle(_ provider: WebSearchProvider) -> String {
        provider == .auto ? "Automatic" : "Custom provider"
    }

    private func modeExplanation(_ provider: WebSearchProvider) -> String {
        if provider == .auto {
            return "Automatic chooses a working search provider."
        }
        return "This server uses a custom search provider."
    }
}

struct SettingsAnswersView: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @State private var didLoad = false
    @State private var loadAttempt = 0
    @State private var localProblem: String?
    @State private var busyKey: String?

    private struct Choice: Identifiable {
        let id: String
        let provider: Provider
        let model: String
    }

    private var settings: any SettingsContract {
        workspace.settings
    }

    private var choices: [Choice] {
        var result: [Choice] = []
        var seen: Set<String> = []
        let models = settings.availableModels.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        for provider in settings.availableProviders {
            var providerModels = models
            if let defaultModel = provider.defaultModel,
               !defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !providerModels.contains(defaultModel) {
                providerModels.insert(defaultModel, at: 0)
            }
            for model in providerModels {
                let id = "\(provider.id)|\(model)"
                guard seen.insert(id).inserted else {
                    continue
                }
                result.append(Choice(id: id, provider: provider, model: model))
            }
        }
        return result
    }

    private var currentProvider: String {
        workspace.session.assistant.bot.provider
    }

    private var currentModel: String {
        workspace.session.assistant.bot.model
    }

    var body: some View {
        Group {
            if choices.isEmpty && !didLoad {
                VStack {
                    DelayedWorkRing()
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 80)
            } else if choices.isEmpty {
                StateNote(
                    kind: .error(message: "Can't load answer choices."),
                    retry: {
                        loadAttempt += 1
                    }
                )
            } else {
                choicesView
            }
        }
        .task(id: loadAttempt) {
            await loadChoices()
        }
    }

    @MainActor
    private func loadChoices() async {
        await settings.load()
        didLoad = true
    }

    private var choicesView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                if let problem = localProblem ?? settings.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                }
                if settings.isWorking {
                    HStack(spacing: Spacing.xs) {
                        WorkRing()
                        Text("Saving")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                    }
                }
                if settings.savedNote {
                    Text("Saved")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                }
                SettingsGroup {
                    ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                        SettingsRow(
                            showsDivider: index < choices.count - 1,
                            dividerLeading: Spacing.md
                        ) {
                            choiceRow(choice)
                        }
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.md)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func choiceRow(_ choice: Choice) -> some View {
        let selected = choice.provider.id == currentProvider
            && choice.model == currentModel
        return Button {
            choose(choice)
        } label: {
            HStack(alignment: .center, spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(choice.provider.displayName)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .multilineTextAlignment(.leading)
                    Text(choice.model)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: Spacing.xs)
                if selected {
                    Icon(
                        symbol: .selected,
                        size: GeometryTokens.rowIconSize,
                        scalesWithText: false
                    )
                    .foregroundStyle(style.ink.color)
                }
            }
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowOneLine,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .disabled(settings.isWorking || busyKey != nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ choice: Choice) {
        guard busyKey == nil, !settings.isWorking else {
            return
        }
        localProblem = nil
        busyKey = choice.id
        Task { @MainActor in
            let error = await settings.use(
                provider: choice.provider.id,
                model: choice.model
            )
            busyKey = nil
            if let error {
                localProblem = error
            }
        }
    }
}

struct SettingsServerView: View {
    let workspace: Workspace
    let onDone: () -> Void

    @Environment(\.style) private var style
    @State private var localProblem: String?
    @State private var isChecking = false
    @FocusState private var isAddressFocused: Bool

    private var settings: any SettingsContract {
        workspace.settings
    }

    private var addressBinding: Binding<String> {
        Binding(
            get: { settings.addressText },
            set: { value in
                localProblem = nil
                settings.addressText = value
            }
        )
    }

    private var trimmedAddressEmpty: Bool {
        settings.addressText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                if let problem = localProblem ?? settings.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                }
                GroupLabel(title: "Address")
                SettingsGroup {
                    SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("Server address")
                                .font(TypeStyle.label)
                                .foregroundStyle(style.quiet.color)
                            TextField("https://demo.invalid", text: addressBinding)
                                .font(TypeStyle.code)
                                .foregroundStyle(style.ink.color)
                                .textFieldStyle(PlainTextFieldStyle())
                                .frame(minHeight: GeometryTokens.minimumTouch)
                                .focused($isAddressFocused)
                                .appFieldFocusRing(isFocused: isAddressFocused, shape: .field)
                                .disabled(settings.isWorking)
                                .onSubmit {
                                    attemptSave()
                                }
                                .accessibilityLabel("Server address")
                        }
                        .padding(.vertical, Spacing.sm)
                    }
                }
                HStack(spacing: Spacing.sm) {
                    CommitAction(
                        title: "Check and save",
                        role: .primary,
                        isEnabled: !settings.isWorking && !trimmedAddressEmpty,
                        isBusy: settings.isWorking,
                        expands: false
                    ) {
                        attemptSave()
                    }
                    if settings.savedNote {
                        Text("Saved")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                    }
                }
                GroupLabel(title: "Status")
                SettingsGroup {
                    SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Server")
                                .font(TypeStyle.body)
                                .foregroundStyle(style.ink.color)
                            Text(statusText)
                                .font(TypeStyle.second)
                                .foregroundStyle(style.quiet.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, Spacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                HStack(spacing: Spacing.xs) {
                    if isChecking {
                        WorkRing()
                    } else {
                        TextAction(title: "Check again") {
                            checkHealth()
                        }
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.md)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
        .alert(
            "Change the server?",
            isPresented: Binding(
                get: { settings.pendingAddress != nil },
                set: { newValue in
                    if !newValue {
                        settings.cancelAddressChange()
                    }
                }
            )
        ) {
            Button("Change server", role: .destructive) {
                confirmChange()
            }
            Button("Cancel", role: .cancel) {
                settings.cancelAddressChange()
            }
        } message: {
            Text(
                settings.addressWarning
                    ?? "This stops any answer that is running."
            )
        }
    }

    private var statusText: String {
        if let version = settings.serverVersion {
            return "Connected, version \(version)"
        }
        return settings.isReachable == false ? "Can't reach your server" : "Not checked"
    }

    private func attemptSave() {
        guard !settings.isWorking else {
            return
        }
        localProblem = nil
        let message = settings.requestAddressChange()
        if settings.pendingAddress != nil {
            return
        }
        if let message {
            localProblem = message
            return
        }
        checkHealth()
    }

    private func confirmChange() {
        localProblem = nil
        Task { @MainActor in
            let message = await settings.confirmAddressChange()
            if let message {
                localProblem = message
            } else {
                onDone()
            }
        }
    }

    private func checkHealth() {
        guard !isChecking else {
            return
        }
        localProblem = nil
        isChecking = true
        Task { @MainActor in
            await settings.check()
            isChecking = false
        }
    }
}
