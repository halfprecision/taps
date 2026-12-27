import Foundation
import TapsCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

enum SettingsPresentation {
    case sheet
    case card
    case macScene
}

struct SettingsScreen: View {
    let app: AppModel
    @Bindable var model: SettingsModel
    let presentation: SettingsPresentation
    var onClose: (() -> Void)? = nil

    @State private var showsServerPage = false
    @State private var showsWebSearchPage = false
    @State private var showsProvidersSheet = false

    var body: some View {
        Group {
            switch presentation {
            case .sheet:
                column
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Palette.surface.color.ignoresSafeArea())
            case .macScene:
                column
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Palette.background.color.ignoresSafeArea())
            case .card:
                ScrollView {
                    content
                        .padding(.horizontal, Metrics.textMargin)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 560, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: 600, maxHeight: 680)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous)
                )
            }
        }
        .preferredColorScheme(.dark)
        .task(id: app.session?.assistant.bot.id) {
            await model.load()
        }
        .task(id: app.session?.assistant.bot.id) {
            await app.session?.memory.loadSettings()
        }
        .task(id: app.providerManager.map { ObjectIdentifier($0) }) {
            await app.providerManager?.load()
        }
        .task(id: app.webSearchSettings.map { ObjectIdentifier($0) }) {
            await app.webSearchSettings?.load()
        }
        .sheet(isPresented: $showsProvidersSheet) {
            if let manager = app.providerManager {
                ProvidersScreen(app: app, manager: manager, settings: model)
                    .preferredColorScheme(.dark)
                    .providerSheetChrome()
            }
        }
    }

    private var column: some View {
        ScrollView {
            content
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 20)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if showsServerPage {
                serverPage
            } else if showsWebSearchPage {
                webSearchPage
            } else {
                mainPage
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Settings")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let onClose {
                RoundButton(
                    systemName: "xmark",
                    label: "Close",
                    fill: Palette.surfaceRaised.color,
                    action: onClose
                )
            }
        }
    }

    @ViewBuilder
    private var mainPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            groupTitle("Server")
            CardGroup {
                Button {
                    model.clearNote()
                    showsServerPage = true
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.serverAddress?.url.absoluteString ?? model.addressText)
                                .font(TypeToken.code.font)
                                .foregroundStyle(Palette.textPrimary.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            serverStatus
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.textHint.color)
                    }
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if let session = app.session {
            VStack(alignment: .leading, spacing: 8) {
                groupTitle("Taps")
                CardGroup {
                    tapsGroup
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                groupTitle("Memory")
                CardGroup {
                    memoryRow(session: session)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                groupTitle("Web Search")
                CardGroup {
                    webSearchRow
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                groupTitle("App")
                CardGroup {
                    HStack {
                        Text("Version")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Spacer(minLength: 0)
                        Text(appVersion)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    @ViewBuilder
    private var serverStatus: some View {
        if app.session != nil {
            if let version = model.serverVersion {
                Text("Connected, version \(version)")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            } else {
                Text("Connected")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        } else {
            Text("Not connected")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
        }
    }

    private func memoryRow(session: SessionModel) -> some View {
        Button {
            openMemoryFromSettings()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Memory")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    if let status = session.memory.learningStatusText {
                        Text(status)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openMemoryFromSettings() {
        app.navigation.openMemory()
        #if os(macOS)
        if presentation == .macScene {
            NSApp.windows.first(where: {
                $0.canBecomeMain
                    && !($0.identifier?.rawValue.contains("Settings") ?? false)
            })?.makeKeyAndOrderFront(nil)
        }
        #endif
    }

    private var webSearchRow: some View {
        Button {
            model.clearNote()
            showsWebSearchPage = true
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Web Search")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text(webSearchSummary)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(app.webSearchSettings == nil)
    }

    private var webSearchSummary: String {
        guard let webSearch = app.webSearchSettings else {
            return "Unavailable"
        }
        if let config = webSearch.config {
            let active = config.search.activeProvider.displayName
            if config.search.configuredProvider == .auto {
                return "Auto · \(active)"
            }
            return config.search.configuredProvider.displayName
        }
        if webSearch.needsAdminToken {
            return "Admin token needed"
        }
        if webSearch.isLoading {
            return "Loading…"
        }
        return "Unavailable"
    }

    @ViewBuilder
    private var tapsGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showsProvidersSheet = true
            } label: {
                HStack(spacing: 12) {
                    ProviderMark(
                        preset: activeProvider?.preset,
                        kind: activeProvider?.kind,
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Taps answers with")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                        Text(activeProviderName)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .multilineTextAlignment(.leading)
                        Text(activeModel)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textHint.color)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(app.providerManager == nil)
            if model.savedNote {
                Text("Saved")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    private var activeBot: Bot? {
        app.session?.assistant.bot
    }

    private var activeProvider: Provider? {
        guard let providerID = activeBot?.provider else {
            return nil
        }
        return app.providerManager?.listing?.providers.first { $0.id == providerID }
    }

    private var activeProviderName: String {
        if let provider = activeProvider {
            return provider.displayName
        }
        return activeBot?.provider ?? ""
    }

    private var activeModel: String {
        activeBot?.model ?? ""
    }

    private var serverPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RoundButton(
                    systemName: "chevron.left",
                    label: "Back",
                    fill: Palette.surfaceRaised.color,
                    action: {
                        model.clearNote()
                        showsServerPage = false
                    }
                )
                Text("Server")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            TextField(
                "Server address",
                text: $model.addressText,
                prompt: Text(SetupModel.addressExample)
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.code.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .urlFieldInput()
            .onSubmit {
                Task {
                    await model.saveAddress()
                }
            }
            if let problem = model.problem {
                ProblemNote(problem: problem)
            }
            ActionButton(
                title: "Check and save",
                isWorking: model.isWorking,
                isEnabled: !model.addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                action: {
                    Task {
                        await model.saveAddress()
                    }
                }
            )
            if model.savedNote {
                Text("Saved")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Text("Changing the server stops any answer that is running.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
        }
    }

    @ViewBuilder
    private var webSearchPage: some View {
        if let settings = app.webSearchSettings {
            WebSearchSettingsView(
                model: settings,
                onBack: {
                    model.clearNote()
                    showsWebSearchPage = false
                }
            )
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    RoundButton(
                        systemName: "chevron.left",
                        label: "Back",
                        fill: Palette.surfaceRaised.color,
                        action: {
                            model.clearNote()
                            showsWebSearchPage = false
                        }
                    )
                    Text("Web Search")
                        .font(TypeToken.sectionTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                }
                Text("Web search settings are not available.")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

#if os(macOS)
struct MacSettingsScreen: View {
    let app: AppModel

    var body: some View {
        SettingsScreen(
            app: app,
            model: app.settings,
            presentation: .macScene
        )
        .frame(minWidth: 480, minHeight: 420)
        .preferredColorScheme(.dark)
    }
}
#endif

struct SettingsCardOverlay: View {
    let app: AppModel

    var body: some View {
        ZStack {
            Palette.background.color
                .opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture {
                    app.navigation.closeOverlay()
                }
                .accessibilityHidden(true)
            SettingsScreen(
                app: app,
                model: app.settings,
                presentation: .card,
                onClose: {
                    app.navigation.closeOverlay()
                }
            )
        }
        .onKeyPress(.escape) {
            app.navigation.closeOverlay()
            return .handled
        }
    }
}
