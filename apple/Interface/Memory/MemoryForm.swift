import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct MemoryForm: View {
    let memoryId: String?
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var ready = false
    @State private var loadFailed = false
    @State private var loadMessage = "That memory no longer exists."
    @State private var loadAttempt = 0
    @State private var titleSelection = NSRange(location: 0, length: 0)
    @State private var bodySelection = NSRange(location: 0, length: 0)
    @State private var titleFocused = false
    @State private var bodyFocused = false
    @State private var titleHeight: CGFloat = 24
    @State private var bodyHeight: CGFloat = 120
    @State private var localProblem: String?
    @State private var didSave = false

    private struct LoadKey: Hashable {
        let memoryId: String?
        let attempt: Int
    }

    @MainActor
    private var memory: any MemoryOperations {
        workspace.memory
    }

    private var registrationID: String {
        "memory-form-\(memoryId ?? "new")"
    }

    private var isNew: Bool {
        memoryId == nil
    }

    private var formTitle: String {
        isNew ? "New memory" : "Edit memory"
    }

    private var formName: String {
        let resolved = memory.activeForm?.resolvedTitle ?? ""
        return resolved.isEmpty ? "memory" : resolved
    }

    private var canSave: Bool {
        guard let draft = memory.activeForm else {
            return false
        }
        if memory.isWorking {
            return false
        }
        if draft.isEditing {
            return draft.hasChanges
        }
        return true
    }

    var body: some View {
        ScreenFrame(
            title: formTitle,
            surface: placeNavigation.surface,
            leading: AnyView(
                TextAction(title: "Cancel") {
                    cancel()
                }
            ),
            trailing: AnyView(
                HeaderSave(isEnabled: canSave, isBusy: memory.isWorking) {
                    Task {
                        if await save() {
                            placeNavigation.finish()
                        }
                    }
                }
            )
        ) {
            content
        }
        .task(id: LoadKey(memoryId: memoryId, attempt: loadAttempt)) {
            await prepare()
        }
        .onDisappear {
            workspace.dirtyForms.unregister(id: registrationID)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !ready {
            if loadFailed {
                StateNote(
                    kind: .error(message: loadMessage),
                    retry: {
                        loadFailed = false
                        loadAttempt += 1
                    }
                )
            } else {
                VStack {
                    DelayedWorkRing()
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 80)
            }
        } else if let draft = memory.activeForm {
            formContent(draft)
        } else if didSave {
            Color.clear
        } else {
            StateNote(
                kind: .error(
                    message: localProblem
                        ?? memory.inlineProblem
                        ?? "That memory is no longer here."
                ),
                retry: {
                    loadFailed = false
                    ready = false
                    loadAttempt += 1
                }
            )
        }
    }

    private func formContent(_ draft: MemoryDraft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                if let problem = localProblem ?? memory.formProblem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                }
                SettingsGroup {
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        fieldColumn(title: "Title") {
                            ZStack(alignment: .topLeading) {
                                if draft.title.isEmpty {
                                    Text("Title")
                                        .font(TypeStyle.body)
                                        .foregroundStyle(style.quiet.color)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                                NativeTextEditor(
                                    text: titleBinding,
                                    selection: $titleSelection,
                                    isFocused: $titleFocused,
                                    measuredHeight: $titleHeight,
                                    maxHeight: 120,
                                    accessibilityLabel: "Title"
                                )
                                .frame(height: min(max(24, titleHeight), 120))
                                .appFieldFocusRing(isFocused: titleFocused, shape: .field)
                            }
                        }
                    }
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        fieldColumn(title: "Memory") {
                            ZStack(alignment: .topLeading) {
                                if draft.body.isEmpty {
                                    Text("What should Taps remember?")
                                        .font(TypeStyle.body)
                                        .foregroundStyle(style.quiet.color)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                                NativeTextEditor(
                                    text: bodyBinding,
                                    selection: $bodySelection,
                                    isFocused: $bodyFocused,
                                    measuredHeight: $bodyHeight,
                                    maxHeight: 360,
                                    accessibilityLabel: "Memory"
                                )
                                .frame(height: min(max(120, bodyHeight), 360))
                                .appFieldFocusRing(isFocused: bodyFocused, shape: .field)
                            }
                        }
                    }
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        groupMenu(draft)
                    }
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Path")
                                .font(TypeStyle.second)
                                .foregroundStyle(style.quiet.color)
                            Text(draft.resolvedPath)
                                .font(TypeStyle.code)
                                .foregroundStyle(style.ink.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, Spacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                    SettingsRow(showsDivider: draft.hasEndDate, dividerLeading: Spacing.md) {
                        Toggle(isOn: hasEndDateBinding) {
                            Text("Has an end date")
                        }
                        .toggleStyle(GroupToggleStyle(style: style))
                        .disabled(memory.isWorking)
                        .padding(.vertical, Spacing.xs)
                    }
                    if draft.hasEndDate {
                        SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                            VStack(alignment: .leading, spacing: Spacing.xs) {
                                DatePicker(
                                    "End date",
                                    selection: endDateBinding,
                                    displayedComponents: .date
                                )
                                .font(TypeStyle.body)
                                .foregroundStyle(style.ink.color)
                                .environment(\.timeZone, MemoryExpiry.utcTimeZone)
                                .environment(\.calendar, MemoryExpiry.utcCalendar)
                                Text(MemoryExpiry.formatUntil(draft.endDate))
                                    .font(TypeStyle.second)
                                    .foregroundStyle(style.quiet.color)
                            }
                            .padding(.vertical, Spacing.xs)
                        }
                    }
                }
                Text("End dates use UTC.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
            }
            .padding(.horizontal, GeometryTokens.containerEdge)
            .padding(.top, Spacing.md)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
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

    private func groupMenu(_ draft: MemoryDraft) -> some View {
        Menu {
            ForEach(DemoMemoryGroup.editableCases) { group in
                Button(group.title) {
                    updateDraft { value in
                        value.group = group
                    }
                }
            }
        } label: {
            RowLabel(
                title: "Group",
                second: draft.group.title,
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
        .disabled(memory.isWorking)
        .accessibilityLabel("Group, \(draft.group.title)")
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { memory.activeForm?.title ?? "" },
            set: { newValue in
                localProblem = nil
                updateDraft { draft in
                    draft.title = newValue
                }
            }
        )
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { memory.activeForm?.body ?? "" },
            set: { newValue in
                localProblem = nil
                updateDraft { draft in
                    draft.body = newValue
                }
            }
        )
    }

    private var hasEndDateBinding: Binding<Bool> {
        Binding(
            get: { memory.activeForm?.hasEndDate ?? false },
            set: { newValue in
                localProblem = nil
                updateDraft { draft in
                    draft.hasEndDate = newValue
                }
            }
        )
    }

    private var endDateBinding: Binding<Date> {
        Binding(
            get: { memory.activeForm?.endDate ?? Date() },
            set: { newValue in
                localProblem = nil
                updateDraft { draft in
                    draft.endDate = newValue
                }
            }
        )
    }

    private func updateDraft(_ change: (inout MemoryDraft) -> Void) {
        guard var draft = memory.activeForm else {
            return
        }
        change(&draft)
        memory.activeForm = draft
        workspace.dirtyForms.refresh()
    }

    @MainActor
    private func prepare() async {
        ready = false
        loadFailed = false
        localProblem = nil
        didSave = false
        if let memoryId {
            if memory.memory(id: memoryId) == nil {
                _ = await memory.loadMemory(id: memoryId)
            }
            guard !Task.isCancelled else {
                return
            }
            if let item = memory.memory(id: memoryId), item.status == .active {
                memory.beginEdit(item)
                ready = true
                registerDirtyForm()
            } else {
                loadFailed = true
                if memory.needsSampleAccess {
                    loadMessage = "\(DemoMemoryLoadProblem.locked.title). \(DemoMemoryLoadProblem.locked.advice)"
                } else if memory.loadProblem == .serverNeedsUpdate {
                    loadMessage = "\(DemoMemoryLoadProblem.serverNeedsUpdate.title) \(DemoMemoryLoadProblem.serverNeedsUpdate.advice)"
                } else if let problem = memory.detailProblem {
                    loadMessage = ConnectionCopy.message(text: problem)
                } else if let problem = memory.loadProblem,
                          case .connection(let connection) = problem {
                    loadMessage = ConnectionCopy.message(connection)
                } else {
                    loadMessage = "That memory no longer exists."
                }
            }
        } else {
            if memory.activeForm == nil || memory.activeForm?.isEditing == true {
                memory.beginNewMemory()
            }
            titleSelection = NSRange(location: 0, length: 0)
            bodySelection = NSRange(location: 0, length: 0)
            ready = true
            registerDirtyForm()
        }
    }

    private func registerDirtyForm() {
        workspace.dirtyForms.register(
            DirtyFormRegistration(
                id: registrationID,
                name: formName,
                scope: placeNavigation.leaveScope,
                isDirty: {
                    workspace.memory.hasUnsavedChanges
                },
                canSave: {
                    canSave
                },
                save: {
                    await save()
                },
                discard: {
                    discard()
                },
                finish: {
                    placeNavigation.finish()
                }
            )
        )
        workspace.dirtyForms.refresh()
    }

    private func cancel() {
        workspace.leave(placeNavigation.leaveScope) {
            placeNavigation.finish()
        }
    }

    private func discard() {
        memory.discardForm()
        localProblem = nil
        workspace.dirtyForms.refresh()
    }

    @MainActor
    private func save() async -> Bool {
        guard memory.activeForm != nil else {
            return false
        }
        localProblem = nil
        let saved = await memory.saveForm()
        workspace.dirtyForms.refresh()
        if saved != nil {
            didSave = true
            return true
        }
        if memory.activeForm == nil {
            localProblem = memory.inlineProblem
                ?? memory.formProblem
                ?? "This memory changed. The list is up to date again."
        } else if memory.formProblem == nil {
            localProblem = "The memory couldn't be saved. Try again."
        }
        return false
    }
}
