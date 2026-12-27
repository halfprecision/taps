import Foundation
import SwiftUI
import TapsCore

extension View {
    func connectorFieldBox(_ background: ColorToken = Palette.surfaceRaised) -> some View {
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

struct ConnectorCapsuleLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textPrimary.color)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Palette.selection.color, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

private struct ConnectorSheetChrome: ViewModifier {
    let background: ColorToken
    let minWidth: CGFloat
    let minHeight: CGFloat

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            content
                .background(background.color.ignoresSafeArea())
                .presentationDetents([.large])
                .presentationBackground(background.color)
        } else {
            content
                .background(background.color.ignoresSafeArea())
                .frame(minWidth: minWidth, minHeight: minHeight)
                .presentationBackground(background.color)
        }
        #else
        content
            .background(background.color.ignoresSafeArea())
            .frame(minWidth: minWidth, minHeight: minHeight)
        #endif
    }
}

extension View {
    func connectorSheetChrome(
        background: ColorToken,
        minWidth: CGFloat = 440,
        minHeight: CGFloat = 560
    ) -> some View {
        modifier(ConnectorSheetChrome(
            background: background,
            minWidth: minWidth,
            minHeight: minHeight
        ))
    }
}

struct ConnectorDetailView: View {
    let manager: ConnectorsModel
    let connectorID: String
    let onClose: () -> Void

    private enum Page: Equatable {
        case main
        case tools
        case edit
        case remove
    }

    @State private var page: Page = .main
    @State private var isTogglingEnabled = false
    @State private var isSettingApproval = false

    private var connector: Connector? {
        manager.connectors.first { $0.id == connectorID }
    }

    private var approvalChoices: [ConnectorApprovalMode] {
        [.changes, .always, .never]
    }

    private var adminTokenBinding: Binding<String> {
        Binding(
            get: { manager.tokenText },
            set: { manager.tokenText = $0 }
        )
    }

    var body: some View {
        Group {
            if let connector {
                pageContent(connector)
            } else {
                Color.clear
            }
        }
        .connectorSheetChrome(background: Palette.surface)
        .onChange(of: connector == nil) { _, isGone in
            if isGone {
                onClose()
            }
        }
        .onAppear {
            if connector == nil {
                onClose()
            }
        }
    }

    @ViewBuilder
    private func pageContent(_ connector: Connector) -> some View {
        switch page {
        case .main:
            mainPage(connector)
        case .tools:
            toolsPage(connector)
        case .edit:
            ConnectorEditPage(
                manager: manager,
                connector: connector,
                adminTokenBinding: adminTokenBinding,
                onBack: {
                    go(.main)
                },
                onSaved: { updated in
                    if updated.status == .error {
                        manager.clearProblem()
                    } else {
                        go(.main)
                    }
                }
            )
        case .remove:
            ConnectorRemovePage(
                manager: manager,
                connector: connector,
                adminTokenBinding: adminTokenBinding,
                onKeep: {
                    go(.main)
                },
                onRemoved: {
                    onClose()
                }
            )
        }
    }

    private func go(_ newPage: Page) {
        manager.clearProblem()
        isTogglingEnabled = false
        isSettingApproval = false
        page = newPage
    }

    // MARK: Main

    private var mainHeader: some View {
        HStack {
            RoundButton(
                systemName: "xmark",
                label: "Close",
                action: onClose
            )
            Spacer(minLength: 0)
        }
        .frame(minHeight: Metrics.roundButton)
    }

    private func mainPage(_ connector: Connector) -> some View {
        VStack(spacing: 0) {
            mainHeader
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 12)
                .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem = manager.problem {
                        problemText(problem)
                    }
                    connectorHeader(connector)
                    if connector.status == .error {
                        errorCard(connector)
                    }
                    firstCard(connector)
                    captions(connector)
                    actionsCard(connector)
                    if manager.needsAdminToken {
                        AdminTokenField(
                            token: adminTokenBinding,
                            noun: "connectors",
                            isEnabled: !manager.isWorking
                        )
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
    }

    private func connectorHeader(_ connector: Connector) -> some View {
        HStack(spacing: 14) {
            ConnectorLogoTile(
                imageName: connectorImageName(connector),
                name: connector.displayName,
                size: 64,
                imageSize: 38,
                cornerRadius: 16
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(connector.displayName)
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                    .accessibilityAddTraits(.isHeader)
                Text(statusTitle(connector))
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(statusColor(connector))
            }
            Spacer(minLength: 0)
        }
    }

    private func connectorImageName(_ connector: Connector) -> String? {
        ConnectorDirectory.match(connector)?.imageName
    }

    private func statusTitle(_ connector: Connector) -> String {
        switch connector.status {
        case .connected:
            return "Connected"
        case .error:
            return connector.lastError == ConnectorDirectory.authErrorMessage
                ? "Key no longer works"
                : "Couldn't connect"
        case .disabled:
            return "Turned off"
        case .disconnected:
            return "Not connected yet"
        case .unknown:
            return "Status unknown"
        }
    }

    private func statusColor(_ connector: Connector) -> Color {
        connector.status == .error ? Palette.attention.color : Palette.textSecondary.color
    }

    private func problemText(_ text: String) -> some View {
        Text(text)
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func isAuthError(_ connector: Connector) -> Bool {
        connector.status == .error
            && connector.lastError == ConnectorDirectory.authErrorMessage
    }

    private func presetKeyURL(_ connector: Connector) -> URL? {
        guard let info = ConnectorDirectory.match(connector) else {
            return nil
        }
        return ConnectorService.preset(id: info.id)?.keyUrl
    }

    @ViewBuilder
    private func errorCard(_ connector: Connector) -> some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text(connector.lastError ?? "Couldn't connect")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if isAuthError(connector) {
                    if let keyURL = presetKeyURL(connector) {
                        Link(destination: keyURL) {
                            HStack(spacing: 8) {
                                Text("Get a key")
                                    .font(TypeToken.body.font.weight(.semibold))
                                    .foregroundStyle(Palette.textPrimary.color)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.textSecondary.color)
                            }
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Palette.selection.color, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if manager.canEdit(connector) {
                        PillButton(
                            title: "Replace key",
                            style: .primary,
                            action: {
                                go(.edit)
                            }
                        )
                    }
                }
            }
        }
    }

    private func firstCardVisible(_ connector: Connector) -> Bool {
        connector.isManaged
            || connector.supportsApproval
            || !connector.tools.isEmpty
    }

    @ViewBuilder
    private func firstCard(_ connector: Connector) -> some View {
        if firstCardVisible(connector) {
            let hasApproval = connector.supportsApproval
            let hasTools = !connector.tools.isEmpty
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    if connector.isManaged {
                        enabledRow(connector)
                        if hasApproval || hasTools {
                            CardSeparator()
                        }
                    }
                    if hasApproval {
                        approvalRow(connector, connector.approval)
                        if hasTools {
                            CardSeparator()
                        }
                    }
                    if hasTools {
                        toolsRow(connector)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func enabledRow(_ connector: Connector) -> some View {
        if isTogglingEnabled {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turned on")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text("Taps may use it")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                Spacer(minLength: 8)
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textPrimary.color)
            }
            .frame(minHeight: 44)
        } else {
            Toggle(
                isOn: Binding(
                    get: { connector.enabled },
                    set: { newValue in
                        setEnabled(newValue, connector: connector)
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turned on")
                        .font(TypeToken.body.font)
                    Text("Taps may use it")
                        .font(TypeToken.secondary.font)
                }
            }
            .toggleStyle(TapsToggleStyle())
            .disabled(!manager.canManage)
        }
    }

    private func approvalRow(
        _ connector: Connector,
        _ approval: ConnectorApprovalMode
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ask me first")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                if !approval.detail.isEmpty {
                    Text(approval.detail)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
            Spacer(minLength: 8)
            if manager.canManage {
                if isSettingApproval {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.textPrimary.color)
                } else {
                    Menu {
                        ForEach(approvalChoices, id: \.text) { mode in
                            Button {
                                setApproval(mode, connector: connector)
                            } label: {
                                Text(mode.title)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(approval.title)
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textPrimary.color)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.textHint.color)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Ask me first")
                }
            } else {
                Text(approval.title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
        .frame(minHeight: 44)
    }

    private func toolsRow(_ connector: Connector) -> some View {
        Button {
            go(.tools)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tools")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text(toolsSummary(connector.tools))
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toolsSummary(_ tools: [ConnectorTool]) -> String {
        let count = tools.count
        if count == 0 {
            return "No tools"
        }
        if count == 1 {
            return tools[0].name
        }
        if count == 2 {
            return "\(tools[0].name) and \(tools[1].name)"
        }
        let hidden = count - 2
        return "\(tools[0].name), \(tools[1].name) and \(hidden) more"
    }

    @ViewBuilder
    private func captions(_ connector: Connector) -> some View {
        if !connector.isManaged {
            caption("Set in the server's configuration.")
        }
        if !connector.supportsApproval {
            caption("Taps can use this without asking. This server can't ask first yet.")
        }
        if !manager.canManage {
            caption("Connector settings are read-only on this server.")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textHint.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func actionsCard(_ connector: Connector) -> some View {
        let showsCheck = manager.canManage
        let showsEdit = manager.canEdit(connector)
        let showsRemove = manager.canEdit(connector)
        if showsCheck || showsEdit || showsRemove {
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    if showsCheck {
                        checkRow(connector)
                        if showsEdit || showsRemove {
                            CardSeparator()
                        }
                    }
                    if showsEdit {
                        actionRow(
                            title: "Edit",
                            systemName: "pencil",
                            color: Palette.textPrimary
                        ) {
                            go(.edit)
                        }
                        if showsRemove {
                            CardSeparator()
                        }
                    }
                    if showsRemove {
                        actionRow(
                            title: "Remove",
                            systemName: "trash",
                            color: Palette.destructive
                        ) {
                            go(.remove)
                        }
                    }
                }
            }
        }
    }

    private func checkRow(_ connector: Connector) -> some View {
        let isRefreshing = manager.isRefreshing(id: connector.id)
        let isEnabled = connector.enabled && !isRefreshing && !manager.isWorking
        return Button {
            refresh(connector)
        } label: {
            HStack(spacing: 12) {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.textPrimary.color)
                        .frame(width: 20)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                        .frame(width: 20)
                }
                Text("Check again")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled || isRefreshing ? 1 : 0.4)
    }

    private func actionRow(
        title: String,
        systemName: String,
        color: ColorToken,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color.color)
                    .frame(width: 20)
                Text(title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(color.color)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(manager.isWorking)
    }

    private func setEnabled(_ value: Bool, connector: Connector) {
        guard manager.canManage, !isTogglingEnabled else {
            return
        }
        manager.clearProblem()
        isTogglingEnabled = true
        Task { @MainActor in
            _ = await manager.update(connector, ConnectorPatch(enabled: value))
            isTogglingEnabled = false
        }
    }

    private func setApproval(_ mode: ConnectorApprovalMode, connector: Connector) {
        guard manager.canManage, !isSettingApproval else {
            return
        }
        manager.clearProblem()
        isSettingApproval = true
        Task { @MainActor in
            _ = await manager.setApproval(id: connector.id, mode: mode)
            isSettingApproval = false
        }
    }

    private func refresh(_ connector: Connector) {
        guard connector.enabled, !manager.isRefreshing(id: connector.id), !manager.isWorking else {
            return
        }
        manager.clearProblem()
        Task { @MainActor in
            _ = await manager.refresh(connector)
        }
    }

    // MARK: Tools

    private func toolsPage(_ connector: Connector) -> some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: {
                go(.main)
            }) {
                Text("Tools")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let problem = manager.problem {
                        problemText(problem)
                    }
                    if connector.tools.isEmpty {
                        Text("No tools")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    } else {
                        CardGroup {
                            VStack(alignment: .leading, spacing: 0) {
                                SeparatedRows(connector.tools) { tool in
                                    toolRow(tool)
                                }
                            }
                        }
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
    }

    private func toolRow(_ tool: ConnectorTool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tool.name)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            if !tool.description.isEmpty {
                Text(tool.description)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ConnectorEditPage: View {
    let manager: ConnectorsModel
    let connector: Connector
    let adminTokenBinding: Binding<String>
    let onBack: () -> Void
    let onSaved: (Connector) -> Void

    @State private var draft: ConnectorEditDraft
    @State private var isReplacingKey = false
    @State private var localProblem: String?

    init(
        manager: ConnectorsModel,
        connector: Connector,
        adminTokenBinding: Binding<String>,
        onBack: @escaping () -> Void,
        onSaved: @escaping (Connector) -> Void
    ) {
        self.manager = manager
        self.connector = connector
        self.adminTokenBinding = adminTokenBinding
        self.onBack = onBack
        self.onSaved = onSaved
        _draft = State(initialValue: ConnectorEditDraft(connector: connector))
    }

    var body: some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: onBack) {
                Text("Edit \(connector.displayName)")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let problem = localProblem ?? manager.problem {
                        problemText(problem)
                    }
                    if connector.status == .error {
                        errorReason
                    }
                    nameField
                    if draft.isStdio {
                        Text("Only the name can be edited here.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    } else {
                        addressField
                        keySection
                        Text("Kept on your server, not on this device. If you change the server, enter the key again.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                        otherHeadersSection
                    }
                    if manager.needsAdminToken {
                        AdminTokenField(
                            token: adminTokenBinding,
                            noun: "connectors",
                            isEnabled: !manager.isWorking
                        )
                    }
                }
                .frame(maxWidth: 440, alignment: .leading)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PillButton(
                    title: "Save and check",
                    style: .primary,
                    isWorking: isBusy,
                    isEnabled: !isBusy,
                    action: save
                )
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(Palette.surface.color.ignoresSafeArea(edges: .bottom))
            }
        }
        .onChange(of: draft) { _, _ in
            if localProblem != nil {
                localProblem = nil
            }
        }
    }

    private var errorReason: some View {
        Text(connector.lastError ?? "Couldn't connect")
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func problemText(_ text: String) -> some View {
        Text(text)
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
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
            .connectorFieldBox()
            .plainFieldInput()
            .disabled(manager.isWorking)
        }
    }

    private var addressField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Address")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Address",
                text: $draft.address,
                prompt: Text("Address")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.code.font)
            .foregroundStyle(Palette.textPrimary.color)
            .connectorFieldBox()
            .urlFieldInput()
            .disabled(manager.isWorking)
        }
    }

    @ViewBuilder
    private var keySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Access key")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            if draft.hasSavedKey && !isReplacingKey {
                HStack(spacing: 8) {
                    Text(draft.keyPreview ?? "Saved key")
                        .font(TypeToken.code.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .privacySensitive()
                    Spacer(minLength: 0)
                    Button {
                        isReplacingKey = true
                    } label: {
                        ConnectorCapsuleLabel(text: "Replace")
                    }
                    .buttonStyle(.plain)
                    .disabled(manager.isWorking)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(
                    Palette.surfaceRaised.color,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            } else {
                HStack(spacing: 8) {
                    SecureField(
                        "Access key",
                        text: $draft.newKey,
                        prompt: Text(draft.hasSavedKey ? "New access key" : "Access key")
                            .foregroundStyle(Palette.textHint.color)
                    )
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .tint(Palette.action.color)
                    .textFieldStyle(.plain)
                    .plainFieldInput()
                    .privacySensitive()
                    .disabled(manager.isWorking)
                    if draft.newKey.isEmpty {
                        PasteButton(
                            payloadType: String.self,
                            onPaste: { strings in
                                guard let first = strings.first else {
                                    return
                                }
                                draft.newKey = first.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        )
                        .labelStyle(.titleOnly)
                        .buttonBorderShape(.capsule)
                        .tint(Palette.selection.color)
                        .disabled(manager.isWorking)
                    } else {
                        Button {
                            draft.newKey = ""
                        } label: {
                            ConnectorCapsuleLabel(text: "Clear")
                        }
                        .buttonStyle(.plain)
                        .disabled(manager.isWorking)
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(
                    Palette.surfaceRaised.color,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
        }
    }

    @ViewBuilder
    private var otherHeadersSection: some View {
        if !draft.otherHeaders.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Other headers")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                ForEach(draft.otherHeaders, id: \.name) { header in
                    HStack(spacing: 8) {
                        Text(header.name)
                            .font(TypeToken.code.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Spacer(minLength: 0)
                        Text(header.preview)
                            .font(TypeToken.code.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                }
            }
        }
    }

    private var isBusy: Bool {
        manager.isWorking || manager.isRefreshing(id: connector.id)
    }

    private func save() {
        guard !isBusy else {
            return
        }
        if let problem = draft.problem() {
            localProblem = problem
            return
        }
        localProblem = nil
        manager.clearProblem()
        let patch = draft.patch()
        let editing = connector
        Task { @MainActor in
            let updated = patch.isEmpty && editing.enabled
                ? await manager.refresh(editing)
                : await manager.update(editing, patch)
            guard let updated else {
                localProblem = manager.problem
                return
            }
            draft = ConnectorEditDraft(connector: updated)
            isReplacingKey = false
            localProblem = nil
            onSaved(updated)
        }
    }
}

private struct ConnectorRemovePage: View {
    let manager: ConnectorsModel
    let connector: Connector
    let adminTokenBinding: Binding<String>
    let onKeep: () -> Void
    let onRemoved: () -> Void

    @State private var isRemoving = false

    var body: some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: onKeep) {
                Text("Remove")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let problem = manager.problem {
                        Text(problem)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Remove \(connector.displayName)?")
                        .font(TypeToken.pageTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    Text(removeMessage)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if manager.needsAdminToken {
                        AdminTokenField(
                            token: adminTokenBinding,
                            noun: "connectors",
                            isEnabled: !isRemoving && !manager.isWorking
                        )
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                PillButton(
                    title: "Keep",
                    style: .secondary,
                    isEnabled: !isRemoving && !manager.isWorking,
                    action: onKeep
                )
                Button {
                    remove()
                } label: {
                    HStack(spacing: 8) {
                        if isRemoving || manager.isWorking {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Palette.destructive.color)
                        }
                        Text("Remove")
                            .font(TypeToken.body.font.weight(.semibold))
                            .foregroundStyle(Palette.destructive.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRemoving || manager.isWorking)
                Text("Just need a break? Turn it off instead.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .background(Palette.surface.color.ignoresSafeArea(edges: .bottom))
        }
    }

    private var removeMessage: String {
        let count = connector.tools.count
        let toolsText: String
        if count == 0 {
            toolsText = "its tools"
        } else if count == 1 {
            toolsText = "its 1 tool"
        } else {
            toolsText = "its \(count) tools"
        }
        return "Taps loses \(toolsText) and your server deletes the key. Nothing changes in \(connector.displayName)."
    }

    private func remove() {
        guard !isRemoving, !manager.isWorking else {
            return
        }
        isRemoving = true
        manager.clearProblem()
        let deleting = connector
        Task { @MainActor in
            let deleted = await manager.delete(deleting)
            isRemoving = false
            if deleted {
                onRemoved()
            }
        }
    }
}

struct SignInNeededSheet: View {
    let info: ConnectorInfo
    let onClose: () -> Void

    var body: some View {
        #if os(iOS)
        content
            .presentationDetents([.medium])
            .presentationBackground(Palette.surface.color)
        #else
        content
            .frame(minWidth: 380, minHeight: 320)
        #endif
    }

    private var content: some View {
        VStack(spacing: 14) {
            ConnectorLogoTile(
                imageName: info.imageName,
                name: info.name,
                size: 64,
                imageSize: 38,
                cornerRadius: 16
            )
            Text("\(info.name) needs a sign-in page")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(info.reason)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            PillButton(
                title: "OK",
                style: .secondary,
                action: onClose
            )
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, Metrics.textMargin)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Palette.surface.color.ignoresSafeArea())
    }
}
