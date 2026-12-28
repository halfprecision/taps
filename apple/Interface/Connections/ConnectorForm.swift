import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

enum ConnectorFormMode: Equatable, Sendable {
    case add(presetId: String?)
    case edit(id: String)
}

struct ConnectorForm: View {
    let workspace: Workspace
    let mode: ConnectorFormMode

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var addModel: ConnectorAddModel?
    @State private var addBaseline: AddValues?
    @State private var unavailableOffer: ConnectorOffer?
    @State private var startedWithTarget = false
    @State private var isRemoving = false
    @State private var editDraft: ConnectorEditDraft?
    @State private var editOriginal: Connector?
    @State private var editReplacingKey = false
    @State private var editReady = false
    @State private var editFailed = false
    @State private var editMessage = "That connector no longer exists."
    @State private var editAttempt = 0
    @State private var localProblem: String?
    @State private var didSave = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case addName
        case addAddress
        case addKey
        case editName
        case editAddress
        case editKey
    }

    private struct AddValues: Equatable {
        let name: String
        let address: String
        let key: String

        @MainActor
        init(_ model: ConnectorAddModel) {
            self.name = model.nameText
            self.address = model.addressText
            self.key = model.keyText
        }
    }

    private var manager: ConnectorsModel {
        workspace.connectors
    }

    private var registrationID: String {
        switch mode {
        case .add:
            return "connector-form-add"
        case .edit(let id):
            return "connector-form-edit-\(id)"
        }
    }

    private var headerTitle: String {
        if unavailableOffer != nil {
            return "Sign-in needed"
        }
        switch mode {
        case .add:
            return "Add connector"
        case .edit:
            return "Edit connector"
        }
    }

    private var formName: String {
        switch mode {
        case .add:
            return addModel?.targetName ?? "connector"
        case .edit:
            return editOriginal?.displayName ?? "connector"
        }
    }

    private var editDirty: Bool {
        guard !didSave, let draft = editDraft else {
            return false
        }
        return !draft.patch().isEmpty
    }

    private var addDirty: Bool {
        guard let model = addModel, let baseline = addBaseline else {
            return false
        }
        if case .details = model.step {
            return baseline != AddValues(model)
        }
        return false
    }

    private var currentDirty: Bool {
        switch mode {
        case .add:
            return addDirty
        case .edit:
            return editDirty
        }
    }

    private var canSaveCurrent: Bool {
        switch mode {
        case .add:
            guard let model = addModel else {
                return false
            }
            if case .details = model.step {
                return !model.isConnecting && !manager.isWorking && model.canConnect
            }
            if case .connected = model.step {
                return true
            }
            return false
        case .edit:
            guard editReady, let draft = editDraft else {
                return false
            }
            let canAttempt = !draft.patch().isEmpty
                || editOriginal?.status == .disconnected
            return canAttempt && !manager.isWorking
        }
    }

    var body: some View {
        ScreenFrame(
            title: headerTitle,
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl),
            trailing: AnyView(trailingControl)
        ) {
            screenContent
        }
        .task(id: mode) {
            await prepareForMode()
        }
        .onDisappear {
            workspace.dirtyForms.unregister(id: registrationID)
            addModel?.cancel()
            manager.clearProblem()
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if unavailableOffer != nil {
            navigationBackButton
        } else {
            switch mode {
            case .add:
                addLeadingControl
            case .edit:
                if editReady {
                    TextAction(title: "Cancel") {
                        cancelEdit()
                    }
                } else {
                    navigationBackButton
                }
            }
        }
    }

    @ViewBuilder
    private var addLeadingControl: some View {
        if let addModel {
            if addModel.isConnecting {
                RoundAction(
                    symbol: .back,
                    label: "Back",
                    surface: placeNavigation.actionSurface,
                    isEnabled: false
                ) {}
            } else if case .details = addModel.step, !startedWithTarget {
                RoundAction(
                    symbol: .back,
                    label: "Back",
                    surface: placeNavigation.actionSurface
                ) {
                    workspace.leave(placeNavigation.leaveScope) {
                        goBackToChoose(addModel)
                        registerDirtyForm()
                    }
                }
            } else if case .choose = addModel.step {
                navigationBackButton
            } else {
                RoundAction(
                    symbol: placeNavigation.canPop ? .back : .close,
                    label: placeNavigation.canPop ? "Back" : "Close",
                    surface: placeNavigation.actionSurface
                ) {
                    requestAddClose(addModel)
                }
            }
        } else {
            navigationBackButton
        }
    }

    @ViewBuilder
    private var navigationBackButton: some View {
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
    private var trailingControl: some View {
        if case .edit = mode,
           editReady,
           let draft = editDraft {
            let canAttempt = !draft.patch().isEmpty
                || editOriginal?.status == .disconnected
            HeaderSave(
                isEnabled: canAttempt && !manager.isWorking,
                isBusy: manager.isWorking
            ) {
                Task {
                    if await saveEdit() {
                        finishAfterSave()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var screenContent: some View {
        if let offer = unavailableOffer {
            unavailableView(offer)
        } else {
            switch mode {
            case .add:
                if let addModel {
                    addContent(addModel)
                } else {
                    loadingView
                }
            case .edit:
                editContent
            }
        }
    }

    private var loadingView: some View {
        VStack {
            DelayedWorkRing()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 80)
    }

    private func unavailableView(_ offer: ConnectorOffer) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                ConnectorMark(
                    id: offer.id,
                    size: GeometryTokens.rowLogoSize
                )
                Text("\(offer.name) needs a sign-in page")
                    .font(TypeStyle.heading)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(offer.detail)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(offer.note)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .readingColumn()
        }
    }

    @ViewBuilder
    private func addContent(_ model: ConnectorAddModel) -> some View {
        switch model.step {
        case .choose:
            chooseView(model)
        case .details:
            detailsView(model)
        case .connecting, .connected, .needsAttention:
            if model.isConnecting {
                connectingView(model)
            } else if case .connected(let connector) = model.step {
                connectedView(model, connector: connector)
            } else if case .needsAttention(let connector) = model.step {
                attentionView(model, connector: connector)
            } else {
                loadingView
            }
        }
    }

    private func chooseView(_ model: ConnectorAddModel) -> some View {
        let available = workspace.connectorOffers().filter(\.available)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let problem = localProblem ?? model.problem ?? manager.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                        .padding(.bottom, Spacing.sm)
                }
                Text("Choose a service")
                    .font(TypeStyle.heading)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !available.isEmpty {
                    GroupLabel(title: "Available")
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(available.enumerated()), id: \.element.id) { index, offer in
                            if index > 0 {
                                RowSeparator(leading: GeometryTokens.rowLogoTextStart)
                            }
                            chooseServiceRow(offer, model: model)
                        }
                    }
                }
                GroupLabel(title: "Your own")
                chooseCustomRow(model)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func chooseServiceRow(
        _ offer: ConnectorOffer,
        model: ConnectorAddModel
    ) -> some View {
        Button {
            guard let preset = offer.preset else {
                return
            }
            localProblem = nil
            model.clearProblem()
            model.choosePreset(preset)
            addBaseline = AddValues(model)
            workspace.dirtyForms.refresh()
        } label: {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                ConnectorMark(id: offer.id)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(offer.name)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .multilineTextAlignment(.leading)
                    Text(offer.summary)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: Spacing.xs)
            }
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowTwoLines,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityElement(children: .combine)
    }

    private func chooseCustomRow(_ model: ConnectorAddModel) -> some View {
        Button {
            localProblem = nil
            model.clearProblem()
            model.chooseCustom()
            addBaseline = AddValues(model)
            workspace.dirtyForms.refresh()
        } label: {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                ConnectorMark(id: "custom-address")
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text("Your own server")
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    Text("Connect with an address and a key")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
                Spacer(minLength: Spacing.xs)
            }
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowTwoLines,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityElement(children: .combine)
    }

    private func detailsView(_ model: ConnectorAddModel) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    if let problem = localProblem ?? model.problem ?? manager.problem {
                        Text(ConnectionCopy.message(text: problem))
                            .font(TypeStyle.second)
                            .foregroundStyle(style.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                    }
                    Text(model.targetName)
                        .font(TypeStyle.heading)
                        .foregroundStyle(style.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let hint = model.preset?.hint, !hint.isEmpty {
                        Text(hint)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    SettingsGroup {
                        SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                            fieldColumn(title: "Name") {
                                TextField("Name", text: addNameBinding)
                                    .font(TypeStyle.body)
                                    .foregroundStyle(style.ink.color)
                                    .textFieldStyle(PlainTextFieldStyle())
                                    .frame(minHeight: GeometryTokens.minimumTouch)
                                    .focused($focusedField, equals: .addName)
                                    .appFieldFocusRing(isFocused: focusedField == .addName, shape: .field)
                                    .accessibilityLabel("Name")
                            }
                        }
                        SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                            fieldColumn(title: "Address") {
                                TextField(
                                    "https://notes.example.invalid/mcp",
                                    text: addAddressBinding
                                )
                                .font(TypeStyle.code)
                                .foregroundStyle(style.ink.color)
                                .textFieldStyle(PlainTextFieldStyle())
                                .frame(minHeight: GeometryTokens.minimumTouch)
                                .focused($focusedField, equals: .addAddress)
                                .appFieldFocusRing(isFocused: focusedField == .addAddress, shape: .field)
                                .accessibilityLabel("Address")
                            }
                        }
                        SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                            fieldColumn(title: "Key") {
                                SecureField("Sample key", text: addKeyBinding)
                                    .font(TypeStyle.body)
                                    .foregroundStyle(style.ink.color)
                                    .textFieldStyle(PlainTextFieldStyle())
                                    .frame(minHeight: GeometryTokens.minimumTouch)
                                    .focused($focusedField, equals: .addKey)
                                    .appFieldFocusRing(isFocused: focusedField == .addKey, shape: .field)
                                    .accessibilityLabel("Key")
                                TextAction(title: "Use sample key") {
                                    model.keyText = "sample-key"
                                    workspace.dirtyForms.refresh()
                                }
                            }
                        }
                    }
                    Text("Use sample details in this demo. Nothing leaves this device.")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.lg)
                .readingColumn()
            }
            CommitAction(
                title: "Connect",
                role: .primary,
                isEnabled: !model.isConnecting && !manager.isWorking,
                isBusy: model.isConnecting || manager.isWorking
            ) {
                connectAdd(model)
            }
            .padding(.horizontal, GeometryTokens.containerEdge)
            .padding(.bottom, Spacing.md)
        }
    }

    private func connectingView(_ model: ConnectorAddModel) -> some View {
        VStack(spacing: Spacing.sm) {
            WorkRing()
            Text("Connecting to \(model.targetName)")
                .font(TypeStyle.title)
                .foregroundStyle(style.ink.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("Checking the address and key.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func connectedView(
        _ model: ConnectorAddModel,
        connector: Connector
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            ConnectorMark(id: connector.id, size: GeometryTokens.rowLogoSize)
            Text("Connected")
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .accessibilityAddTraits(.isHeader)
            Text("\(connector.displayName) is ready for Taps to use.")
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            CommitAction(
                title: "Done",
                role: .primary,
                expands: false
            ) {
                model.cancel()
                workspace.dirtyForms.unregister(id: registrationID)
                placeNavigation.finish()
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .readingColumn()
    }

    private func attentionView(
        _ model: ConnectorAddModel,
        connector: Connector
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                ConnectorMark(id: connector.id, size: GeometryTokens.rowLogoSize)
                Text("Needs attention")
                    .font(TypeStyle.heading)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(connector.displayName)
                    .font(TypeStyle.title)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                let errorText = ConnectionCopy.message(
                    text: localProblem
                        ?? model.problem
                        ?? manager.problem
                        ?? connector.lastError
                        ?? "The connector couldn't connect."
                )
                Text(errorText)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(errorText)")
                CommitAction(
                    title: "Try again",
                    role: .primary,
                    isEnabled: !model.isConnecting && !manager.isWorking && !isRemoving,
                    isBusy: model.isConnecting
                ) {
                    localProblem = nil
                    Task { @MainActor in
                        await model.retry()
                    }
                }
                CommitAction(
                    title: "Keep it",
                    role: .secondary,
                    isEnabled: !model.isConnecting && !isRemoving
                ) {
                    model.keep()
                    workspace.dirtyForms.unregister(id: registrationID)
                    placeNavigation.finish()
                }
                TextAction(
                    title: "Remove it",
                    role: .destructive,
                    isEnabled: !model.isConnecting && !isRemoving && !manager.isWorking
                ) {
                    removeConnector(model)
                }
                if isRemoving {
                    HStack(spacing: Spacing.xs) {
                        WorkRing()
                        Text("Removing")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private var addNameBinding: Binding<String> {
        Binding(
            get: { addModel?.nameText ?? "" },
            set: { value in
                localProblem = nil
                addModel?.nameText = value
                workspace.dirtyForms.refresh()
            }
        )
    }

    private var addAddressBinding: Binding<String> {
        Binding(
            get: { addModel?.addressText ?? "" },
            set: { value in
                localProblem = nil
                addModel?.addressText = value
                workspace.dirtyForms.refresh()
            }
        )
    }

    private var addKeyBinding: Binding<String> {
        Binding(
            get: { addModel?.keyText ?? "" },
            set: { value in
                localProblem = nil
                addModel?.keyText = value
                workspace.dirtyForms.refresh()
            }
        )
    }

    @ViewBuilder
    private var editContent: some View {
        if editFailed {
            StateNote(
                kind: .error(message: editMessage),
                retry: {
                    editFailed = false
                    if case .edit(let id) = mode {
                        Task { @MainActor in
                            await loadEditConnector(id: id)
                        }
                    }
                }
            )
        } else if editReady, let draft = editDraft {
            editView(draft)
        } else {
            loadingView
        }
    }

    private func editView(_ draft: ConnectorEditDraft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                if let problem = localProblem ?? manager.problem ?? draft.problem() {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                }
                SettingsGroup {
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        fieldColumn(title: "Name") {
                            TextField("Name", text: editNameBinding)
                                .font(TypeStyle.body)
                                .foregroundStyle(style.ink.color)
                                .textFieldStyle(PlainTextFieldStyle())
                                .frame(minHeight: GeometryTokens.minimumTouch)
                                .focused($focusedField, equals: .editName)
                                .appFieldFocusRing(isFocused: focusedField == .editName, shape: .field)
                                .accessibilityLabel("Name")
                        }
                    }
                    if !draft.isStdio {
                        SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                            fieldColumn(title: "Address") {
                                TextField("Address", text: editAddressBinding)
                                    .font(TypeStyle.code)
                                    .foregroundStyle(style.ink.color)
                                    .textFieldStyle(PlainTextFieldStyle())
                                    .frame(minHeight: GeometryTokens.minimumTouch)
                                    .focused($focusedField, equals: .editAddress)
                                    .appFieldFocusRing(isFocused: focusedField == .editAddress, shape: .field)
                                    .accessibilityLabel("Address")
                            }
                        }
                    }
                    SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                        editKeyField(draft)
                    }
                }
                Text("Use a sample key only in this demo. Nothing leaves this device.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, GeometryTokens.containerEdge)
            .padding(.top, Spacing.md)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    @ViewBuilder
    private func editKeyField(_ draft: ConnectorEditDraft) -> some View {
        if draft.isStdio {
            Text("This connector runs a command on the server. Only its name can be changed here.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            fieldColumn(title: "Access key") {
                if draft.hasSavedKey && !editReplacingKey {
                    HStack(alignment: .center, spacing: Spacing.sm) {
                        Text(draft.keyPreview ?? "Saved")
                            .font(TypeStyle.code)
                            .foregroundStyle(style.ink.color)
                        Spacer(minLength: Spacing.xs)
                        TextAction(title: "Replace") {
                            editReplacingKey = true
                            updateEditDraft { value in
                                value.newKey = ""
                            }
                        }
                    }
                } else if draft.hasSavedKey && editReplacingKey {
                    SecureField("Sample key", text: editKeyBinding)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .textFieldStyle(PlainTextFieldStyle())
                        .frame(minHeight: GeometryTokens.minimumTouch)
                        .focused($focusedField, equals: .editKey)
                        .appFieldFocusRing(isFocused: focusedField == .editKey, shape: .field)
                        .accessibilityLabel("New access key")
                    TextAction(title: "Cancel") {
                        editReplacingKey = false
                        updateEditDraft { value in
                            value.newKey = ""
                        }
                    }
                } else {
                    SecureField("Sample key", text: editKeyBinding)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .textFieldStyle(PlainTextFieldStyle())
                        .frame(minHeight: GeometryTokens.minimumTouch)
                        .focused($focusedField, equals: .editKey)
                        .appFieldFocusRing(isFocused: focusedField == .editKey, shape: .field)
                        .accessibilityLabel("Access key")
                }
            }
        }
    }

    private var editNameBinding: Binding<String> {
        Binding(
            get: { editDraft?.name ?? "" },
            set: { value in
                localProblem = nil
                manager.clearProblem()
                updateEditDraft { draft in
                    draft.name = value
                }
            }
        )
    }

    private var editAddressBinding: Binding<String> {
        Binding(
            get: { editDraft?.address ?? "" },
            set: { value in
                localProblem = nil
                manager.clearProblem()
                updateEditDraft { draft in
                    draft.address = value
                }
            }
        )
    }

    private var editKeyBinding: Binding<String> {
        Binding(
            get: { editDraft?.newKey ?? "" },
            set: { value in
                localProblem = nil
                manager.clearProblem()
                updateEditDraft { draft in
                    draft.newKey = value
                }
            }
        )
    }

    private func fieldColumn<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .font(TypeStyle.label)
                .foregroundStyle(style.quiet.color)
            content()
        }
        .padding(.vertical, Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func updateEditDraft(_ change: (inout ConnectorEditDraft) -> Void) {
        guard var draft = editDraft else {
            return
        }
        change(&draft)
        editDraft = draft
        workspace.dirtyForms.refresh()
    }

    @MainActor
    private func prepareForMode() async {
        localProblem = nil
        didSave = false
        editReplacingKey = false
        manager.clearProblem()
        switch mode {
        case .add(let presetId):
            editDraft = nil
            editOriginal = nil
            editReady = false
            editFailed = false
            unavailableOffer = nil
            startedWithTarget = false
            addBaseline = nil
            if let presetId,
               let offer = workspace.connectorOffers().first(where: { $0.id == presetId }) {
                if let preset = offer.preset {
                    let model = ConnectorAddModel(
                        manager: manager,
                        target: .preset(preset)
                    )
                    addModel = model
                    addBaseline = AddValues(model)
                    startedWithTarget = true
                } else {
                    unavailableOffer = offer
                    addModel = nil
                }
            } else {
                let model = ConnectorAddModel(manager: manager)
                addModel = model
                startedWithTarget = false
            }
            if unavailableOffer == nil {
                registerDirtyForm()
            }
        case .edit(let id):
            addModel = nil
            unavailableOffer = nil
            editReady = false
            editFailed = false
            await loadEditConnector(id: id)
        }
    }

    @MainActor
    private func loadEditConnector(id: String) async {
        if manager.listing == nil && !manager.isLoading {
            await manager.load()
        }
        guard !Task.isCancelled else {
            return
        }
        if let connector = manager.connectors.first(where: { $0.id == id }) {
            editOriginal = connector
            editDraft = ConnectorEditDraft(connector: connector)
            editReady = true
            editFailed = false
            editReplacingKey = false
            registerDirtyForm()
        } else {
            editReady = false
            editFailed = true
            editMessage = ConnectionCopy.message(text: manager.loadProblem ?? "That connector no longer exists.")
            workspace.dirtyForms.unregister(id: registrationID)
        }
    }

    private func registerDirtyForm() {
        workspace.dirtyForms.register(
            DirtyFormRegistration(
                id: registrationID,
                name: formName,
                scope: placeNavigation.leaveScope,
                isDirty: {
                    if case .add = mode {
                        return addDirty
                    }
                    return editDirty
                },
                canSave: {
                    canSaveCurrent
                },
                save: {
                    await saveCurrent()
                },
                discard: {
                    discardCurrent()
                },
                finish: {
                    placeNavigation.finish()
                }
            )
        )
        workspace.dirtyForms.refresh()
    }

    private func cancelEdit() {
        workspace.leave(placeNavigation.leaveScope) {
            placeNavigation.finish()
        }
    }

    private func requestAddClose(_ model: ConnectorAddModel) {
        workspace.leave(placeNavigation.leaveScope) {
            model.cancel()
            placeNavigation.finish()
        }
    }

    private func goBackToChoose(_ model: ConnectorAddModel) {
        localProblem = nil
        if !model.back() {
            model.reset()
        }
        addBaseline = nil
        workspace.dirtyForms.refresh()
    }

    private func discardCurrent() {
        switch mode {
        case .add:
            addModel?.cancel()
            addBaseline = nil
        case .edit:
            if let original = editOriginal {
                editDraft = ConnectorEditDraft(connector: original)
                editReplacingKey = false
            }
        }
        localProblem = nil
        workspace.dirtyForms.refresh()
    }

    @MainActor
    private func saveCurrent() async -> Bool {
        switch mode {
        case .add:
            return await saveAdd()
        case .edit:
            return await saveEdit()
        }
    }

    @MainActor
    private func saveAdd() async -> Bool {
        guard let model = addModel else {
            return false
        }
        if case .connected = model.step {
            return true
        }
        if case .details = model.step {
            localProblem = nil
            await model.connect()
            workspace.dirtyForms.refresh()
            if case .connected = model.step {
                return true
            }
            if let problem = model.problem ?? manager.problem {
                localProblem = problem
            }
        }
        return false
    }

    @MainActor
    private func saveEdit() async -> Bool {
        guard let draft = editDraft, let original = editOriginal else {
            return false
        }
        localProblem = nil
        manager.clearProblem()
        if let problem = draft.problem() {
            localProblem = problem
            workspace.dirtyForms.refresh()
            return false
        }
        let patch = draft.patch()
        if patch.isEmpty {
            guard original.status == .disconnected else {
                return false
            }
            let refreshed = await manager.refresh(original)
            workspace.dirtyForms.refresh()
            if let refreshed {
                editOriginal = refreshed
                editDraft = ConnectorEditDraft(connector: refreshed)
                if refreshed.status == .connected {
                    didSave = true
                    localProblem = nil
                    workspace.dirtyForms.refresh()
                    return true
                }
                localProblem = refreshed.lastError
                    ?? "The connector still needs attention."
                workspace.dirtyForms.refresh()
                return false
            }
            localProblem = manager.problem
                ?? "The connector couldn't be connected. Try again."
            workspace.dirtyForms.refresh()
            return false
        }
        let updated = await manager.update(original, patch)
        workspace.dirtyForms.refresh()
        if let updated {
            editOriginal = updated
            editDraft = ConnectorEditDraft(connector: updated)
            didSave = true
            localProblem = nil
            workspace.dirtyForms.refresh()
            return true
        }
        localProblem = manager.problem
            ?? "The connector couldn't be saved. Try again."
        workspace.dirtyForms.refresh()
        return false
    }

    private func finishAfterSave() {
        workspace.dirtyForms.unregister(id: registrationID)
        placeNavigation.finish()
    }

    private func connectAdd(_ model: ConnectorAddModel) {
        guard !model.isConnecting else {
            return
        }
        localProblem = nil
        manager.clearProblem()
        Task { @MainActor in
            await model.connect()
            workspace.dirtyForms.refresh()
        }
    }

    private func removeConnector(_ model: ConnectorAddModel) {
        guard !isRemoving else {
            return
        }
        localProblem = nil
        manager.clearProblem()
        isRemoving = true
        Task { @MainActor in
            let removed = await model.remove()
            isRemoving = false
            if removed {
                workspace.dirtyForms.unregister(id: registrationID)
                placeNavigation.finish()
            } else {
                localProblem = model.problem
                    ?? manager.problem
                    ?? "The connector couldn't be removed. Try again."
            }
        }
    }
}
