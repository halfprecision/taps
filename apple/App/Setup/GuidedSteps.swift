import Foundation
import SwiftUI
import TapsCore

private extension View {
    func guidedFieldBox(background: ColorToken = Palette.surfaceRaised) -> some View {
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

private struct PlusProviderMark: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Palette.selection.color)
            Image(systemName: "plus")
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(Palette.textPrimary.color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct GuidedChoiceRow: View {
    let markPreset: String?
    let markKind: String?
    let usesPlusMark: Bool
    let title: String
    let caption: String?
    let showsChevron: Bool
    let isDimmed: Bool
    let action: (() -> Void)?

    init(
        preset: String?,
        kind: String?,
        usesPlusMark: Bool = false,
        title: String,
        caption: String? = nil,
        showsChevron: Bool = true,
        isDimmed: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.markPreset = preset
        self.markKind = kind
        self.usesPlusMark = usesPlusMark
        self.title = title
        self.caption = caption
        self.showsChevron = showsChevron
        self.isDimmed = isDimmed
        self.action = action
    }

    var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    row
                }
                .buttonStyle(.plain)
                .disabled(isDimmed)
            } else {
                row
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var row: some View {
        HStack(spacing: 12) {
            if usesPlusMark {
                PlusProviderMark(size: 32)
            } else {
                ProviderMark(preset: markPreset, kind: markKind, size: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(isDimmed ? 0.5 : 1)
    }
}

struct ChooseStepView: View {
    let model: ProviderSetupModel
    let manager: ProvidersModel
    let purpose: ProviderSetupModel.Purpose
    let onStart: () -> Void
    let onChoose: (ProviderSetupModel.Choice) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityFocusState private var problemFocused: Bool

    private enum RowKind {
        case saved(Provider)
        case detected(DetectedProvider)
        case looking
    }

    private struct Row: Identifiable {
        let id: String
        let kind: RowKind
    }

    private var isLooking: Bool {
        model.activity == .looking || manager.isDetecting
    }

    private var isInteractionEnabled: Bool {
        model.activity == .idle || model.activity == .looking
    }

    private var rows: [Row] {
        var result: [Row] = []
        for provider in model.savedChoices {
            result.append(Row(id: "saved-\(provider.id)", kind: .saved(provider)))
        }
        for detected in model.detectedChoices {
            result.append(Row(id: "detected-\(detected.id)", kind: .detected(detected)))
        }
        if isLooking {
            result.append(Row(id: "looking", kind: .looking))
        }
        return result
    }

    private var hasUsableChoices: Bool {
        !model.savedChoices.isEmpty
            || model.detectedChoices.contains(where: { $0.isUsable })
            || !model.presetChoices.isEmpty
            || model.offersCustom
    }

    private var showsEmptyMessage: Bool {
        manager.listing != nil
            && !manager.canManage
            && !hasUsableChoices
            && !isLooking
    }

    private var showsLoadProblem: Bool {
        manager.problem != nil && !isLooking
    }

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 12)]
        }
        return [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Who should answer?")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if showsLoadProblem, let problem = manager.problem {
                loadProblemView(problem)
            }
            if !rows.isEmpty {
                CardGroup {
                    VStack(alignment: .leading, spacing: 0) {
                        SeparatedRows(rows) { item in
                            rowView(item)
                        }
                    }
                }
            }
            if purpose == .firstRun {
                presetGrid
            } else {
                presetCompactCard
            }
            if showsEmptyMessage {
                emptyMessageView
            }
        }
        .onChange(of: manager.problem) { _, newValue in
            if newValue != nil {
                problemFocused = true
            }
        }
    }

    private func loadProblemView(_ problem: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(problem)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($problemFocused)
            PillButton(
                title: "Try again",
                style: .secondary,
                isWorking: model.activity == .looking,
                isEnabled: model.activity == .idle,
                action: onStart
            )
        }
    }

    private var emptyMessageView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This server has no provider yet. Add one in the server's settings, then try again.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
            PillButton(
                title: "Try again",
                style: .secondary,
                isWorking: model.activity == .looking,
                isEnabled: model.activity == .idle,
                action: onStart
            )
        }
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        switch row.kind {
        case .saved(let provider):
            GuidedChoiceRow(
                preset: provider.preset,
                kind: provider.kind,
                title: provider.displayName,
                caption: savedCaption(provider),
                showsChevron: true,
                isDimmed: !isInteractionEnabled,
                action: {
                    onChoose(.saved(provider))
                }
            )
        case .detected(let detected):
            GuidedChoiceRow(
                preset: detected.preset,
                kind: detected.kind,
                title: detected.name,
                caption: detectedCaption(detected),
                showsChevron: detected.isUsable,
                isDimmed: !detected.isUsable || !isInteractionEnabled,
                action: detected.isUsable ? { onChoose(.detected(detected)) } : nil
            )
        case .looking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
                Text("Looking on your server")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private func savedCaption(_ provider: Provider) -> String? {
        if let model = provider.defaultModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model
        }
        if !provider.isManaged {
            return "Set on the server"
        }
        return nil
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

    @ViewBuilder
    private var presetGrid: some View {
        if !model.presetChoices.isEmpty || model.offersCustom {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(model.presetChoices) { preset in
                    presetTile(preset)
                }
                if model.offersCustom {
                    customTile
                }
            }
        }
    }

    private func presetTile(_ preset: ProviderPreset) -> some View {
        Button {
            onChoose(.preset(preset))
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ProviderMark(preset: preset.id, kind: preset.kind, size: 36)
                Spacer(minLength: 8)
                Text(preset.name)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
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
        .disabled(!isInteractionEnabled)
    }

    private var customTile: some View {
        Button {
            onChoose(.custom)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                PlusProviderMark(size: 36)
                Spacer(minLength: 8)
                Text("Custom")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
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
        .disabled(!isInteractionEnabled)
    }

    private struct CompactRow: Identifiable {
        let id: String
        let title: String
        let preset: String?
        let kind: String?
        let usesPlusMark: Bool
        let choice: ProviderSetupModel.Choice
    }

    private var compactRows: [CompactRow] {
        var result: [CompactRow] = []
        for preset in model.presetChoices {
            result.append(CompactRow(
                id: "preset-\(preset.id)",
                title: preset.name,
                preset: preset.id,
                kind: preset.kind,
                usesPlusMark: false,
                choice: .preset(preset)
            ))
        }
        if model.offersCustom {
            result.append(CompactRow(
                id: "custom",
                title: "Custom",
                preset: nil,
                kind: nil,
                usesPlusMark: true,
                choice: .custom
            ))
        }
        return result
    }

    private func compactRowView(_ item: CompactRow) -> some View {
        GuidedChoiceRow(
            preset: item.preset,
            kind: item.kind,
            usesPlusMark: item.usesPlusMark,
            title: item.title,
            caption: nil,
            showsChevron: true,
            isDimmed: !isInteractionEnabled,
            action: {
                onChoose(item.choice)
            }
        )
    }

    @ViewBuilder
    private var presetCompactCard: some View {
        if !compactRows.isEmpty {
            CardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    SeparatedRows(compactRows) { item in
                        compactRowView(item)
                    }
                }
            }
        }
    }
}

struct KeyStepView: View {
    let model: ProviderSetupModel
    let manager: ProvidersModel
    let onContinue: () -> Void

    @State private var advancedExpanded = false
    @AccessibilityFocusState private var problemFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isInteractionEnabled: Bool {
        model.activity == .idle
    }

    private var keyBinding: Binding<String> {
        Binding(
            get: { model.keyText },
            set: { model.keyText = $0 }
        )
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

    private var customKindBinding: Binding<String> {
        Binding(
            get: { model.customKind },
            set: { model.customKind = $0 }
        )
    }

    private var reasoningEffortBinding: Binding<ReasoningEffort?> {
        Binding(
            get: { model.reasoningEffort },
            set: { model.reasoningEffort = $0 }
        )
    }

    private var preset: ProviderPreset? {
        if case .preset(let preset) = model.choice {
            return preset
        }
        return nil
    }

    private var isCustom: Bool {
        if case .custom = model.choice {
            return true
        }
        return false
    }

    private var titleText: String? {
        if let preset {
            let trimmedName = model.nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName.isEmpty ? preset.name : trimmedName
            if preset.needsKey {
                return "Paste your \(name) key"
            }
            return "Connect \(name)"
        }
        if isCustom {
            return "Connect your own"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let titleText {
                Text(titleText)
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            if isCustom {
                customFields
            } else if let preset {
                presetFields(preset)
            }
            if manager.needsAdminToken {
                AdminTokenField(manager: manager, isEnabled: isInteractionEnabled)
            }
            if let problem = model.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused($problemFocused)
            }
        }
        .onChange(of: model.problem) { _, newValue in
            if newValue != nil {
                problemFocused = true
            }
        }
    }

    private var customFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(
                "Address",
                text: addressBinding,
                prompt: Text(SetupModel.addressExample)
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.code.font)
            .foregroundStyle(Palette.textPrimary.color)
            .guidedFieldBox()
            .urlFieldInput()
            .disabled(!isInteractionEnabled)

            apiKindPicker
            if model.effectiveKind == "openai-responses" {
                reasoningEffortPicker
            }

            keyFieldCard(prompt: "API key (optional)")
            Text("Kept on your server, not on this device.")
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
            .guidedFieldBox()
            .plainFieldInput()
            .disabled(!isInteractionEnabled)
        }
    }

    private var apiKindPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("API type")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            Picker("API type", selection: customKindBinding) {
                Text("Chat Completions").tag("chat-completions")
                Text("OpenAI Responses").tag("openai-responses")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.textPrimary.color)
            .disabled(!isInteractionEnabled)
        }
    }

    private var reasoningEffortPicker: some View {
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
            .disabled(!isInteractionEnabled)
        }
    }

    @ViewBuilder
    private func presetFields(_ preset: ProviderPreset) -> some View {
        if preset.needsKey {
            keyFieldCard(prompt: "API key")
            Text("Kept on your server, not on this device.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        } else {
            Text("Your server connects to it at this address.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
        if preset.kind == "openai-responses" {
            reasoningEffortPicker
        }
        advancedCard(preset)
    }

    private func keyFieldCard(prompt: String) -> some View {
        HStack(spacing: 8) {
            SecureField(
                "API key",
                text: keyBinding,
                prompt: Text(prompt)
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .plainFieldInput()
            .privacySensitive()
            .disabled(!isInteractionEnabled)
            .onSubmit(onContinue)
            if model.keyText.isEmpty {
                pasteButton
            } else {
                clearButton
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var pasteButton: some View {
        PasteButton(
            payloadType: String.self,
            onPaste: { strings in
                guard let first = strings.first else {
                    return
                }
                model.keyText = first.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        )
        .labelStyle(.titleOnly)
        .buttonBorderShape(.capsule)
        .tint(Palette.selection.color)
        .disabled(!isInteractionEnabled)
    }

    private var clearButton: some View {
        Button {
            model.keyText = ""
        } label: {
            capsuleLabel("Clear")
        }
        .buttonStyle(.plain)
        .disabled(!isInteractionEnabled)
    }

    private func capsuleLabel(_ text: String) -> some View {
        Text(text)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textPrimary.color)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Palette.selection.color, in: Capsule())
            .contentShape(Capsule())
    }

    private func advancedCard(_ preset: ProviderPreset) -> some View {
        let isOpen = advancedExpanded || !preset.needsKey
        return CardGroup {
            VStack(alignment: .leading, spacing: 0) {
                if let keyUrl = preset.keyUrl {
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
                }
                if preset.needsKey {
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
                                Text("Name and address are filled in")
                                    .font(TypeToken.secondary.font)
                                    .foregroundStyle(Palette.textSecondary.color)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.textHint.color)
                                .rotationEffect(.degrees(isOpen ? 90 : 0))
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if isOpen {
                    if preset.needsKey {
                        CardSeparator()
                    }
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
                        .guidedFieldBox(background: Palette.surface)
                        .plainFieldInput()
                        .disabled(!isInteractionEnabled)
                        Text("Address")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                        TextField(
                            "Address",
                            text: addressBinding,
                            prompt: Text(SetupModel.addressExample)
                                .foregroundStyle(Palette.textHint.color)
                        )
                        .font(TypeToken.code.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .guidedFieldBox(background: Palette.surface)
                        .urlFieldInput()
                        .disabled(!isInteractionEnabled)
                    }
                    .padding(.vertical, 10)
                }
            }
        }
    }
}

struct CheckingStepView: View {
    let model: ProviderSetupModel
    let manager: ProvidersModel
    let purpose: ProviderSetupModel.Purpose

    @AccessibilityFocusState private var problemFocused: Bool

    private var isChecking: Bool {
        model.activity == .checking
    }

    private var titleText: String {
        if isChecking {
            return "Checking"
        }
        if model.check != nil {
            return "Connected"
        }
        return "Not connected yet"
    }

    private var gaze: Gaze {
        if isChecking {
            return .scanning
        }
        if model.check != nil {
            return .connected
        }
        return .idle
    }

    private var providerName: String {
        switch model.choice {
        case .preset(let preset):
            let trimmed = model.nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? preset.name : trimmed
        case .custom:
            let trimmed = model.nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Your provider" : trimmed
        case .detected(let detected):
            return detected.name
        case .saved(let provider):
            return provider.displayName
        case .none:
            return "Your provider"
        }
    }

    private var keyWasSent: Bool {
        !model.keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var announcementText: String {
        if isChecking {
            return "Checking"
        }
        if let problem = model.problem {
            return problem
        }
        if model.check != nil {
            return "Connected"
        }
        return ""
    }

    var body: some View {
        VStack(alignment: .center, spacing: 16) {
            markView
            Text(titleText)
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let result = model.check {
                successLines(result)
            }
            if let problem = model.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused($problemFocused)
            }
            if manager.needsAdminToken {
                AdminTokenField(manager: manager, isEnabled: model.activity == .idle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: model.problem) { _, newValue in
            if newValue != nil {
                problemFocused = true
            }
        }
        .onAppear {
            if model.problem != nil {
                problemFocused = true
            }
            if !announcementText.isEmpty {
                AccessibilityNotification.Announcement(AttributedString(announcementText)).post()
            }
        }
        .onChange(of: announcementText) { _, newValue in
            if !newValue.isEmpty {
                AccessibilityNotification.Announcement(AttributedString(newValue)).post()
            }
        }
    }

    @ViewBuilder
    private var markView: some View {
        if purpose == .firstRun {
            TapsMark(gaze: gaze, width: 150)
                .frame(height: 220)
                .background {
                    SetupGlow(size: 300)
                }
        } else if isChecking {
            ProgressView()
                .controlSize(.regular)
                .tint(Palette.textPrimary.color)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    private func successLines(_ result: ProviderCheckResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            successLine("\(providerName) reached")
            if result.keyVerified && keyWasSent {
                successLine("Key accepted")
            }
            if !model.models.isEmpty {
                successLine(
                    model.models.count == 1
                        ? "1 model found"
                        : "\(model.models.count) models found"
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func successLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.textPrimary.color)
            Text(text)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ModelStepView: View {
    let model: ProviderSetupModel
    let manager: ProvidersModel

    @AccessibilityFocusState private var problemFocused: Bool

    private var isBusy: Bool {
        model.activity == .trying || model.activity == .saving
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { model.searchText },
            set: { model.searchText = $0 }
        )
    }

    private var modelTextBinding: Binding<String> {
        Binding(
            get: { model.modelText },
            set: { value in
                if !model.typesModel {
                    model.typesModel = true
                }
                model.modelText = value
            }
        )
    }

    private var visibleModels: [ProviderModelInfo] {
        model.filteredModels
    }

    private var showsSearch: Bool {
        model.models.count > 8
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose a model")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if model.models.isEmpty {
                emptyModelCard
            } else {
                if showsSearch {
                    searchField
                }
                modelsCard
            }
            if manager.needsAdminToken {
                AdminTokenField(manager: manager, isEnabled: !isBusy)
            }
            if let problem = model.problem {
                Text(problem)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused($problemFocused)
            }
        }
        .onChange(of: model.problem) { _, newValue in
            if newValue != nil {
                problemFocused = true
            }
        }
    }

    private var emptyModelCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 8) {
                TextField(
                    "Model ID",
                    text: modelTextBinding,
                    prompt: Text("Model ID")
                        .foregroundStyle(Palette.textHint.color)
                )
                .font(TypeToken.code.font)
                .foregroundStyle(Palette.textPrimary.color)
                .guidedFieldBox(background: Palette.surface)
                .plainFieldInput()
                .disabled(isBusy)
                Text("This provider lists no models. Enter the model ID it uses.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Search models",
                text: searchBinding,
                prompt: Text("Search models")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .plainFieldInput()
            .disabled(isBusy)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var modelsCard: some View {
        let items = visibleModels
        return CardGroup {
            LazyVStack(alignment: .leading, spacing: 0) {
                SeparatedRows(items) { item in
                    modelRow(item)
                }
                if !items.isEmpty {
                    CardSeparator()
                }
                enterModelRow
                if model.typesModel {
                    CardSeparator()
                    TextField(
                        "Model ID",
                        text: modelTextBinding,
                        prompt: Text("Model ID")
                            .foregroundStyle(Palette.textHint.color)
                    )
                    .font(TypeToken.code.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .guidedFieldBox(background: Palette.surface)
                    .plainFieldInput()
                    .disabled(isBusy)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func modelRow(_ info: ProviderModelInfo) -> some View {
        let isSelected = !model.typesModel && model.selectedModel == info.id
        return Button {
            model.typesModel = false
            model.selectedModel = info.id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(
                        (isSelected ? Palette.textPrimary : Palette.textSecondary).color
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.leading)
                    if info.name != info.id {
                        Text(info.id)
                            .font(TypeToken.code.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var enterModelRow: some View {
        Button {
            model.typesModel = true
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.typesModel ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(
                        (model.typesModel ? Palette.textPrimary : Palette.textSecondary).color
                    )
                Text("Enter a model ID")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityAddTraits(model.typesModel ? .isSelected : [])
    }
}
