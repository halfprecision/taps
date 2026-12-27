import SwiftUI
import TapsCore

struct PageExportMenu: View {
    let record: PageRecord
    let onError: (String) -> Void

    var body: some View {
        Menu {
            Button {
                ExportPresenter.copyToClipboard(PageExporter.markdown(for: record))
            } label: {
                Label("Copy Markdown", systemImage: "doc.on.doc")
            }
            Button {
                let record = record
                let onError = onError
                Task { @MainActor in
                    do {
                        try await ExportPresenter.exportFile(
                            PageExporter.markdownFile(for: record)
                        )
                    } catch is CancellationError {
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            } label: {
                Label("Export Markdown (.md)", systemImage: "doc.text")
            }
            Button {
                let record = record
                let onError = onError
                Task { @MainActor in
                    do {
                        try await ExportPresenter.exportFile(
                            PageExporter.htmlFile(for: record)
                        )
                    } catch is CancellationError {
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            } label: {
                Label("Export HTML (.html)", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            Button {
                let record = record
                let onError = onError
                Task { @MainActor in
                    do {
                        let file = await Task.detached(priority: .userInitiated) {
                            PageExporter.pdfFile(for: record)
                        }.value
                        try await ExportPresenter.exportFile(file)
                    } catch is CancellationError {
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            } label: {
                Label("Export PDF (.pdf)", systemImage: "doc.richtext")
            }
            #if os(macOS)
            Divider()
            ShareLink(
                item: PageExporter.markdown(for: record),
                subject: Text(record.item.title)
            ) {
                Label("Share Markdown", systemImage: "square.and.arrow.up")
            }
            #endif
        } label: {
            Label("Export / Share", systemImage: "square.and.arrow.up")
        }
    }
}
