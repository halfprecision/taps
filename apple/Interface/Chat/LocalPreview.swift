import CoreGraphics
import Foundation
import SwiftUI
import TapsCore
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

struct LocalPreview: View {
    let kind: LocalPreviewKind
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var document: LocalPreviewDocument?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var copied = false
    @State private var loadAttempt = 0

    private var title: String {
        document?.title ?? "Preview"
    }

    var body: some View {
        ScreenFrame(
            title: title,
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl)
        ) {
            content
        }
        .task(id: TaskKey(kind: kind, attempt: loadAttempt)) {
            await load()
        }
    }

    private struct TaskKey: Hashable {
        let kind: LocalPreviewKind
        let attempt: Int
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

    @ViewBuilder
    private var content: some View {
        if isLoading && document == nil {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if let document {
            documentView(document)
        } else if loadFailed {
            StateNote(
                kind: .error(message: "This preview couldn't be prepared."),
                retry: {
                    loadAttempt += 1
                }
            )
        } else {
            Color.clear
        }
    }

    private func documentView(_ document: LocalPreviewDocument) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                if isImage(document) {
                    imageView(document)
                } else {
                    let text = String(decoding: document.data, as: UTF8.self)
                    ReadingText(
                        text: text,
                        isPlainText: !isMarkdown(document)
                    )
                    if !text.isEmpty {
                        HStack(spacing: Spacing.sm) {
                            TextAction(title: "Copy") {
                                copy(text)
                            }
                            if copied {
                                Text("Copied")
                                    .font(TypeStyle.second)
                                    .foregroundStyle(style.quiet.color)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .frame(maxWidth: GeometryTokens.readingMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func isImage(_ document: LocalPreviewDocument) -> Bool {
        let type = document.contentTypeIdentifier.lowercased()
        if type.contains("image") {
            return true
        }
        let name = document.filename.lowercased()
        return name.hasSuffix(".png")
            || name.hasSuffix(".jpg")
            || name.hasSuffix(".jpeg")
            || name.hasSuffix(".gif")
            || name.hasSuffix(".webp")
    }

    private func isMarkdown(_ document: LocalPreviewDocument) -> Bool {
        document.contentTypeIdentifier == PageExporter.markdownUTI
            || document.filename.lowercased().hasSuffix(".md")
    }

    @ViewBuilder
    private func imageView(_ document: LocalPreviewDocument) -> some View {
        if let image = AttachmentThumbnail.make(data: document.data, maxPixel: 2400) {
            let ratio = image.height > 0
                ? CGFloat(image.width) / CGFloat(image.height)
                : 1
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(document.title)
        } else {
            StateNote(kind: .error(message: "This preview couldn't be prepared."))
        }
    }

    @MainActor
    private func load() async {
        isLoading = true
        loadFailed = false
        let loaded = await workspace.preparePreview(kind)
        if Task.isCancelled {
            return
        }
        document = loaded
        loadFailed = loaded == nil
        isLoading = false
    }

    private func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        _ = NSPasteboard.general.setString(text, forType: .string)
        #endif
        copied = true
    }
}
