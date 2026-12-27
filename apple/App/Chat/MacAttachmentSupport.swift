#if os(macOS)
import AppKit
import CoreTransferable
import Foundation
import SwiftUI
import TapsCore
import UniformTypeIdentifiers

enum MacDroppedItem: Sendable, Transferable {
    case fileURL(URL)
    case imageData(Data)

    private enum ImportError: Error {
        case notAFileURL
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in
            guard url.isFileURL else {
                throw ImportError.notAFileURL
            }
            return MacDroppedItem.fileURL(url)
        })
        DataRepresentation(importedContentType: .image) { data in
            MacDroppedItem.imageData(data)
        }
    }

    var payload: AttachmentIntakePayload {
        switch self {
        case .fileURL(let url):
            return .fileURLs([url])
        case .imageData(let data):
            return .imageData(data, name: "Dropped image")
        }
    }
}

@MainActor
private final class MonitorState {
    var isFocused = false
    var isEnabled = true
    var onPastePayload: @MainActor (AttachmentIntakePayload) -> Void = { _ in }
    var monitor: Any?
}

@MainActor
struct MacComposerPasteModifier: ViewModifier {
    let isFocused: Bool
    let isEnabled: Bool
    let onPastePayload: @MainActor (AttachmentIntakePayload) -> Void

    @State private var state = MonitorState()

    func body(content: Content) -> some View {
        state.isFocused = isFocused
        state.isEnabled = isEnabled
        state.onPastePayload = onPastePayload
        return content
            .onAppear {
                installMonitor()
            }
            .onDisappear {
                removeMonitor()
            }
    }

    private func installMonitor() {
        guard state.monitor == nil else {
            return
        }
        let monitorState = state
        state.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let consumes = MainActor.assumeIsolated {
                Self.consumes(event, state: monitorState)
            }
            return consumes ? nil : event
        }
    }

    private func removeMonitor() {
        guard let monitor = state.monitor else {
            return
        }
        NSEvent.removeMonitor(monitor)
        state.monitor = nil
    }

    @MainActor
    private static func consumes(_ event: NSEvent, state: MonitorState) -> Bool {
        guard state.isEnabled else {
            return false
        }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return false
        }
        guard event.charactersIgnoringModifiers?.lowercased() == "v" else {
            return false
        }
        guard event.window == NSApp.keyWindow else {
            return false
        }
        guard state.isFocused || !(NSApp.keyWindow?.firstResponder is NSTextView) else {
            return false
        }
        guard let payload = MacPasteboardAttachment.readPayload(from: .general) else {
            return false
        }
        state.onPastePayload(payload)
        return true
    }
}

struct MacDropTargetOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Palette.action.color.opacity(0.06))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Palette.action.color.opacity(0.65), lineWidth: 2)
                }
                .padding(8)
            HStack(spacing: 8) {
                Image(systemName: "paperclip")
                Text("Drop to attach")
            }
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textPrimary.color)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Palette.surface.color, in: Capsule())
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
