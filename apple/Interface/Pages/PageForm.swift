import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct PageForm: View {
    let pageId: String?
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var ready = false
    @State private var loadFailed = false
    @State private var loadMessage = "That page no longer exists."
    @State private var loadAttempt = 0
    @State private var newTitle = ""
    @State private var newContent = ""
    @State private var titleSelection = NSRange(location: 0, length: 0)
    @State private var contentSelection = NSRange(location: 0, length: 0)
    @State private var titleFocused = false
    @State private var contentFocused = false
    @State private var titleHeight: CGFloat = 24
    @State private var newProblem: String?
    @State private var isCreating = false
    @State private var didSave = false
    @State private var undoStack: [TextSnapshot] = []

    private struct LoadKey: Hashable {
        let pageId: String?
        let attempt: Int
    }

    private struct TextSnapshot {
        let text: String
        let selection: NSRange
    }

    private var registrationID: String {
        "page-form-\(pageId ?? "new")"
    }

    private var editor: PageEditor {
        workspace.session.pageEditor
    }

    private var library: PagesModel {
        workspace.session.pageLibrary
    }

    private var isNew: Bool {
        pageId == nil
    }

    private var formTitle: String {
        isNew ? "New page" : "Edit page"
    }

    private var formName: String {
        if isNew {
            let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "page" : trimmed
        }
        let sessionTitle = editor.session?.baseTitle ?? ""
        return sessionTitle.isEmpty ? "page" : sessionTitle
    }

    private var busy: Bool {
        if isNew {
            return isCreating
        }
        return editor.isSaving
    }

    private var hasChanges: Bool {
        if didSave {
            return false
        }
        if isNew {
            return !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !newContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return editor.isEditing && editor.hasChanges
    }

    private var canSave: Bool {
        if busy {
            return false
        }
        if isNew {
            return true
        }
        return editor.isEditing && editor.hasChanges && editor.conflict == nil
    }

    private var currentProblem: String? {
        if isNew {
            return newProblem
        }
        return editor.problem ?? library.actionProblem
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { isNew ? newTitle : editor.title },
            set: { newValue in
                if isNew {
                    newTitle = newValue
                    newProblem = nil
                } else {
                    editor.title = newValue
                    editor.clearProblem()
                }
                workspace.dirtyForms.refresh()
            }
        )
    }

    private var contentBinding: Binding<String> {
        Binding(
            get: { isNew ? newContent : editor.content },
            set: { newValue in
                let previous = isNew ? newContent : editor.content
                if previous != newValue {
                    undoStack.append(
                        TextSnapshot(text: previous, selection: contentSelection)
                    )
                    if undoStack.count > 200 {
                        undoStack.removeFirst(undoStack.count - 200)
                    }
                }
                if isNew {
                    newContent = newValue
                    newProblem = nil
                } else {
                    editor.content = newValue
                    editor.clearProblem()
                }
                workspace.dirtyForms.refresh()
            }
        )
    }

    var body: some View {
        ScreenFrame(
            title: formTitle,
            surface: .plane,
            leading: AnyView(
                TextAction(title: "Cancel") {
                    cancel()
                }
            ),
            trailing: AnyView(
                HeaderSave(isEnabled: canSave, isBusy: busy) {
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
        .task(id: LoadKey(pageId: pageId, attempt: loadAttempt)) {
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
        } else if !isNew, let conflict = editor.conflict {
            conflictView(conflict)
        } else {
            editorView
        }
    }

    private var editorView: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            if let problem = currentProblem, !problem.isEmpty {
                Text(problem)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(problem)")
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .padding(.top, Spacing.xs)
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Title")
                    .font(TypeStyle.label)
                    .foregroundStyle(style.quiet.color)
                NativeTextEditor(
                    text: titleBinding,
                    selection: $titleSelection,
                    isFocused: $titleFocused,
                    measuredHeight: $titleHeight,
                    maxHeight: 120,
                    accessibilityLabel: "Page title"
                )
                .frame(height: min(max(24, titleHeight), 120))
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.sm)
                .background(style.group.color, in: TokenShape(spec: .field()))
                .overlay {
                    TokenShape(spec: .field())
                        .stroke(style.line.color, lineWidth: style.hairlineWidth)
                }
                .appFieldFocusRing(isFocused: titleFocused, shape: .field)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.md)

            if isNew || editor.canEditContent {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Content")
                        .font(TypeStyle.label)
                        .foregroundStyle(style.quiet.color)
                        .padding(.horizontal, GeometryTokens.textEdge)
                    NativeTextEditor(
                        text: contentBinding,
                        selection: $contentSelection,
                        isFocused: $contentFocused,
                        accessibilityLabel: "Page content",
                        onCommand: { command in
                            handleCommand(command)
                        }
                    )
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(style.group.color, in: TokenShape(spec: .field()))
                    .overlay {
                        TokenShape(spec: .field())
                            .stroke(style.line.color, lineWidth: style.hairlineWidth)
                    }
                    .appFieldFocusRing(isFocused: contentFocused, shape: .field)
                    .padding(.horizontal, GeometryTokens.textEdge)
                    formattingBar
                        .padding(.horizontal, GeometryTokens.containerEdge)
                        .padding(.bottom, Spacing.xs)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(verbatim: editor.content)
                        .font(TypeStyle.reading)
                        .foregroundStyle(style.ink.color)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, GeometryTokens.textEdge)
                }
                Text("Only the title can be changed here.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .padding(.bottom, Spacing.md)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var formattingBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                formatButton("Heading", command: .heading)
                formatButton("Bold", command: .bold)
                formatButton("Italic", command: .italic)
                formatButton("List", command: .list)
                formatButton("Checklist", command: .checklist)
                formatButton("Link", command: .link)
                formatButton("Undo", command: .undo)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xxs)
        }
        .frame(minHeight: GeometryTokens.bottomFieldHeight)
        .background(style.group.color, in: TokenShape(spec: .field()))
        .overlay {
            TokenShape(spec: .field())
                .stroke(style.line.color, lineWidth: style.hairlineWidth)
        }
    }

    private func formatButton(
        _ title: String,
        command: NativeEditorCommand
    ) -> some View {
        Button {
            handleCommand(command)
        } label: {
            Text(title)
                .font(TypeStyle.title)
                .foregroundStyle(
                    command == .undo && undoStack.isEmpty
                        ? style.quiet.color
                        : style.ink.color
                )
                .padding(.horizontal, Spacing.xs)
                .frame(minHeight: GeometryTokens.minimumTouch)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .disabled(command == .undo && undoStack.isEmpty)
        .accessibilityLabel(title)
    }

    private func conflictView(_ conflict: PageEditor.Conflict) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text("This page changed somewhere else")
                    .font(TypeStyle.heading)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(conflictMessage(conflict))
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = currentProblem, !problem.isEmpty {
                    Text(problem)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(problem)")
                }
                versionBlock(
                    heading: "Your version",
                    title: editor.title,
                    content: editor.content,
                    isPlainText: !editor.canEditContent
                )
                versionBlock(
                    heading: "The newer version",
                    title: conflict.latest.item.title,
                    content: conflict.latest.content,
                    isPlainText: conflict.latest.item.contentType != .markdown
                )
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    CommitAction(
                        title: "Keep mine",
                        role: .primary,
                        isEnabled: !editor.isSaving,
                        isBusy: editor.isSaving
                    ) {
                        keepMine()
                    }
                    CommitAction(
                        title: "Use the newer one",
                        role: .secondary,
                        isEnabled: !editor.isSaving
                    ) {
                        useTheirs()
                    }
                    TextAction(title: "Keep editing", isEnabled: !editor.isSaving) {
                        editor.dismissConflict()
                        workspace.dirtyForms.refresh()
                    }
                }
                .padding(.top, Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func conflictMessage(_ conflict: PageEditor.Conflict) -> String {
        let authorName: String
        if case .some(.assistant) = conflict.author {
            authorName = "Taps"
        } else if case .some(.user) = conflict.author {
            authorName = "Someone else"
        } else {
            authorName = "Someone else"
        }
        return "Version \(conflict.latest.item.version) was saved by \(authorName) while you were writing. Your text is still here."
    }

    private func versionBlock(
        heading: String,
        title: String,
        content: String,
        isPlainText: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            GroupLabel(title: heading)
            Text(title)
                .font(TypeStyle.title)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            ReadingText(text: content, isPlainText: isPlainText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor
    private func prepare() async {
        ready = false
        loadFailed = false
        didSave = false
        undoStack = []
        if let pageId {
            let library = workspace.session.pageLibrary
            let editor = workspace.session.pageEditor
            if library.detail?.id != pageId {
                await library.loadDetail(id: pageId)
            }
            guard !Task.isCancelled else {
                return
            }
            if let record = library.detail, record.id == pageId {
                editor.begin(record)
                titleSelection = NSRange(location: 0, length: 0)
                contentSelection = NSRange(location: 0, length: 0)
                ready = true
                registerDirtyForm()
            } else {
                loadFailed = true
                if let problem = library.detailProblem {
                    loadMessage = ConnectionCopy.message(problem)
                } else {
                    loadMessage = "That page no longer exists."
                }
            }
        } else {
            if editor.isEditing || editor.session != nil {
                editor.discard()
            }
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
                    if didSave {
                        return false
                    }
                    if isNew {
                        return !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || !newContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    return editor.isEditing && editor.hasChanges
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
        if isNew {
            newTitle = ""
            newContent = ""
            newProblem = nil
            didSave = false
            undoStack = []
        } else {
            editor.discard()
        }
        workspace.dirtyForms.refresh()
    }

    @MainActor
    private func save() async -> Bool {
        if isNew {
            return await saveNewPage()
        }
        guard !editor.isSaving else {
            return false
        }
        let saved = await editor.save()
        workspace.dirtyForms.refresh()
        return saved
    }

    @MainActor
    private func saveNewPage() async -> Bool {
        guard !isCreating else {
            return false
        }
        newProblem = nil
        let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty {
            newProblem = "Give the page a title."
            workspace.dirtyForms.refresh()
            return false
        }
        if newTitle.count > 200 {
            newProblem = "The title is too long. Use 200 characters or fewer."
            workspace.dirtyForms.refresh()
            return false
        }
        if newContent.count > 200_000 {
            newProblem = "The page is too long. Use 200,000 characters or fewer."
            workspace.dirtyForms.refresh()
            return false
        }
        isCreating = true
        defer {
            isCreating = false
        }
        let created = await library.create(
            title: trimmedTitle,
            content: newContent
        )
        if let created {
            newTitle = created.item.title
            newContent = created.content
            didSave = true
            newProblem = nil
            undoStack = []
            workspace.dirtyForms.refresh()
            return true
        }
        newProblem = library.actionProblem
            ?? "The page couldn't be saved. Try again."
        workspace.dirtyForms.refresh()
        return false
    }

    private func keepMine() {
        Task { @MainActor in
            if await editor.keepMine() {
                workspace.dirtyForms.refresh()
                placeNavigation.finish()
            } else {
                workspace.dirtyForms.refresh()
            }
        }
    }

    private func useTheirs() {
        Task { @MainActor in
            if await editor.useTheirs() {
                workspace.dirtyForms.refresh()
                placeNavigation.finish()
            } else {
                workspace.dirtyForms.refresh()
            }
        }
    }

    private func handleCommand(_ command: NativeEditorCommand) {
        if command == .undo {
            undoLastEdit()
            return
        }
        if command == .redo {
            return
        }
        let text = isNew ? newContent : editor.content
        let selection = contentSelection
        let result: MarkdownEditResult
        switch command {
        case .heading:
            result = MarkdownEdit.heading(text: text, selection: selection)
        case .bold:
            result = MarkdownEdit.bold(text: text, selection: selection)
        case .italic:
            result = PageFormatting.italic(text: text, selection: selection)
        case .list:
            result = MarkdownEdit.bulletList(text: text, selection: selection)
        case .checklist:
            result = MarkdownEdit.checklist(text: text, selection: selection)
        case .link:
            result = MarkdownEdit.link(text: text, selection: selection)
        case .undo, .redo:
            return
        }
        if result.text == text {
            contentSelection = result.selection
            return
        }
        undoStack.append(TextSnapshot(text: text, selection: selection))
        applyEditText(result.text)
        contentSelection = result.selection
        workspace.dirtyForms.refresh()
    }

    private func undoLastEdit() {
        guard let snapshot = undoStack.popLast() else {
            return
        }
        applyEditText(snapshot.text)
        contentSelection = snapshot.selection
        workspace.dirtyForms.refresh()
    }

    private func applyEditText(_ text: String) {
        if isNew {
            newContent = text
            newProblem = nil
        } else {
            editor.content = text
            editor.clearProblem()
        }
    }
}
