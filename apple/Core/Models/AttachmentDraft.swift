import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct AttachmentDraft: Equatable, Sendable {
    public static let maxBytes = 20 * 1024 * 1024

    public let filename: String
    public let mimeType: String
    public let data: Data

    public init(filename: String, mimeType: String, data: Data) {
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }

    public static func picture(data: Data, name: String = "Photo") throws -> AttachmentDraft {
        if data.isEmpty {
            throw AttachmentProblem.empty
        }
        let head = Array(data.prefix(12))
        let draft: AttachmentDraft
        if matches(head, at: 0, [0xFF, 0xD8, 0xFF]) {
            draft = AttachmentDraft(
                filename: "\(name).jpg",
                mimeType: "image/jpeg",
                data: data
            )
        } else if matches(head, at: 0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            draft = AttachmentDraft(
                filename: "\(name).png",
                mimeType: "image/png",
                data: data
            )
        } else if matches(head, at: 0, Array("GIF87a".utf8))
            || matches(head, at: 0, Array("GIF89a".utf8)) {
            draft = AttachmentDraft(
                filename: "\(name).gif",
                mimeType: "image/gif",
                data: data
            )
        } else if matches(head, at: 0, Array("RIFF".utf8))
            && matches(head, at: 8, Array("WEBP".utf8)) {
            draft = AttachmentDraft(
                filename: "\(name).webp",
                mimeType: "image/webp",
                data: data
            )
        } else {
            // The server only stores JPEG, PNG, GIF and WebP pictures.
            draft = try reencodeAsJPEG(data: data, name: name)
        }
        if draft.data.count > maxBytes {
            throw AttachmentProblem.tooLarge
        }
        return draft
    }

    public static func file(at url: URL) throws -> AttachmentDraft {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let size = values.fileSize else {
            throw AttachmentProblem.unreadable
        }
        if size == 0 {
            throw AttachmentProblem.empty
        }
        if size > maxBytes {
            throw AttachmentProblem.tooLarge
        }
        guard let data = try? Data(contentsOf: url) else {
            throw AttachmentProblem.unreadable
        }
        if data.isEmpty {
            throw AttachmentProblem.empty
        }
        if data.count > maxBytes {
            throw AttachmentProblem.tooLarge
        }
        let type = UTType(filenameExtension: url.pathExtension)
        let mimeType = type?.preferredMIMEType ?? "application/octet-stream"
        if let type, type.conforms(to: .image) {
            do {
                return try picture(
                    data: data,
                    name: url.deletingPathExtension().lastPathComponent
                )
            } catch let problem as AttachmentProblem {
                if problem == .unreadable {
                    return AttachmentDraft(
                        filename: url.lastPathComponent,
                        mimeType: mimeType,
                        data: data
                    )
                }
                throw problem
            }
        }
        return AttachmentDraft(
            filename: url.lastPathComponent,
            mimeType: mimeType,
            data: data
        )
    }

    private static func matches(_ bytes: [UInt8], at offset: Int, _ pattern: [UInt8]) -> Bool {
        guard bytes.count >= offset + pattern.count else {
            return false
        }
        return Array(bytes[offset..<(offset + pattern.count)]) == pattern
    }

    private static func reencodeAsJPEG(data: Data, name: String) throws -> AttachmentDraft {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw AttachmentProblem.unreadable
        }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            sourceOptions as CFDictionary
        ) else {
            throw AttachmentProblem.unreadable
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw AttachmentProblem.unreadable
        }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AttachmentProblem.unreadable
        }
        return AttachmentDraft(
            filename: "\(name).jpg",
            mimeType: "image/jpeg",
            data: output as Data
        )
    }
}

public enum AttachmentProblem: Error, Equatable, Sendable {
    case tooMany
    case empty
    case unreadable
    case tooLarge
    case refusedAsTooLarge
    case rejected(String?)
    case connection(ConnectionProblem)

    public init(_ error: any Error) {
        if let problem = error as? AttachmentProblem {
            self = problem
            return
        }
        if let client = error as? TapsClientError {
            if case .attachmentTooLarge(limitBytes: _) = client {
                self = .tooLarge
                return
            }
            if case .server(status: 413, code: _, message: _) = client {
                self = .refusedAsTooLarge
                return
            }
            if case .server(status: 400, code: _, message: let message) = client {
                self = .rejected(message)
                return
            }
            if case .server(status: 404, code: _, message: let message) = client {
                self = .rejected(message)
                return
            }
            self = .connection(ConnectionProblem(client))
            return
        }
        self = .connection(ConnectionProblem(error))
    }

    public var text: String {
        switch self {
        case .tooMany:
            return "A message can take up to 10 attachments."
        case .empty:
            return "That file is empty."
        case .unreadable:
            return "Taps couldn't open that file."
        case .tooLarge:
            return "That file is too big. The limit is 20 MB."
        case .refusedAsTooLarge:
            return "The server doesn't take files this big."
        case .rejected(let message):
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
            return "The server didn't accept that file."
        case .connection(let problem):
            return problem.title
        }
    }
}
