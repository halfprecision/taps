import Foundation
import TapsCore
import SwiftUI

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
        .task(id: app.providerManager.map { ObjectIdentifier($0) }) {
            await app.providerManager?.load()
        }
        .onChange(of: app.providerManager?.listing) { _, listing in
            if let listing {
                model.showProviders(listing.providers)
            }
        }
        .sheet(isPresented: $showsProvidersSheet) {
            if let manager = app.providerManager {
                ProvidersScreen(manager: manager)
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
        if app.session != nil {
            VStack(alignment: .leading, spacing: 8) {
                groupTitle("Taps")
                CardGroup {
                    tapsGroup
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

    @ViewBuilder
    private var tapsGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Provider")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            if model.providers.isEmpty {
                Text("This server has no provider yet.")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
            } else {
                Picker("Provider", selection: providerBinding) {
                    ForEach(model.providers) { provider in
                        Text(provider.pickerLabel).tag(provider.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if app.providerManager?.supportsManagement == true {
                Button {
                    showsProvidersSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Text("Providers")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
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
            CardSeparator()
            Text("Model")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Model name",
                text: $model.modelText,
                prompt: Text("Model name")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .plainInput()
            if let problem = model.problem {
                ProblemNote(problem: problem)
            }
            ActionButton(
                title: "Save",
                isWorking: model.isWorking,
                isEnabled: canSaveModel,
                action: {
                    Task {
                        await model.saveModel()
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
                "http://localhost:8787",
                text: $model.addressText,
                prompt: Text("http://localhost:8787")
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
            .addressInput()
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

    private var providerBinding: Binding<String> {
        Binding(
            get: { model.selectedProvider ?? model.providers.first?.id ?? "" },
            set: { newValue in
                if !newValue.isEmpty {
                    model.chooseProvider(newValue)
                }
            }
        )
    }

    private var canSaveModel: Bool {
        guard let session = app.session else {
            return false
        }
        let bot = session.assistant.bot
        let trimmed = model.modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1, trimmed.count <= 200 else {
            return false
        }
        let provider = model.selectedProvider ?? bot.provider
        return provider != bot.provider || trimmed != bot.model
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

private extension View {
    @ViewBuilder
    func addressInput() -> some View {
        #if os(iOS)
        self
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
        #endif
    }

    @ViewBuilder
    func plainInput() -> some View {
        #if os(iOS)
        self
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
        #endif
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
