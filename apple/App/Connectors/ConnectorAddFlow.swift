import Foundation
import SwiftUI
import TapsCore

@MainActor
struct ConnectorAddFlow: View {
    let manager: ConnectorsModel
    let onClose: () -> Void

    @State private var model: ConnectorAddModel
    @State private var requestTask: Task<Void, Never>?
    @State private var signInInfo: ConnectorInfo?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        manager: ConnectorsModel,
        initialTarget: ConnectorAddModel.Target? = nil,
        onClose: @escaping () -> Void
    ) {
        self.manager = manager
        self.onClose = onClose
        _model = State(initialValue: ConnectorAddModel(manager: manager, target: initialTarget))
    }

    private var adminTokenBinding: Binding<String> {
        Binding(
            get: { manager.tokenText },
            set: { manager.tokenText = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: handleBack) {
                SetupProgress(current: progressCurrent, total: 3)
            }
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
            .id(model.stepKey)
            .transition(stepTransition)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.stepKey)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsBottomBar {
                bottomBar
            }
        }
        .background(Palette.background.color.ignoresSafeArea())
        .interactiveDismissDisabled(model.isConnecting)
        .onDisappear {
            requestTask?.cancel()
            model.cancel()
        }
        .onChange(of: model.isFinished) { _, finished in
            if finished {
                requestTask?.cancel()
                onClose()
            }
        }
        .sheet(item: $signInInfo) { info in
            SignInNeededSheet(info: info, onClose: {
                signInInfo = nil
            })
        }
        .connectorSheetChrome(background: Palette.background)
    }

    private var progressCurrent: Int {
        switch model.step {
        case .choose:
            return 1
        case .details:
            return 2
        case .connecting, .connected, .needsAttention:
            return 3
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
        case .choose, .connecting:
            return false
        case .details, .connected, .needsAttention:
            return true
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        switch model.step {
        case .choose:
            ConnectorChooseStep(
                model: model,
                manager: manager,
                adminTokenBinding: adminTokenBinding,
                onChoose: { target in
                    model.choose(target)
                },
                onSignIn: { info in
                    signInInfo = info
                }
            )
        case .details:
            ConnectorDetailsStep(
                model: model,
                manager: manager,
                adminTokenBinding: adminTokenBinding
            )
        case .connecting:
            ConnectorConnectingStep(model: model, manager: manager)
        case .connected(let connector):
            ConnectorConnectedStep(
                model: model,
                manager: manager,
                connector: connector
            )
        case .needsAttention(let connector):
            ConnectorNeedsAttentionStep(
                model: model,
                manager: manager,
                connector: connector,
                adminTokenBinding: adminTokenBinding,
                isWorking: manager.isWorking
            )
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 10) {
            switch model.step {
            case .choose, .connecting:
                EmptyView()
            case .details:
                PillButton(
                    title: "Connect",
                    isEnabled: !manager.isWorking,
                    action: {
                        run {
                            await model.connect()
                        }
                    }
                )
            case .connected:
                PillButton(
                    title: "Done",
                    action: onClose
                )
            case .needsAttention:
                PillButton(
                    title: "Try again",
                    isEnabled: !manager.isWorking,
                    action: {
                        run {
                            await model.connect()
                        }
                    }
                )
                PillButton(
                    title: "Keep it",
                    style: .secondary,
                    isEnabled: !manager.isWorking,
                    action: {
                        model.keep()
                    }
                )
                PillButton(
                    title: "Remove it",
                    style: .secondary,
                    isWorking: manager.isWorking,
                    isEnabled: !manager.isWorking,
                    action: {
                        run {
                            await model.remove()
                        }
                    }
                )
            }
        }
        .padding(.horizontal, Metrics.controlMargin)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Palette.background.color.ignoresSafeArea(edges: .bottom))
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        requestTask?.cancel()
        requestTask = Task { @MainActor in
            await operation()
        }
    }

    private func handleBack() {
        if model.isConnecting {
            return
        }
        requestTask?.cancel()
        if model.back() {
            return
        }
        model.cancel()
        onClose()
    }
}

private struct ConnectorChooseStep: View {
    let model: ConnectorAddModel
    let manager: ConnectorsModel
    let adminTokenBinding: Binding<String>
    let onChoose: (ConnectorAddModel.Target) -> Void
    let onSignIn: (ConnectorInfo) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 12)]
        }
        return [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
        ]
    }

    private var signInInfos: [ConnectorInfo] {
        ConnectorCatalog.all.filter { $0.needsSignIn }
    }

    private var presets: [ConnectorPreset] {
        ConnectorService.presets
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("What should Taps use?")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if let problem = model.problem ?? manager.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            keySection
            addressSection
            signInSection
            if manager.needsAdminToken {
                AdminTokenField(
                    token: adminTokenBinding,
                    noun: "connectors",
                    isEnabled: !manager.isWorking
                )
            }
        }
    }

    private var keySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("With a key")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                Text("About a minute")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(presets) { preset in
                    presetTile(preset)
                }
            }
        }
    }

    private func presetTile(_ preset: ConnectorPreset) -> some View {
        let connected = isConnected(preset)
        return Button {
            onChoose(.preset(preset))
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ConnectorLogoTile(
                    imageName: "Connectors/" + preset.id,
                    name: preset.name,
                    size: 44,
                    imageSize: 26,
                    cornerRadius: 12
                )
                Spacer(minLength: 8)
                Text(preset.name)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                if connected {
                    Text("Connected")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func isConnected(_ preset: ConnectorPreset) -> Bool {
        manager.connectors.contains { connector in
            ConnectorDirectory.match(connector)?.id == preset.id
        }
    }

    private var addressSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("With an address")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
            CardGroup {
                Button {
                    onChoose(.custom)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Palette.selection.color)
                            Image(systemName: "link")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Palette.textPrimary.color)
                        }
                        .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your own MCP server")
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textPrimary.color)
                                .multilineTextAlignment(.leading)
                            Text("Paste its address")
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
        }
    }

    private var signInSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Needs a sign-in page")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    SeparatedRows(signInInfos) { info in
                        Button {
                            onSignIn(info)
                        } label: {
                            HStack(spacing: 12) {
                                ConnectorLogoTile(
                                    imageName: info.imageName,
                                    name: info.name,
                                    size: 44,
                                    imageSize: 26,
                                    cornerRadius: 12
                                )
                                .opacity(0.45)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(info.name)
                                        .font(TypeToken.body.font)
                                        .foregroundStyle(Palette.textPrimary.color)
                                        .multilineTextAlignment(.leading)
                                    Text("Needs a sign-in page")
                                        .font(TypeToken.secondary.font)
                                        .foregroundStyle(Palette.textSecondary.color)
                                        .lineLimit(1)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.textHint.color)
                            }
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

private struct ConnectorKeyField: View {
    @Binding var text: String
    let prompt: String
    let isEnabled: Bool

    var body: some View {
        HStack(spacing: 8) {
            SecureField(
                prompt,
                text: $text,
                prompt: Text(prompt)
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .plainFieldInput()
            .privacySensitive()
            .disabled(!isEnabled)
            if text.isEmpty {
                PasteButton(
                    payloadType: String.self,
                    onPaste: { strings in
                        guard let first = strings.first else {
                            return
                        }
                        text = first.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                )
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
                .tint(Palette.selection.color)
                .disabled(!isEnabled)
            } else {
                Button {
                    text = ""
                } label: {
                    ConnectorCapsuleLabel(text: "Clear")
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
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

private struct ConnectorDetailsStep: View {
    let model: ConnectorAddModel
    let manager: ConnectorsModel
    let adminTokenBinding: Binding<String>

    @State private var advancedExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var preset: ConnectorPreset? {
        model.preset
    }

    private var isCustom: Bool {
        model.isCustom
    }

    private var titleText: String {
        if let preset {
            return "Paste your \(preset.name) key"
        }
        return "Connect your own server"
    }

    private var showsAddressOpenly: Bool {
        if isCustom {
            return true
        }
        return preset?.needsAddress ?? false
    }

    private var logoImageName: String? {
        guard let preset else {
            return nil
        }
        return "Connectors/" + preset.id
    }

    private var logoName: String {
        if let preset {
            return preset.name
        }
        let name = model.effectiveName
        return name.isEmpty ? "Your server" : name
    }

    private var addressPlaceholder: String {
        if let preset, let placeholder = preset.placeholder {
            return placeholder
        }
        return "https://example.com/mcp"
    }

    private var advancedSubtitle: String {
        if showsAddressOpenly {
            return isCustom ? "Name defaults to the address" : "Name is filled in"
        }
        return "Name and address are filled in"
    }

    private var nameBinding: Binding<String> {
        Binding(
            get: { model.nameText },
            set: { model.nameText = $0 }
        )
    }

    private var addressBinding: Binding<String> {
        Binding(
            get: { model.addressText },
            set: { model.addressText = $0 }
        )
    }

    private var keyBinding: Binding<String> {
        Binding(
            get: { model.keyText },
            set: { model.keyText = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ConnectorLogoTile(
                imageName: logoImageName,
                name: logoName,
                size: 64,
                imageSize: 38,
                cornerRadius: 16
            )
            Text(titleText)
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text("Taps can do whatever this key allows, so give it only what you need.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = model.problem ?? manager.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ConnectorKeyField(
                text: keyBinding,
                prompt: "Access key",
                isEnabled: true
            )
            Text("Kept on your server, not on this device.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            if let preset {
                keyCard(preset)
            }
            if showsAddressOpenly {
                openAddressField
            }
            advancedCard
            if manager.needsAdminToken {
                AdminTokenField(
                    token: adminTokenBinding,
                    noun: "connectors",
                    isEnabled: !manager.isWorking
                )
            }
        }
    }

    @ViewBuilder
    private func keyCard(_ preset: ConnectorPreset) -> some View {
        if let keyUrl = preset.keyUrl {
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    Link(destination: keyUrl) {
                        HStack(spacing: 8) {
                            Text("Get a key")
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textPrimary.color)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.textSecondary.color)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    CardSeparator()
                    Text(preset.hint)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .padding(.vertical, 10)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            CardGroup {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Get a key")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text(preset.hint)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var openAddressField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Address")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Address",
                text: addressBinding,
                prompt: Text(addressPlaceholder)
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.code.font)
            .foregroundStyle(Palette.textPrimary.color)
            .connectorFieldBox()
            .urlFieldInput()
            .disabled(manager.isWorking)
        }
    }

    private var advancedCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        advancedExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Advanced")
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textPrimary.color)
                            Text(advancedSubtitle)
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.textHint.color)
                            .rotationEffect(.degrees(advancedExpanded ? 90 : 0))
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if advancedExpanded {
                    CardSeparator()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Name")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                        TextField(
                            "Name",
                            text: nameBinding,
                            prompt: Text("Name")
                                .foregroundStyle(Palette.textHint.color)
                        )
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .connectorFieldBox(Palette.surface)
                        .plainFieldInput()
                        .disabled(manager.isWorking)
                        if !showsAddressOpenly {
                            Text("Address")
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.textSecondary.color)
                            TextField(
                                "Address",
                                text: addressBinding,
                                prompt: Text(addressPlaceholder)
                                    .foregroundStyle(Palette.textHint.color)
                            )
                            .font(TypeToken.code.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .connectorFieldBox(Palette.surface)
                            .urlFieldInput()
                            .disabled(manager.isWorking)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
        }
    }
}

private struct ConnectorConnectingStep: View {
    let model: ConnectorAddModel
    let manager: ConnectorsModel

    var body: some View {
        VStack(alignment: .center, spacing: 16) {
            ProgressView()
                .controlSize(.regular)
                .tint(Palette.textPrimary.color)
            Text("Connecting to \(model.targetName)")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let problem = model.problem ?? manager.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

private struct ConnectorConnectedStep: View {
    let model: ConnectorAddModel
    let manager: ConnectorsModel
    let connector: Connector

    private var imageName: String? {
        ConnectorDirectory.match(connector)?.imageName
    }

    private var toolsFoundText: String {
        let count = connector.tools.count
        if count == 0 {
            return "Taps found no tools."
        }
        if count == 1 {
            return "Taps found 1 tool."
        }
        return "Taps found \(count) tools."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 12) {
                ConnectorLogoTile(
                    imageName: imageName,
                    name: connector.displayName,
                    size: 64,
                    imageSize: 38,
                    cornerRadius: 16
                )
                Text("\(connector.displayName) is connected")
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(toolsFoundText)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            if let problem = model.problem ?? manager.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !connector.tools.isEmpty {
                toolsCard
            }
            approvalText
        }
    }

    private var toolsCard: some View {
        let shown = Array(connector.tools.prefix(6))
        let hidden = connector.tools.count - shown.count
        return CardGroup {
            VStack(alignment: .leading, spacing: 0) {
                SeparatedRows(shown) { tool in
                    Text(tool.name)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if hidden > 0 {
                    CardSeparator()
                    Text("and \(hidden) more")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var approvalText: some View {
        if connector.supportsApproval {
            Text(approvalSentence(connector.approval))
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Taps can use these without asking.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private func approvalSentence(_ approval: ConnectorApprovalMode) -> String {
        let name = connector.displayName
        switch approval {
        case .changes:
            return "Taps asks you before it changes something in \(name). You can switch this per connector."
        case .always:
            return "Taps asks you before everything it does in \(name). You can switch this per connector."
        case .never:
            return "Taps never asks before it uses \(name). You can switch this per connector."
        case .unknown:
            return "Taps has an approval setting for \(name). You can switch this per connector."
        }
    }
}

private struct ConnectorNeedsAttentionStep: View {
    let model: ConnectorAddModel
    let manager: ConnectorsModel
    let connector: Connector
    let adminTokenBinding: Binding<String>
    let isWorking: Bool

    private var addressPlaceholder: String {
        if let preset = model.preset, let placeholder = preset.placeholder {
            return placeholder
        }
        return "https://example.com/mcp"
    }

    private var addressBinding: Binding<String> {
        Binding(
            get: { model.addressText },
            set: { model.addressText = $0 }
        )
    }

    private var keyBinding: Binding<String> {
        Binding(
            get: { model.keyText },
            set: { model.keyText = $0 }
        )
    }

    private var imageName: String? {
        ConnectorDirectory.match(connector)?.imageName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 12) {
                ConnectorLogoTile(
                    imageName: imageName,
                    name: connector.displayName,
                    size: 64,
                    imageSize: 38,
                    cornerRadius: 16
                )
                Text("\(connector.displayName) didn't connect")
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: .infinity)
            if let problem = model.problem ?? manager.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CardGroup {
                Text(connector.lastError ?? "Couldn't connect")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Address")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                TextField(
                    "Address",
                    text: addressBinding,
                    prompt: Text(addressPlaceholder)
                        .foregroundStyle(Palette.textHint.color)
                )
                .font(TypeToken.code.font)
                .foregroundStyle(Palette.textPrimary.color)
                .connectorFieldBox()
                .urlFieldInput()
                .disabled(isWorking)
            }
            ConnectorKeyField(
                text: keyBinding,
                prompt: "Access key",
                isEnabled: !isWorking
            )
            Text("Kept on your server, not on this device.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            if manager.needsAdminToken {
                AdminTokenField(
                    token: adminTokenBinding,
                    noun: "connectors",
                    isEnabled: !isWorking
                )
            }
        }
    }
}
