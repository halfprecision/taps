import Foundation
import SwiftUI
import TapsCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

enum ExportError: LocalizedError, Equatable, Sendable {
    case unavailable
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "There is no window available to share the file."
        case .cannotWrite(let reason):
            return "Could not save the exported file: \(reason)"
        }
    }
}

@MainActor
enum ExportPresenter {
    static func copyToClipboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    static func exportFile(_ file: ExportedFile) async throws {
        #if os(iOS)
        let url = try file.writeToTemporaryURL()
        let parentDirectory = url.deletingLastPathComponent()
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: parentDirectory)
            throw CancellationError()
        }
        guard let presenter = topViewController() else {
            try? FileManager.default.removeItem(at: parentDirectory)
            throw ExportError.unavailable
        }
        let controller = UIActivityViewController(
            activityItems: [url],
            applicationActivities: nil
        )
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: max(16, presenter.view.bounds.maxX - 44),
                y: presenter.view.safeAreaInsets.top + 28,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = [.up, .any]
        }
        do {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                controller.completionWithItemsHandler = { _, _, _, error in
                    try? FileManager.default.removeItem(at: parentDirectory)
                    if let error, !(error is CancellationError) {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
                presenter.present(controller, animated: true)
            }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: parentDirectory)
        } catch {
            try? FileManager.default.removeItem(at: parentDirectory)
            if error is CancellationError {
                return
            }
            throw error
        }
        #elseif os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.filename
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let contentType: UTType?
        if let type = UTType(file.contentTypeIdentifier) {
            contentType = type
        } else {
            let pathExtension = (file.filename as NSString).pathExtension
            contentType = UTType(filenameExtension: pathExtension)
        }
        if let contentType {
            panel.allowedContentTypes = [contentType]
        }
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        guard response == .OK, let url = panel.url else {
            return
        }
        do {
            try file.data.write(to: url, options: .atomic)
        } catch {
            throw ExportError.cannotWrite(error.localizedDescription)
        }
        #endif
    }

    #if os(macOS)
    static func shareText(_ text: String) throws {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first,
              let contentView = window.contentView else {
            throw ExportError.unavailable
        }
        let picker = NSSharingServicePicker(items: [text])
        let anchor = NSRect(
            x: max(16, contentView.bounds.maxX - 44),
            y: max(16, contentView.bounds.maxY - 44),
            width: 1,
            height: 1
        )
        picker.show(relativeTo: anchor, of: contentView, preferredEdge: .minY)
    }
    #endif

    #if os(iOS)
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap {
            $0 as? UIWindowScene
        }
        let foreground = scenes.filter { $0.activationState == .foregroundActive }
        guard let scene = foreground.first ?? scenes.first else {
            return nil
        }
        let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        guard var top = window?.rootViewController else {
            return nil
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
    #endif
}
