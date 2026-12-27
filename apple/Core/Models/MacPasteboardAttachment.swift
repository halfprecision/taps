#if os(macOS)
import AppKit
import Foundation
import UniformTypeIdentifiers

public enum MacPasteboardAttachment: Sendable {
    @MainActor
    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.webP.identifier),
        .tiff,
        NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    @MainActor
    public static func readPayload(from pasteboard: NSPasteboard) -> AttachmentIntakePayload? {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        let fileURLs = urls.filter(\.isFileURL)
        if !fileURLs.isEmpty {
            return .fileURLs(fileURLs)
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return nil
        }
        for type in imageTypes {
            if let data = pasteboard.data(forType: type) {
                return .imageData(data, name: "Pasted image")
            }
        }
        return nil
    }

    @MainActor
    public static func extract(
        from pasteboard: NSPasteboard
    ) -> [Result<AttachmentDraft, AttachmentProblem>]? {
        guard let payload = readPayload(from: pasteboard) else {
            return nil
        }
        return AttachmentIntake.process(payload)
    }
}
#endif
