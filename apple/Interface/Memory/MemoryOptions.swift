import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct MemoryOptions: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var didLoad = false
    @State private var pendingDelete: MemoryItem?
    @State private var localProblem: String?
    @State private var isExporting = false

    private struct ModelChoice: Identifiable {
        let id: String
        let title: String
        let provider: String
        let model: String
    }

    @MainActor
    private var memory: any MemoryOperations {
        workspace.memory
    }

    var body: some View {
        ScreenFrame(
            title: "Memory options",
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl)
        ) {
            content
        }
        .task(id: "memory-options-load") {
            await loadAll()
        }
        .deleteConfirmation(
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { newValue in
                    if !newValue {
                        pendingDelete = nil
                    }
                }
            ),
            name: pendingDelete?.title ?? "memory",
            whatIsLost: "This memory is deleted."
        ) {
            deletePending()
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

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let problem = memory.loadProblem {
                    if ConnectionCopy.isUnreachable(problem) {
                        StateNote(kind: .offline, retry: {
                            Task { @MainActor in
                                await memory.load()
                            }
                        })
                    } else if case .connection = problem {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: nil
                            ),
                            retry: {
                                Task { @MainActor in
                                    await memory.load()
                                }
                            }
                        )
                    }
                }
                if let problem = localProblem
                    ?? memory.inlineProblem
                    ?? memory.settingsProblem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                        .padding(.bottom, Spacing.sm)
                }
                learningSection
                archiveSection
                exportSection
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.md)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    @ViewBuilder
    private var learningSection: some View {
        GroupLabel(title: "Learning")
        if memory.settings == nil && !didLoad {
            HStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.lg)
        } else if memory.settings == nil {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(settingsFailureText)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(settingsFailureText)")
                TextAction(title: "Try again") {
                    Task { @MainActor in
                        await memory.loadSettings()
                    }
                }
            }
            .padding(.vertical, Spacing.xs)
        } else {
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    Toggle(isOn: learningBinding) {
                        Text(MemoryCopy.learningOn)
                    }
                    .toggleStyle(GroupToggleStyle(style: style))
                    .disabled(memory.isSavingSettings)
                    .padding(.vertical, Spacing.xs)
                }
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    Toggle(isOn: sensitiveBinding) {
                        Text("Include sensitive details")
                    }
                    .toggleStyle(GroupToggleStyle(style: style))
                    .disabled(memory.isSavingSettings)
                    .padding(.vertical, Spacing.xs)
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    modelMenu
                }
            }
            Text(MemoryCopy.learningExplanation)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Spacing.xs)
        }
    }

    private var settingsFailureText: String {
        if let problem = memory.loadProblem {
            if case .connection(let connection) = problem {
                return ConnectionCopy.message(connection)
            }
            return "\(problem.title). \(problem.advice)"
        }
        return "Memory options couldn't be loaded. Try again."
    }

    private var learningBinding: Binding<Bool> {
        Binding(
            get: { memory.isLearningOn },
            set: { enabled in
                Task { @MainActor in
                    await memory.setLearningEnabled(enabled)
                }
            }
        )
    }

    private var sensitiveBinding: Binding<Bool> {
        Binding(
            get: { memory.allowSensitive },
            set: { allowed in
                Task { @MainActor in
                    await memory.setAllowSensitive(allowed)
                }
            }
        )
    }

    private var currentModelSummary: String {
        guard let settings = memory.settings,
              let model = settings.memoryModel,
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Server default"
        }
        guard let providerId = settings.memoryProvider,
              !providerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return model
        }
        let providerName = workspace.settings.availableProviders
            .first(where: { $0.id == providerId })?
            .displayName ?? providerId
        return "\(providerName) · \(model)"
    }

    private var modelChoices: [ModelChoice] {
        var choices: [ModelChoice] = []
        var seen: Set<String> = []
        let settings = workspace.settings
        let models = settings.availableModels.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        for provider in settings.availableProviders {
            let providerModels: [String]
            if let defaultModel = provider.defaultModel,
               !defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var values = models
                if !values.contains(defaultModel) {
                    values.insert(defaultModel, at: 0)
                }
                providerModels = values
            } else {
                providerModels = models
            }
            for model in providerModels {
                let choiceID = "\(provider.id)|\(model)"
                guard seen.insert(choiceID).inserted else {
                    continue
                }
                choices.append(
                    ModelChoice(
                        id: choiceID,
                        title: "\(provider.displayName) · \(model)",
                        provider: provider.id,
                        model: model
                    )
                )
            }
        }
        if choices.isEmpty {
            for model in models {
                guard seen.insert(model).inserted else {
                    continue
                }
                choices.append(
                    ModelChoice(
                        id: model,
                        title: model,
                        provider: "",
                        model: model
                    )
                )
            }
        }
        return choices
    }

    private var modelMenu: some View {
        Menu {
            Button("Server default") {
                setModel(provider: nil, model: nil)
            }
            ForEach(modelChoices) { choice in
                Button(choice.title) {
                    setModel(
                        provider: choice.provider.isEmpty ? nil : choice.provider,
                        model: choice.model
                    )
                }
            }
        } label: {
            RowLabel(
                title: "Model",
                second: currentModelSummary,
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
        .disabled(memory.isSavingSettings)
    }

    private func setModel(provider: String?, model: String?) {
        localProblem = nil
        Task { @MainActor in
            await memory.setLearningModel(provider: provider, model: model)
        }
    }

    @ViewBuilder
    private var archiveSection: some View {
        GroupLabel(title: "Archive")
        if memory.isLoadingArchive && !memory.hasLoadedArchive {
            HStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.lg)
        } else if memory.archived.isEmpty {
            if let problem = memory.archiveProblem {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                    TextAction(title: "Try again") {
                        Task { @MainActor in
                            await memory.loadArchive()
                        }
                    }
                }
                .padding(.vertical, Spacing.xs)
            } else {
                Text("No archived memories.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .padding(.vertical, Spacing.xs)
            }
        } else {
            if let problem = memory.archiveProblem {
                Text(ConnectionCopy.message(text: problem))
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                    .padding(.bottom, Spacing.xs)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(memory.archived.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        RowSeparator(leading: 0)
                    }
                    archivedRow(item)
                }
            }
        }
    }

    private func archivedRow(_ item: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(item.title)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(archiveSubtitle(item))
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    archivedRestore(item)
                    archivedDelete(item)
                }
            } else {
                HStack(spacing: Spacing.sm) {
                    archivedRestore(item)
                    archivedDelete(item)
                }
            }
        }
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func archivedRestore(_ item: MemoryItem) -> some View {
        TextAction(
            title: "Restore",
            isEnabled: !memory.isWorking
        ) {
            restoreItem(item)
        }
    }

    private func archivedDelete(_ item: MemoryItem) -> some View {
        TextAction(
            title: "Delete",
            role: .destructive,
            isEnabled: !memory.isWorking
        ) {
            localProblem = nil
            pendingDelete = item
        }
    }

    private func archiveSubtitle(_ item: MemoryItem) -> String {
        let reason = item.archiveReason?.displayLabel ?? "Archived"
        if let date = item.archivedAt {
            return "\(reason) · \(MemoryExpiry.formatDisplay(date))"
        }
        return reason
    }

    private func restoreItem(_ item: MemoryItem) {
        guard !memory.isWorking else {
            return
        }
        localProblem = nil
        Task { @MainActor in
            let restored = await memory.restore(id: item.id)
            if !restored {
                localProblem = memory.inlineProblem
                    ?? "The memory couldn't be restored. Try again."
            }
        }
    }

    private func deletePending() {
        guard let item = pendingDelete else {
            return
        }
        pendingDelete = nil
        localProblem = nil
        Task { @MainActor in
            let deleted = await memory.delete(id: item.id)
            if !deleted {
                localProblem = memory.inlineProblem
                    ?? "The memory couldn't be deleted. Try again."
            }
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            GroupLabel(title: "Export")
            CommitAction(
                title: "Export memories",
                role: .secondary,
                isEnabled: !isExporting && !memory.isWorking,
                isBusy: isExporting,
                expands: false
            ) {
                exportMemories()
            }
        }
    }

    private func exportMemories() {
        guard !isExporting else {
            return
        }
        localProblem = nil
        isExporting = true
        Task { @MainActor in
            let file = await memory.exportFile()
            isExporting = false
            if let file {
                let text = String(decoding: file.data, as: UTF8.self)
                placeNavigation.push(
                    .localPreview(
                        .sharedText(title: file.filename, text: text)
                    )
                )
            } else {
                localProblem = memory.settingsProblem
                    ?? "The memories couldn't be exported. Try again."
            }
        }
    }

    @MainActor
    private func loadAll() async {
        if memory.settings == nil {
            await memory.loadSettings()
        }
        if !memory.hasLoadedArchive {
            await memory.loadArchive()
        }
        if workspace.settings.availableModels.isEmpty {
            await workspace.settings.load()
        }
        didLoad = true
    }
}
