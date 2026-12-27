import SwiftUI
import TapsCore

@MainActor
struct WebSearchSettingsView: View {
    let model: WebSearchSettingsModel
    let onBack: () -> Void

    private var canEdit: Bool {
        model.config?.search.canManage == true && !model.isSaving
    }

    private var providerBinding: Binding<WebSearchProvider> {
        Binding(
            get: { model.selectedProvider },
            set: { model.selectedProvider = $0 }
        )
    }

    private var searxngUrlBinding: Binding<String> {
        Binding(
            get: { model.searxngUrlText },
            set: { model.searxngUrlText = $0 }
        )
    }

    private var tokenBinding: Binding<String> {
        Binding(
            get: { model.tokenText },
            set: { model.tokenText = $0 }
        )
    }

    private var showsSearxngUrl: Bool {
        model.selectedProvider == .searxng || model.selectedProvider == .auto
    }

    private var showsBraveKey: Bool {
        model.selectedProvider == .brave || model.selectedProvider == .auto
    }

    private var showsTavilyKey: Bool {
        model.selectedProvider == .tavily || model.selectedProvider == .auto
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RoundButton(
                    systemName: "chevron.left",
                    label: "Back",
                    fill: Palette.surfaceRaised.color,
                    action: onBack
                )
                Text("Web Search")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            if model.isLoading && model.config == nil {
                ProgressView()
                    .tint(Palette.textPrimary.color)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                if let problem = model.problem {
                    Text(problem)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                providerCard
                if showsSearxngUrl {
                    searxngCard
                }
                if showsBraveKey || showsTavilyKey {
                    keysCard
                }
                if model.needsAdminToken {
                    adminTokenCard
                }
                if let config = model.config, !config.search.canManage {
                    Text(readOnlyNote)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ActionButton(
                    title: "Save",
                    isWorking: model.isSaving,
                    isEnabled: model.canSave,
                    action: {
                        Task {
                            await model.save()
                        }
                    }
                )
                if model.savedNote {
                    Text("Saved")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
        }
        .onDisappear {
            model.clearSecrets()
        }
    }

    private var readOnlyNote: String {
        model.config?.search.requiresAdminToken == true
            ? "This server does not allow changes from the app."
            : "This server keeps web search settings read-only."
    }

    private var providerCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text("Provider")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                Picker("Provider", selection: providerBinding) {
                    ForEach(WebSearchProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .foregroundStyle(Palette.textPrimary.color)
                .tint(Palette.textPrimary.color)
                .disabled(!canEdit)
                if model.selectedProvider == .auto, let active = model.config?.search.activeProvider {
                    Text("Using \(active.displayName) automatically.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var searxngCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("SearXNG URL")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Spacer(minLength: 0)
                    if let source = model.config?.search.searxngUrlSource, source == .saved {
                        if model.clearsSearxngUrl {
                            capsuleButton("Undo") {
                                model.clearsSearxngUrl = false
                                model.searxngUrlText = model.config?.search.searxngUrl ?? ""
                            }
                        } else {
                            capsuleButton("Clear") {
                                model.clearsSearxngUrl = true
                                model.searxngUrlText = ""
                            }
                        }
                    }
                }
                if model.clearsSearxngUrl {
                    Text("The saved URL will be removed.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                } else {
                    TextField(
                        "SearXNG URL",
                        text: searxngUrlBinding,
                        prompt: Text("https://search.example.com")
                            .foregroundStyle(Palette.textHint.color)
                    )
                    .font(TypeToken.code.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .tint(Palette.action.color)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(
                        Palette.surface.color,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .urlFieldInput()
                    .disabled(!canEdit)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var keysCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 12) {
                if showsBraveKey {
                    WebSearchKeyRow(
                        title: "Brave API key",
                        placeholder: "Brave API key",
                        isEnabled: canEdit,
                        hasKey: model.config?.search.hasBraveApiKey ?? false,
                        source: model.config?.search.braveApiKeySource ?? .none,
                        keyText: Binding(
                            get: { model.braveKeyText },
                            set: { model.braveKeyText = $0 }
                        ),
                        isReplacing: Binding(
                            get: { model.isReplacingBraveKey },
                            set: { model.isReplacingBraveKey = $0 }
                        ),
                        clearsKey: Binding(
                            get: { model.clearsBraveKey },
                            set: { model.clearsBraveKey = $0 }
                        )
                    )
                }
                if showsBraveKey && showsTavilyKey {
                    CardSeparator()
                }
                if showsTavilyKey {
                    WebSearchKeyRow(
                        title: "Tavily API key",
                        placeholder: "Tavily API key",
                        isEnabled: canEdit,
                        hasKey: model.config?.search.hasTavilyApiKey ?? false,
                        source: model.config?.search.tavilyApiKeySource ?? .none,
                        keyText: Binding(
                            get: { model.tavilyKeyText },
                            set: { model.tavilyKeyText = $0 }
                        ),
                        isReplacing: Binding(
                            get: { model.isReplacingTavilyKey },
                            set: { model.isReplacingTavilyKey = $0 }
                        ),
                        clearsKey: Binding(
                            get: { model.clearsTavilyKey },
                            set: { model.clearsTavilyKey = $0 }
                        )
                    )
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var adminTokenCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 10) {
                AdminTokenField(
                    token: tokenBinding,
                    noun: "web search settings",
                    isEnabled: !model.isLoading && !model.isSaving
                )
                if model.config == nil {
                    ActionButton(
                        title: "Unlock",
                        isWorking: model.isLoading,
                        isEnabled: !model.isLoading
                            && !model.tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        action: {
                            Task {
                                await model.load()
                            }
                        }
                    )
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func capsuleButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textPrimary.color)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Palette.selection.color, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canEdit)
    }
}

@MainActor
private struct WebSearchKeyRow: View {
    let title: String
    let placeholder: String
    let isEnabled: Bool
    let hasKey: Bool
    let source: WebSecretSource
    @Binding var keyText: String
    @Binding var isReplacing: Bool
    @Binding var clearsKey: Bool

    private var statusText: String {
        if clearsKey {
            return "Will be cleared on save"
        }
        switch source {
        case .saved:
            return "Saved"
        case .env:
            return "Set on server"
        case .none:
            return hasKey ? "Saved" : "Not set"
        }
    }

    private var showsField: Bool {
        !clearsKey && (isReplacing || !hasKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text(statusText)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                Spacer(minLength: 0)
                if clearsKey {
                    button("Undo") {
                        clearsKey = false
                    }
                } else if hasKey && !isReplacing {
                    button("Replace") {
                        isReplacing = true
                        keyText = ""
                    }
                    if source == .saved {
                        button("Clear") {
                            clearsKey = true
                            isReplacing = false
                            keyText = ""
                        }
                    }
                } else if isReplacing {
                    button("Cancel") {
                        isReplacing = false
                        keyText = ""
                    }
                }
            }
            if showsField {
                SecureField(
                    title,
                    text: $keyText,
                    prompt: Text(placeholder)
                        .foregroundStyle(Palette.textHint.color)
                )
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .tint(Palette.action.color)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .plainFieldInput()
                .privacySensitive()
                .disabled(!isEnabled)
            }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textPrimary.color)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Palette.selection.color, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}
