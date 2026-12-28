import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct ConnectorDetail: View {
    let connectorId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var isTogglingEnabled = false
    @State private var pendingApproval: ConnectorApprovalMode?
    @State private var confirmDelete = false
    @State private var localProblem: String?
    @State private var isDeleting = false
    @State private var showTools = false
    @State private var lastLoadedAt: Date?

    private var model: ConnectorsModel {
        workspace.connectors
    }

    private var connector: Connector? {
        model.connectors.first { $0.id == connectorId }
    }

    private var approvalModes: [ConnectorApprovalMode] {
        [.changes, .always, .never]
    }

    var body: some View {
        ScreenFrame(
            title: "Connector",
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl)
        ) {
            content
        }
        .task(id: connectorId) {
            await loadIfNeeded()
        }
        .onDisappear {
            model.clearProblem()
        }
        .deleteConfirmation(
            isPresented: $confirmDelete,
            name: connector?.displayName ?? "connector",
            whatIsLost: "This connector is removed from your server."
        ) {
            removeConnector()
        }
        .alert(
            "Let Taps use it without asking?",
            isPresented: Binding(
                get: { pendingApproval != nil },
                set: { newValue in
                    if !newValue {
                        pendingApproval = nil
                    }
                }
            )
        ) {
            Button("Allow without asking", role: .destructive) {
                guard let mode = pendingApproval else {
                    return
                }
                pendingApproval = nil
                applyApproval(mode)
            }
            Button("Cancel", role: .cancel) {
                pendingApproval = nil
            }
        } message: {
            Text("Taps can use this connector without showing you a question first.")
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        model.clearProblem()
        var didLoad = false
        if model.listing == nil && !model.isLoading {
            await model.load()
            didLoad = true
        }
        if didLoad, model.loadProblem == nil, model.listing != nil {
            lastLoadedAt = Date()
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
        if let connector {
            detailView(connector)
        } else if model.listing == nil && (model.isLoading || model.loadProblem == nil) {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if let problem = model.loadProblem {
            if ConnectionCopy.isUnreachable(text: problem) {
                StateNote(kind: .offline, retry: reload)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(text: problem)),
                    retry: reload
                )
            }
        } else {
            StateNote(
                kind: .error(message: "That connector no longer exists."),
                retry: reload
            )
        }
    }

    private func detailView(_ connector: Connector) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let problem = model.loadProblem {
                    if ConnectionCopy.isUnreachable(text: problem) {
                        StateNote(kind: .offline, retry: reload)
                            .padding(.bottom, Spacing.xs)
                    } else {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: reload
                        )
                        .padding(.bottom, Spacing.xs)
                    }
                }
                if let problem = localProblem ?? model.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                        .padding(.bottom, Spacing.sm)
                }
                header(connector)
                accessSection(connector)
                toolsSection(connector)
                detailsSection(connector)
                removeSection(connector)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func header(_ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            ConnectorMark(id: connector.id, size: GeometryTokens.rowLogoSize)
            Text(connector.displayName)
                .font(TypeStyle.docTitle)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(sentence(for: connector))
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: Spacing.sm) {
                Text(ConnectorRules.statusText(for: connector))
                    .font(TypeStyle.second)
                    .foregroundStyle(
                        connector.status == .error
                            ? style.danger.color
                            : style.quiet.color
                    )
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Spacing.xs)
                if model.isRefreshing(id: connector.id) {
                    WorkRing()
                } else {
                    TextAction(title: "Check again") {
                        refresh(connector)
                    }
                }
            }
            if connector.status == .disconnected {
                CommitAction(
                    title: "Connect",
                    role: .primary,
                    isEnabled: !model.isWorking,
                    expands: false
                ) {
                    placeNavigation.push(.connectorEdit(id: connector.id))
                }
                .padding(.top, Spacing.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sentence(for connector: Connector) -> String {
        switch connector.status {
        case .connected:
            return "Taps can use this connector's tools when you ask."
        case .error:
            return "Taps can't reach this connector right now."
        case .disabled:
            return "This connector is turned off."
        case .disconnected:
            return "Taps can't use this connector until it is connected."
        case .unknown:
            return "Taps doesn't know this connector's status."
        }
    }

    private func accessSection(_ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Access")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    enabledRow(connector)
                }
                approvalRows(connector)
            }
        }
    }

    @ViewBuilder
    private func enabledRow(_ connector: Connector) -> some View {
        if model.canEdit(connector) {
            HStack(spacing: Spacing.xs) {
                Toggle(
                    isOn: Binding(
                        get: { connector.enabled },
                        set: { newValue in
                            setEnabled(newValue, connector: connector)
                        }
                    )
                ) {
                    Text("Taps may use it")
                }
                .toggleStyle(GroupToggleStyle(style: style))
                .disabled(isTogglingEnabled || model.isWorking)
                if isTogglingEnabled {
                    WorkRing()
                }
            }
            .padding(.vertical, Spacing.xs)
        } else {
            plainRow(
                title: "Taps may use it",
                value: connector.enabled ? "On" : "Off",
                note: plainEditNote(connector)
            )
        }
    }

    @ViewBuilder
    private func approvalRows(_ connector: Connector) -> some View {
        if ConnectorRules.canChangeApproval(connector, canManage: model.canManage) {
            SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                Text("Ask me first")
                    .font(TypeStyle.label)
                    .foregroundStyle(style.quiet.color)
                    .padding(.vertical, Spacing.xs)
                    .frame(maxWidth: .infinity, minHeight: GeometryTokens.rowOneLine, alignment: .leading)
            }
            ForEach(Array(approvalModes.enumerated()), id: \.offset) { index, mode in
                SettingsRow(
                    showsDivider: index < approvalModes.count - 1,
                    dividerLeading: Spacing.md
                ) {
                    approvalRow(mode, connector: connector)
                }
            }
        } else {
            plainRow(
                title: "Ask me first",
                value: approvalValue(connector),
                note: connector.supportsApproval
                    ? "Set on the server."
                    : "This server can't ask before using a connector yet."
            )
        }
    }

    private func approvalRow(
        _ mode: ConnectorApprovalMode,
        connector: Connector
    ) -> some View {
        let isSelected = mode == connector.approval
        return Button {
            chooseApproval(mode, connector: connector)
        } label: {
            HStack(spacing: Spacing.sm) {
                Text(mode.detail)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Spacing.xs)
                if isSelected {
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
        .disabled(model.isWorking)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func plainRow(title: String, value: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                Text(title)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                Spacer(minLength: Spacing.xs)
                Text(value)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .multilineTextAlignment(.trailing)
            }
            if let note {
                Text(note)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func plainEditNote(_ connector: Connector) -> String? {
        if connector.source == .config {
            return "Set in the server's configuration."
        }
        if !model.canManage {
            return "Connector settings are read-only on this server."
        }
        return nil
    }

    private func approvalValue(_ connector: Connector) -> String {
        if connector.approval.isUnknown {
            return "Not set"
        }
        return connector.approval.detail
    }

    private func toolsSection(_ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Tools")
            SettingsGroup {
                SettingsRow(
                    showsDivider: showTools && !connector.tools.isEmpty,
                    dividerLeading: Spacing.md
                ) {
                    Button {
                        showTools.toggle()
                    } label: {
                        RowLabel(
                            title: showTools ? "Hide tools" : "Show tools",
                            second: toolsCountText(connector)
                        )
                        .padding(.vertical, Spacing.xs)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: GeometryTokens.rowOneLine,
                            alignment: .leading
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainFocusButtonStyle(shape: .row))
                    .accessibilityLabel(
                        showTools
                            ? "Hide tools, \(toolsCountText(connector))"
                            : "Show tools, \(toolsCountText(connector))"
                    )
                    .accessibilityValue(showTools ? "Expanded" : "Collapsed")
                }
                if showTools {
                    if connector.tools.isEmpty {
                        SettingsRow {
                            Text("No tools.")
                                .font(TypeStyle.second)
                                .foregroundStyle(style.quiet.color)
                                .padding(.vertical, Spacing.sm)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        ForEach(Array(connector.tools.enumerated()), id: \.element.id) { index, tool in
                            SettingsRow(
                                showsDivider: index < connector.tools.count - 1,
                                dividerLeading: Spacing.md
                            ) {
                                toolRow(tool)
                            }
                        }
                    }
                }
            }
        }
    }

    private func toolsCountText(_ connector: Connector) -> String {
        let count = connector.tools.count
        if count == 0 {
            return "No tools"
        }
        if count == 1 {
            return "1 tool"
        }
        return "\(count) tools"
    }

    private func toolRow(_ tool: ConnectorTool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(tool.name)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            if !tool.description.isEmpty {
                Text(tool.description)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let access = tool.access, !access.isEmpty {
                Text(accessText(access))
                    .font(TypeStyle.meta)
                    .foregroundStyle(style.quiet.color)
            }
        }
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func accessText(_ access: String) -> String {
        switch access.lowercased() {
        case "read":
            return "Read only"
        case "write":
            return "Can change things"
        default:
            return access
        }
    }

    private func detailsSection(_ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Details")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("Address")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                        Text(addressText(connector))
                            .font(TypeStyle.code)
                            .foregroundStyle(style.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    keyRow(connector)
                }
            }
        }
    }

    private func addressText(_ connector: Connector) -> String {
        if let url = connector.url, !url.isEmpty {
            return url
        }
        if let command = connector.command, !command.isEmpty {
            let args = connector.args ?? []
            if args.isEmpty {
                return command
            }
            return ([command] + args).joined(separator: " ")
        }
        return "No address"
    }

    @ViewBuilder
    private func keyRow(_ connector: Connector) -> some View {
        let headers = connector.headers ?? []
        let key = headers.first { $0.name.lowercased() == "authorization" } ?? headers.first
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Access key")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
            if let key {
                Text(key.preview)
                    .font(TypeStyle.code)
                    .foregroundStyle(style.ink.color)
                    .accessibilityLabel("Access key \(key.preview)")
                if model.canEdit(connector) {
                    TextAction(title: "Replace") {
                        localProblem = nil
                        model.clearProblem()
                        placeNavigation.push(.connectorEdit(id: connector.id))
                    }
                }
            } else {
                Text("No key saved")
                    .font(TypeStyle.body)
                    .foregroundStyle(style.quiet.color)
            }
        }
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func removeSection(_ connector: Connector) -> some View {
        if model.canManage && connector.isManaged {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(spacing: Spacing.xs) {
                    TextAction(
                        title: "Remove",
                        role: .destructive,
                        isEnabled: !isDeleting && !model.isWorking
                    ) {
                        localProblem = nil
                        model.clearProblem()
                        confirmDelete = true
                    }
                    if isDeleting {
                        WorkRing()
                    }
                }
            }
            .padding(.top, GeometryTokens.groupLabelTop)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if connector.source == .config {
            Text("Set in the server's configuration. Remove it there.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, GeometryTokens.groupLabelTop)
        } else if !model.canManage {
            Text("Connector settings are read-only on this server.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, GeometryTokens.groupLabelTop)
        }
    }

    private func refresh(_ connector: Connector) {
        localProblem = nil
        model.clearProblem()
        Task { @MainActor in
            let result = await model.refresh(connector)
            if result == nil {
                localProblem = model.problem
                    ?? "The connector couldn't be checked. Try again."
            }
        }
    }

    private func setEnabled(_ newValue: Bool, connector: Connector) {
        guard !isTogglingEnabled, !model.isWorking else {
            return
        }
        localProblem = nil
        model.clearProblem()
        isTogglingEnabled = true
        Task { @MainActor in
            let updated = await model.update(
                connector,
                ConnectorPatch(enabled: newValue)
            )
            isTogglingEnabled = false
            if updated == nil {
                localProblem = model.problem
                    ?? "The setting couldn't be changed. Try again."
            }
        }
    }

    private func chooseApproval(
        _ mode: ConnectorApprovalMode,
        connector: Connector
    ) {
        guard mode != connector.approval, !model.isWorking else {
            return
        }
        localProblem = nil
        model.clearProblem()
        if ConnectorRules.approvalNeedsConfirmation(from: connector.approval, to: mode) {
            pendingApproval = mode
        } else {
            applyApproval(mode)
        }
    }

    private func applyApproval(_ mode: ConnectorApprovalMode) {
        localProblem = nil
        model.clearProblem()
        Task { @MainActor in
            let updated = await model.setApproval(id: connectorId, mode: mode)
            if updated == nil {
                localProblem = model.problem
                    ?? "The setting couldn't be changed. Try again."
            }
        }
    }

    private func removeConnector() {
        guard let connector, !isDeleting else {
            return
        }
        localProblem = nil
        model.clearProblem()
        isDeleting = true
        Task { @MainActor in
            let deleted = await model.delete(connector)
            isDeleting = false
            if deleted {
                if placeNavigation.canPop {
                    placeNavigation.pop()
                } else {
                    placeNavigation.close()
                }
            } else {
                localProblem = model.problem
                    ?? "The connector couldn't be removed. Try again."
            }
        }
    }

    private func reload() {
        localProblem = nil
        model.clearProblem()
        Task { @MainActor in
            await model.load()
            if model.loadProblem == nil, model.listing != nil {
                lastLoadedAt = Date()
            }
        }
    }
}
