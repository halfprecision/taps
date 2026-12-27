import Foundation
import SwiftUI
import TapsCore

struct MemoryFormView: View {
    let app: AppModel
    let session: SessionModel
    let isMac: Bool

    @State private var showsUnsavedAlert = false

    private var model: MemoryModel {
        session.memory
    }

    private var horizontalMargin: CGFloat {
        isMac ? 24 : Metrics.textMargin
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { model.activeForm?.body ?? "" },
            set: { model.activeForm?.body = $0 }
        )
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { model.activeForm?.title ?? "" },
            set: { model.activeForm?.title = $0 }
        )
    }

    private var groupBinding: Binding<MemoryGroup> {
        Binding(
            get: { model.activeForm?.group ?? .profile },
            set: { model.activeForm?.group = $0 }
        )
    }

    private var hasEndDateBinding: Binding<Bool> {
        Binding(
            get: { model.activeForm?.hasEndDate ?? false },
            set: { model.activeForm?.hasEndDate = $0 }
        )
    }

    private var endDateBinding: Binding<Date> {
        Binding(
            get: { model.activeForm?.endDate ?? Date() },
            set: { model.activeForm?.endDate = $0 }
        )
    }

    private var groupOptions: [MemoryGroup] {
        var options = MemoryGroup.editableCases
        if let current = model.activeForm?.group, !options.contains(current) {
            options.append(current)
        }
        return options
    }

    private var canSave: Bool {
        (model.activeForm?.canSave ?? false) && !model.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    memoryField
                    nameField
                    optionsCard
                    if let problem = model.formProblem {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.attention.color)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Do not save passwords, keys or card numbers here.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, horizontalMargin)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .alert("Save your changes?", isPresented: $showsUnsavedAlert) {
            Button("Save") {
                showsUnsavedAlert = false
                save()
            }
            Button("Discard", role: .destructive) {
                showsUnsavedAlert = false
                model.discardForm()
            }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("You changed this memory and have not saved it.")
        }
        .onKeyPress(.escape) {
            attemptCancel()
            return .handled
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            RoundButton(
                systemName: "xmark",
                label: "Cancel",
                fill: Palette.surfaceRaised.color,
                action: attemptCancel
            )
            Spacer(minLength: 4)
            Text(model.activeForm?.isEditing == true ? "Edit memory" : "New memory")
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.textPrimary.color)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(action: save) {
                Text("Save")
                    .font(TypeToken.secondary.font.weight(.semibold))
                    .foregroundStyle(Palette.primaryText.color)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .background(Palette.primaryFill.color, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.35)
            .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, horizontalMargin)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var memoryField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Memory")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            TextField(
                "What should Taps remember?",
                text: bodyBinding,
                prompt: Text("What should Taps remember?").foregroundStyle(Palette.textHint.color),
                axis: .vertical
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .lineLimit(5...14)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .accessibilityLabel("Memory")
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            TextField(
                "Name",
                text: titleBinding,
                prompt: Text("Optional").foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .accessibilityLabel("Name")
        }
    }

    private var optionsCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text("Group")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Spacer(minLength: 8)
                    Picker("Group", selection: groupBinding) {
                        ForEach(groupOptions) { group in
                            Text(group.title).tag(group)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(Palette.textPrimary.color)
                }
                .frame(minHeight: 44)
                CardSeparator()
                Toggle(isOn: hasEndDateBinding) {
                    Text("Keep until")
                        .font(TypeToken.body.font)
                }
                .toggleStyle(TapsToggleStyle())
                if hasEndDateBinding.wrappedValue {
                    DatePicker(
                        "End date",
                        selection: endDateBinding,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.calendar, MemoryExpiresAt.utcCalendar)
                    .environment(\.timeZone, MemoryExpiresAt.utcTimeZone)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)
                } else {
                    Text("No end date")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
                        .padding(.bottom, 6)
                }
            }
        }
    }

    private func attemptCancel() {
        if model.activeForm?.hasChanges == true {
            showsUnsavedAlert = true
        } else {
            model.discardForm()
        }
    }

    private func save() {
        guard canSave else {
            return
        }
        Task { @MainActor in
            _ = await model.saveForm()
        }
    }
}
