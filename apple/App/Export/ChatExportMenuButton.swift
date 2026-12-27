import SwiftUI
import TapsCore

@MainActor
struct ChatExportMenuButton: View {
    let app: AppModel
    let session: SessionModel
    let fill: Color

    @State private var exportError: String?
    @State private var isExporting = false

    var body: some View {
        let model = session.chatModel(for: app.navigation.chatPlace)
        Menu {
            if let model {
                Button {
                    Task { @MainActor in
                        await copyTranscript(model)
                    }
                } label: {
                    Label("Copy Transcript", systemImage: "doc.on.doc")
                }
                Button {
                    Task { @MainActor in
                        await exportTranscript(model)
                    }
                } label: {
                    Label("Export Markdown (.md)", systemImage: "square.and.arrow.up")
                }
                #if os(macOS)
                Divider()
                Button {
                    Task { @MainActor in
                        await shareTranscript(model)
                    }
                } label: {
                    Label("Share Transcript", systemImage: "square.and.arrow.up")
                }
                #endif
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
        .disabled(model == nil || isExporting)
        .opacity(model == nil || isExporting ? 0.35 : 1)
        .accessibilityLabel("Chat options")
        .alert("Couldn’t export chat", isPresented: isShowingError) {
            Button("OK", role: .cancel) {
                exportError = nil
            }
        } message: {
            Text(exportError ?? "")
        }
    }

    private var isShowingError: Binding<Bool> {
        Binding(
            get: { exportError != nil },
            set: { isPresented in
                if !isPresented {
                    exportError = nil
                }
            }
        )
    }

    private func copyTranscript(_ model: ChatModel) async {
        guard !isExporting else {
            return
        }
        isExporting = true
        defer { isExporting = false }
        do {
            let messages = try await model.loadAllMessagesForExport()
            let markdown = ChatExporter.markdown(title: model.title, messages: messages)
            ExportPresenter.copyToClipboard(markdown)
        } catch is CancellationError {
            return
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func exportTranscript(_ model: ChatModel) async {
        guard !isExporting else {
            return
        }
        isExporting = true
        defer { isExporting = false }
        do {
            let messages = try await model.loadAllMessagesForExport()
            let file = ChatExporter.markdownFile(title: model.title, messages: messages)
            try await ExportPresenter.exportFile(file)
        } catch is CancellationError {
            return
        } catch {
            exportError = error.localizedDescription
        }
    }

    #if os(macOS)
    private func shareTranscript(_ model: ChatModel) async {
        guard !isExporting else {
            return
        }
        isExporting = true
        defer { isExporting = false }
        do {
            let messages = try await model.loadAllMessagesForExport()
            let markdown = ChatExporter.markdown(title: model.title, messages: messages)
            try ExportPresenter.shareText(markdown)
        } catch is CancellationError {
            return
        } catch {
            exportError = error.localizedDescription
        }
    }
    #endif
}
