import Foundation
import SwiftUI
import TapsCore

struct MemoryOptionsView: View {
    let app: AppModel
    let session: SessionModel
    let isWide: Bool
    let onBack: (() -> Void)?
    let onOpenArchive: () -> Void

    @State private var exportProblem: String?

    private var model: MemoryModel {
        session.memory
    }

    private var horizontalMargin: CGFloat {
        isWide ? 24 : Metrics.textMargin
    }

    private var learningBinding: Binding<Bool> {
        Binding(
            get: { model.isLearningOn },
            set: { newValue in
                Task { @MainActor in
                    await model.setLearningEnabled(newValue)
                }
            }
        )
    }

    private var sensitiveBinding: Binding<Bool> {
        Binding(
            get: { model.allowSensitive },
            set: { newValue in
                Task { @MainActor in
                    await model.setAllowSensitive(newValue)
                }
            }
        )
    }

    private var providerBinding: Binding<String> {
        Binding(
            get: { model.settings?.memoryProvider ?? "" },
            set: { newValue in
                guard !newValue.isEmpty,
                      let provider = pickerProviders.first(where: { $0.id == newValue }) else {
                    Task { @MainActor in
                        await model.setLearningModel(provider: nil, model: nil)
                    }
                    return
                }
                let fallback = session.assistant.bot.model
                let chosenModel = provider.defaultModel
                    ?? (fallback.isEmpty ? provider.id : fallback)
                Task { @MainActor in
                    await model.setLearningModel(provider: provider.id, model: chosenModel)
                }
            }
        )
    }

    private var pickerProviders: [Provider] {
        let listed = (app.providerManager?.listing?.providers ?? [])
            .filter { $0.available != false }
        var providers = listed
        if let current = model.settings?.memoryProvider,
           !current.isEmpty,
           !providers.contains(where: { $0.id == current }) {
            providers.append(Provider(id: current, name: current, available: true))
        }
        return providers
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isWide {
                phoneHeader
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if isWide {
                        Text("Learning and options")
                            .font(TypeToken.sectionTitle.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                    }
                    learningSection
                    topicsCard
                    archiveAndExportCard
                    if let exportProblem {
                        Text(exportProblem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.attention.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, horizontalMargin)
                .padding(.top, isWide ? 16 : 8)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .task {
            await app.providerManager?.load()
        }
    }

    private var phoneHeader: some View {
        HStack(spacing: 10) {
            if let onBack {
                RoundButton(
                    systemName: "chevron.left",
                    label: "Back",
                    fill: Palette.surfaceRaised.color,
                    action: onBack
                )
            }
            Text("Options")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalMargin)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var learningSection: some View {
        if isWide {
            CardGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: learningBinding) {
                        Text("Learn from chats")
                            .font(TypeToken.body.font)
                    }
                    .toggleStyle(TapsToggleStyle())
                    .disabled(model.isSavingSettings)
                    Text("Messages you send while learning is off are not used later.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let problem = model.settingsProblem {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.attention.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Messages you send while learning is off are not used later.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = model.settingsProblem {
                    Text(problem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.attention.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var topicsCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: sensitiveBinding) {
                    Text("Sensitive topics")
                        .font(TypeToken.body.font)
                }
                .toggleStyle(TapsToggleStyle())
                .disabled(model.isSavingSettings)
                Text("Also learn about health, religion, politics, sexuality, gender, ethnicity, immigration status and criminal history.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                CardSeparator()
                    .padding(.vertical, 4)
                HStack(spacing: 12) {
                    Text("Learn with")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Spacer(minLength: 8)
                    Picker("Learn with", selection: providerBinding) {
                        Text("Same as Taps").tag("")
                        ForEach(pickerProviders) { provider in
                            Text(provider.displayName).tag(provider.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(Palette.textPrimary.color)
                    .disabled(model.isSavingSettings)
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var archiveAndExportCard: some View {
        CardGroup {
            VStack(spacing: 0) {
                Button(action: onOpenArchive) {
                    HStack(spacing: 12) {
                        Text("Archive")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Spacer(minLength: 0)
                        if model.hasLoadedArchive {
                            Text("\(model.archived.count)")
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.textSecondary.color)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.textHint.color)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                CardSeparator()
                Button(action: exportMemories) {
                    HStack(spacing: 12) {
                        Text("Export memories")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Spacer(minLength: 0)
                        if model.isExporting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Palette.textSecondary.color)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(Palette.textHint.color)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isExporting)
            }
        }
    }

    private func exportMemories() {
        exportProblem = nil
        Task { @MainActor in
            guard let file = await model.exportFile() else {
                return
            }
            do {
                try await ExportPresenter.exportFile(file)
            } catch is CancellationError {
                return
            } catch {
                exportProblem = error.localizedDescription
            }
        }
    }
}
