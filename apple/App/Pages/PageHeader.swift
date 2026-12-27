import SwiftUI
import TapsCore

enum PageHeader {
    @MainActor
    static func isShown(
        navigation: NavigationModel,
        editor: PageEditor
    ) -> Bool {
        navigation.displayedSection == .pages && (navigation.openPageId != nil || editor.isEditing)
    }

    @MainActor
    static func title(editor: PageEditor) -> String {
        editor.isEditing ? "Editing" : "Page"
    }
}

struct PageHeaderLeftButton: View {
    let app: AppModel
    let session: SessionModel
    let fill: Color

    var body: some View {
        let editor = session.pageEditor
        if editor.isEditing {
            RoundButton(
                systemName: "xmark",
                label: "Close editor",
                fill: fill,
                action: closeEditor
            )
        } else {
            RoundButton(
                systemName: "chevron.left",
                label: "Back",
                fill: fill,
                action: {
                    app.navigation.closePage()
                }
            )
        }
    }

    private func closeEditor() {
        let editor = session.pageEditor
        if editor.hasChanges {
            editor.presentation.isConfirmingCloseEditor = true
        } else {
            editor.discard()
        }
    }
}

struct PageHeaderSaveButton: View {
    let editor: PageEditor

    var body: some View {
        let isSaving = editor.isSaving
        let isEnabled = editor.canSave
        Button {
            Task { @MainActor in
                _ = await editor.save()
            }
        } label: {
            HStack(spacing: 6) {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.primaryText.color)
                }
                Text("Save")
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(Palette.primaryText.color)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(Palette.primaryFill.color, in: Capsule())
            .opacity(isEnabled || isSaving ? 1 : 0.35)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isSaving)
        .accessibilityLabel("Save")
    }
}

struct PageReadingMenuButton: View {
    let app: AppModel
    let session: SessionModel
    let fill: Color

    @State private var exportError: String?

    var body: some View {
        let record = loadedRecord
        Menu {
            if let record {
                Button {
                    session.pageEditor.begin(record)
                } label: {
                    Label(
                        record.item.contentType == .markdown ? "Edit" : "Edit title",
                        systemImage: "pencil"
                    )
                }
                Button {
                    askTapsToEdit(record)
                } label: {
                    Label("Ask Taps to edit", systemImage: "sparkles")
                }
                Button {
                    session.pageEditor.presentation.isShowingHistory = true
                } label: {
                    Label("Version history", systemImage: "clock.arrow.circlepath")
                }
                PageExportMenu(record: record) { message in
                    exportError = message
                }
                Button(role: .destructive) {
                    session.pageEditor.presentation.isConfirmingDelete = true
                } label: {
                    Label("Delete page", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.textPrimary.color)
                .frame(width: 40, height: 40)
                .background(fill, in: Circle())
                .frame(width: Metrics.roundButton, height: Metrics.roundButton)
                .contentShape(Rectangle())
        }
        .disabled(record == nil)
        .opacity(record == nil ? 0.35 : 1)
        .accessibilityLabel("Page options")
        .alert("Couldn’t export page", isPresented: isShowingExportError) {
            Button("OK", role: .cancel) {
                exportError = nil
            }
        } message: {
            Text(exportError ?? "")
        }
    }

    private var isShowingExportError: Binding<Bool> {
        Binding(
            get: { exportError != nil },
            set: { isPresented in
                if !isPresented {
                    exportError = nil
                }
            }
        )
    }

    private var loadedRecord: PageRecord? {
        guard let openId = app.navigation.openPageId,
              let detail = session.pageLibrary.detail,
              detail.id == openId else {
            return nil
        }
        return detail
    }

    private func askTapsToEdit(_ record: PageRecord) {
        app.navigation.openMainChat()
        session.mainChat.prepareDraft("Change my page “\(record.item.title)”: ")
    }
}
