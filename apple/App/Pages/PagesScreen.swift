import Foundation
import TapsCore
import SwiftUI

private enum PageFilter: Hashable, CaseIterable {
    case all
    case plan
    case report
    case tracker

    var title: String {
        switch self {
        case .all:
            return "All"
        case .plan:
            return "Plans"
        case .report:
            return "Reports"
        case .tracker:
            return "Trackers"
        }
    }

    func matches(_ kind: PageDocument.Kind?) -> Bool {
        guard let kind else {
            return self == .all
        }
        switch self {
        case .all:
            return true
        case .plan:
            return kind == .plan
        case .report:
            return kind == .report
        case .tracker:
            return kind == .tracker
        }
    }
}

struct PagesScreen: View {
    let app: AppModel
    let session: SessionModel
    let maxColumnWidth: CGFloat

    @State private var filter: PageFilter = .all
    @State private var markdownController = MarkdownEditorController()

    private var library: PagesModel {
        session.pageLibrary
    }

    private var editor: PageEditor {
        session.pageEditor
    }

    private var openId: String? {
        app.navigation.openPageId
    }

    var body: some View {
        mainContent
            .alert("Save your changes?", isPresented: unsavedBinding) {
                Button("Save") {
                    saveAndConfirm()
                }
                Button("Discard", role: .destructive) {
                    discardAndConfirm()
                }
                Button("Keep editing", role: .cancel) {
                    editor.presentation.isConfirmingCloseEditor = false
                    app.navigation.cancelLeave()
                }
            } message: {
                Text("You changed this page and have not saved it.")
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomInset
            }
            .task(id: openId) {
                await loadOpenPage()
            }
            .task(id: revisionRefreshKey) {
                await refreshRevisionsForOpenPage()
            }
            .task(id: ObjectIdentifier(library)) {
                await library.load()
            }
            .onChange(of: app.navigation.openPageId) { oldValue, newValue in
                if oldValue != newValue {
                    if editor.isEditing && !editor.hasChanges {
                        editor.discard()
                    }
                    clearPagePresentation()
                }
            }
            .onChange(of: editor.isEditing) { _, isEditing in
                if !isEditing,
                   let openId = app.navigation.openPageId,
                   library.document(id: openId) == nil {
                    app.navigation.closePage()
                }
            }
            .onDisappear {
                if editor.isEditing && !editor.hasChanges {
                    editor.discard()
                }
                clearPagePresentation()
            }
    }

    @ViewBuilder
    private var mainContent: some View {
        if editor.isEditing {
            PageEditorView(
                editor: editor,
                controller: markdownController,
                maxColumnWidth: maxColumnWidth
            )
            .sheet(isPresented: conflictBinding) {
                PageConflictSheet(editor: editor)
            }
        } else if let openId = app.navigation.openPageId,
                  let page = library.document(id: openId) {
            PageReaderView(
                page: page,
                subtitle: editedText(for: page),
                problem: library.detail?.id == openId ? nil : library.detailProblem,
                maxColumnWidth: maxColumnWidth
            )
            .sheet(isPresented: historyBinding) {
                if app.navigation.openPageId == openId {
                    PageHistoryView(library: library, editor: editor, pageId: openId)
                }
            }
            .alert("Delete this page?", isPresented: deleteBinding) {
                Button("Delete", role: .destructive) {
                    confirmDelete(openId)
                }
                Button("Cancel", role: .cancel) {
                    editor.presentation.isConfirmingDelete = false
                }
            } message: {
                Text("The page and all its versions are removed. This can't be undone.")
            }
        } else if library.items.isEmpty {
            if let problem = library.problem {
                EmptyNote(title: problem.title, message: problem.advice)
            } else if !library.hasLoaded {
                Color.clear
            } else {
                EmptyNote(
                    title: "No pages yet",
                    message: "Plans, reports and trackers that Taps writes will show here."
                )
            }
        } else {
            pageList
        }
    }

    private var pageList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let problem = library.problem {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.title)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Text(problem.advice)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                }
                FilterPills(options: PageFilter.allCases, selection: $filter) { option in
                    option.title
                }
                if let newest = filteredPages.first {
                    Button {
                        app.navigation.openPage(id: newest.id)
                    } label: {
                        PageCard(page: newest, large: true)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(filteredPages.dropFirst()) { page in
                    Button {
                        app.navigation.openPage(id: page.id)
                    } label: {
                        PageCard(page: page, large: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .dismissesKeyboard()
    }

    private var filteredPages: [PageDocument] {
        library.documents
            .filter { filter.matches($0.kind) }
            .sorted { lhs, rhs in
                if lhs.edited != rhs.edited {
                    return lhs.edited > rhs.edited
                }
                return lhs.id < rhs.id
            }
    }

    private var unsavedBinding: Binding<Bool> {
        Binding(
            get: {
                app.navigation.isConfirmingLeave
                    || editor.presentation.isConfirmingCloseEditor
            },
            set: { _ in }
        )
    }

    private var historyBinding: Binding<Bool> {
        Binding(
            get: { editor.presentation.isShowingHistory },
            set: { editor.presentation.isShowingHistory = $0 }
        )
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { editor.presentation.isConfirmingDelete },
            set: { editor.presentation.isConfirmingDelete = $0 }
        )
    }

    private var conflictBinding: Binding<Bool> {
        Binding(
            get: { editor.conflict != nil },
            set: { isPresented in
                if !isPresented {
                    editor.dismissConflict()
                }
            }
        )
    }

    private var revisionRefreshKey: String {
        let identifier = app.navigation.openPageId ?? ""
        if let detail = library.detail,
           detail.id == app.navigation.openPageId {
            return "\(identifier)-\(detail.item.version)"
        }
        return "\(identifier)-0"
    }

    @ViewBuilder
    private var bottomInset: some View {
        if editor.isEditing {
            VStack(spacing: 8) {
                if let problem = editor.problem {
                    problemNote(problem)
                }
                if editor.canEditContent {
                    MarkdownToolbar(controller: markdownController)
                }
            }
            .frame(maxWidth: maxColumnWidth)
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.bottom, 8)
        } else if let restored = editor.restored,
                  restored.pageId == app.navigation.openPageId {
            RestoredBar(editor: editor, restored: restored)
                .frame(maxWidth: maxColumnWidth)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.bottom, 10)
        } else if openId != nil, !editor.isSaving, let problem = library.actionProblem {
            problemNote(problem)
                .frame(maxWidth: maxColumnWidth)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.bottom, 10)
        }
    }

    private func problemNote(_ text: String) -> some View {
        Text(text)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textPrimary.color)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
    }

    private func saveAndConfirm() {
        let closingEditor = editor.presentation.isConfirmingCloseEditor
        editor.presentation.isConfirmingCloseEditor = false
        app.navigation.hideLeavePrompt()
        Task { @MainActor in
            let saved = await editor.save()
            if saved {
                if !closingEditor {
                    app.navigation.confirmLeave()
                }
            } else {
                app.navigation.cancelLeave()
            }
        }
    }

    private func discardAndConfirm() {
        let closingEditor = editor.presentation.isConfirmingCloseEditor
        editor.presentation.isConfirmingCloseEditor = false
        editor.discard()
        if !closingEditor {
            app.navigation.confirmLeave()
        }
    }

    private func confirmDelete(_ id: String) {
        editor.presentation.isConfirmingDelete = false
        Task { @MainActor in
            let deleted = await library.delete(id: id)
            if deleted || library.document(id: id) == nil {
                editor.presentation.isShowingHistory = false
                if app.navigation.openPageId == id {
                    app.navigation.closePage()
                }
            }
        }
    }

    private func clearPagePresentation() {
        editor.clearRestored()
        library.clearActionProblem()
        editor.presentation.isShowingHistory = false
        editor.presentation.isConfirmingDelete = false
        editor.presentation.isConfirmingCloseEditor = false
    }

    private func editedText(for page: PageDocument) -> String {
        if let newest = library.revisions
            .filter({ $0.pageId == page.id })
            .max(by: { $0.version < $1.version }) {
            return PageEditedText.text(author: newest.author, date: newest.createdAt)
        }
        return PageEditedText.text(author: nil, date: page.edited)
    }

    private func loadOpenPage() async {
        guard let openId = app.navigation.openPageId else {
            return
        }
        await library.loadDetail(id: openId)
        guard !Task.isCancelled else {
            return
        }
        if library.document(id: openId) == nil,
           app.navigation.openPageId == openId,
           !editor.isEditing {
            app.navigation.closePage()
        }
    }

    private func refreshRevisionsForOpenPage() async {
        guard let openId = app.navigation.openPageId,
              let detail = library.detail,
              detail.id == openId else {
            return
        }
        await library.loadRevisions(pageId: openId)
    }
}

private struct MarkdownToolbar: View {
    let controller: MarkdownEditorController

    var body: some View {
        HStack(spacing: 0) {
            toolbarButton(systemName: "textformat.size", label: "Heading") {
                controller.heading()
            }
            toolbarButton(systemName: "bold", label: "Bold") {
                controller.bold()
            }
            toolbarButton(systemName: "list.bullet", label: "List") {
                controller.list()
            }
            toolbarButton(systemName: "checklist", label: "Checklist") {
                controller.checklist()
            }
            toolbarButton(systemName: "link", label: "Link") {
                controller.link()
            }
            toolbarButton(systemName: "arrow.uturn.backward", label: "Undo") {
                controller.undo()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(Palette.surfaceRaised.color, in: Capsule())
    }

    private func toolbarButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Palette.textPrimary.color)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct RestoredBar: View {
    let editor: PageEditor
    let restored: PageEditor.Restored

    var body: some View {
        HStack(spacing: 12) {
            Text(barText)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task { @MainActor in
                    await editor.undoRestore()
                }
            } label: {
                Text("Undo")
                    .font(TypeToken.secondary.font.weight(.semibold))
                    .foregroundStyle(Palette.primaryText.color)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Palette.primaryFill.color, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editor.isSaving)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(Palette.surfaceRaised.color, in: Capsule())
        .task(id: "\(restored.pageId)-\(restored.newVersion)-\(editor.isSaving)") {
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            guard let current = editor.restored,
                  current.pageId == restored.pageId,
                  current.newVersion == restored.newVersion,
                  current.restoredVersion == restored.restoredVersion else {
                return
            }
            guard !editor.isSaving else {
                return
            }
            editor.clearRestored()
        }
    }

    private var barText: String {
        if let problem = editor.problem {
            return problem
        }
        return "Version \(restored.restoredVersion) is back"
    }
}

private struct PageCard: View {
    let page: PageDocument
    let large: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(page.title)
                .font((large ? TypeToken.sectionTitle : TypeToken.body).font)
                .foregroundStyle(Palette.textPrimary.color)
            if !page.summary.isEmpty {
                Text(page.summary)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Text("Edited \(page.edited.formatted(date: .abbreviated, time: .omitted))")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
        }
        .padding(large ? 18 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (large ? Palette.surfaceRaised : Palette.surface).color,
            in: RoundedRectangle(cornerRadius: large ? 22 : 16, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}
