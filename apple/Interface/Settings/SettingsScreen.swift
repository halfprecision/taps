import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct SettingsScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var subpage: Subpage?
    @State private var loadAttempt = 0

    private enum Subpage: Equatable {
        case answers
        case server
    }

    private var settings: any SettingsContract {
        workspace.settings
    }

    private var headerTitle: String {
        switch subpage {
        case .answers:
            return "Answers with"
        case .server:
            return "Server"
        case .none:
            return "Settings"
        }
    }

    var body: some View {
        ScreenFrame(
            title: headerTitle,
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl)
        ) {
            content
        }
        .task(id: loadAttempt) {
            await loadSettings()
        }
    }

    @MainActor
    private func loadSettings() async {
        await settings.load()
        if workspace.memory.settings == nil {
            await workspace.memory.loadSettings()
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if subpage != nil {
            RoundAction(
                symbol: .back,
                label: "Back",
                surface: placeNavigation.actionSurface
            ) {
                backToSettings()
            }
        } else if placeNavigation.canPop {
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
        switch subpage {
        case .answers:
            SettingsAnswersView(workspace: workspace)
        case .server:
            SettingsServerView(workspace: workspace) {
                subpage = nil
            }
        case .none:
            mainView
        }
    }

    private var mainView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let problem = settings.problem {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(ConnectionCopy.message(text: problem))
                            .font(TypeStyle.second)
                            .foregroundStyle(style.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                        TextAction(title: "Try again") {
                            loadAttempt += 1
                        }
                    }
                    .padding(.top, Spacing.md)
                }
                tapsGroup
                appGroup
                serverGroup
                aboutGroup
                if let demoGroup = workspace.demoGroup {
                    demoGroup()
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.xs)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private var tapsGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Taps")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    settingsLinkRow(
                        title: "Answers with",
                        value: answerSummary
                    ) {
                        subpage = .answers
                    }
                }
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    settingsLinkRow(
                        title: "Memory",
                        value: workspace.memory.isLearningOn ? "On" : "Off"
                    ) {
                        placeNavigation.push(.settingsMemory)
                    }
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    settingsLinkRow(
                        title: "Web search",
                        value: webSearchSummary
                    ) {
                        placeNavigation.push(.webSearch)
                    }
                }
            }
        }
    }

    private var appGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "App")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    appearanceMenu
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    settingsLinkRow(
                        title: "Flick",
                        value: workspace.flick.look.color.title
                    ) {
                        placeNavigation.push(.flick)
                    }
                }
            }
        }
    }

    private var appearanceMenu: some View {
        Menu {
            ForEach(AppearanceChoice.allCases) { choice in
                Button(choice.title) {
                    workspace.changeAppearance(choice)
                }
            }
        } label: {
            RowLabel(
                title: "Appearance",
                second: workspace.appearanceChoice.title,
                showsArrow: true
            )
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowOneLine,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Appearance, \(workspace.appearanceChoice.title)")
    }

    private var serverGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Server")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    settingsLinkRow(
                        title: "Address",
                        value: settings.addressText,
                        usesCodeFont: true
                    ) {
                        subpage = .server
                    }
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    settingsInfoRow(
                        title: "Status",
                        value: serverStatusText
                    )
                }
            }
        }
    }

    private var aboutGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "About")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    settingsInfoRow(
                        title: "App version",
                        value: appVersion
                    )
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    settingsLinkRow(
                        title: "Licences",
                        value: nil
                    ) {
                        placeNavigation.push(.licences)
                    }
                }
            }
        }
    }

    private func settingsLinkRow(
        title: String,
        value: String?,
        usesCodeFont: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(title)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    if let value, !value.isEmpty {
                        Text(value)
                            .font(usesCodeFont ? TypeStyle.code : TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: Spacing.xs)
                Icon(
                    symbol: .forward,
                    size: GeometryTokens.arrowIcon,
                    weight: .semibold,
                    scalesWithText: false
                )
                .foregroundStyle(style.quiet.color)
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
        .accessibilityElement(children: .combine)
    }

    private func settingsInfoRow(
        title: String,
        value: String
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Text(title)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
            Spacer(minLength: Spacing.xs)
            Text(value)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Spacing.xs)
        .frame(
            maxWidth: .infinity,
            minHeight: GeometryTokens.rowOneLine,
            alignment: .leading
        )
        .accessibilityElement(children: .combine)
    }

    private var answerSummary: String {
        let bot = workspace.session.assistant.bot
        let providerName = settings.availableProviders
            .first(where: { $0.id == bot.provider })?
            .displayName ?? bot.provider
        let model = bot.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty {
            return providerName
        }
        if providerName.isEmpty {
            return model
        }
        return "\(providerName) · \(model)"
    }

    private var webSearchSummary: String {
        if let config = workspace.webSearch.config {
            return config.search.configuredProvider == .auto
                ? "Automatic"
                : "Custom provider"
        }
        if workspace.webSearch.problem != nil {
            return "Unavailable"
        }
        if workspace.webSearch.isLoading {
            return "Loading"
        }
        return "Not loaded"
    }

    private var serverStatusText: String {
        if let version = settings.serverVersion {
            return "Connected, version \(version)"
        }
        return settings.isReachable == false ? "Can't reach your server" : "Not checked"
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        if let version, !version.isEmpty {
            return version
        }
        return "1.0"
    }

    private func backToSettings() {
        if subpage == .server {
            settings.cancelAddressChange()
        }
        subpage = nil
    }
}
