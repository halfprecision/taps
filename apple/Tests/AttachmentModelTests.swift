import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TapsCore

private enum TestImageError: Error {
    case failed
}

private func makeTIFFData() throws -> Data {
    let width = 4
    let height = 4
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw TestImageError.failed
    }
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else {
        throw TestImageError.failed
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        output as CFMutableData,
        UTType.tiff.identifier as CFString,
        1,
        nil
    ) else {
        throw TestImageError.failed
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw TestImageError.failed
    }
    return output as Data
}

private func capturedProblem(_ work: () throws -> AttachmentDraft) -> AttachmentProblem? {
    do {
        _ = try work()
        return nil
    } catch let problem as AttachmentProblem {
        return problem
    } catch {
        return nil
    }
}

struct AttachmentModelTests {
    @Test func decodesAttachmentWithNullAndSetIDs() throws {
        let cleared = try decodeModel(
            TapsCore.Attachment.self,
            from: """
            {"id":"a1","chatId":null,"messageId":null,"filename":"notes.txt","mimeType":"text/plain","sizeBytes":5,"sha256":"abc","createdAt":"2026-01-02T03:04:05Z"}
            """
        )
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        #expect(cleared == TapsCore.Attachment(
            id: "a1",
            chatId: nil,
            messageId: nil,
            filename: "notes.txt",
            mimeType: "text/plain",
            sizeBytes: 5,
            sha256: "abc",
            createdAt: created
        ))

        let linked = try decodeModel(
            TapsCore.Attachment.self,
            from: """
            {"id":"a2","chatId":"c1","messageId":"m1","filename":"cat.png","mimeType":"image/png","sizeBytes":10,"sha256":"def","createdAt":"2026-01-02T03:04:05Z"}
            """
        )
        #expect(linked.chatId == "c1")
        #expect(linked.messageId == "m1")
        #expect(linked == TapsCore.Attachment(
            id: "a2",
            chatId: "c1",
            messageId: "m1",
            filename: "cat.png",
            mimeType: "image/png",
            sizeBytes: 10,
            sha256: "def",
            createdAt: created
        ))
    }

    @Test func decodesImageAndFileBlocks() throws {
        let image = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"image","attachmentId":"a1","mimeType":"image/png","filename":"cat.png","sizeBytes":10}"#
        )
        #expect(image == .image(AttachmentReference(
            attachmentId: "a1",
            mimeType: "image/png",
            filename: "cat.png",
            sizeBytes: 10
        )))

        let file = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"file","attachmentId":"a2","mimeType":"application/pdf","filename":"doc.pdf","sizeBytes":20}"#
        )
        #expect(file == .file(AttachmentReference(
            attachmentId: "a2",
            mimeType: "application/pdf",
            filename: "doc.pdf",
            sizeBytes: 20
        )))
    }

    @Test func unknownTypeStaysUnknownAndMissingFieldsFail() throws {
        let unknown = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"future_attachment","attachmentId":"a1"}"#
        )
        #expect(unknown == .unknown(type: "future_attachment"))

        let incomplete = [
            #"{"type":"image","attachmentId":"a1","mimeType":"image/png","sizeBytes":10}"#,
            #"{"type":"image","attachmentId":"a1","mimeType":"image/png","filename":"cat.png"}"#,
            #"{"type":"file","attachmentId":"a2","filename":"doc.pdf","sizeBytes":20}"#,
            #"{"type":"file","mimeType":"application/pdf","filename":"doc.pdf","sizeBytes":20}"#,
        ]
        for json in incomplete {
            do {
                _ = try decodeModel(MessageBlock.self, from: json)
                Issue.record("Expected decoding to fail for \(json)")
            } catch {
                // Any decoding error is expected here.
            }
        }
    }

    @Test func messageAttachmentsKeepBlockOrder() throws {
        let message = try decodeModel(
            Message.self,
            from: """
            {"id":"m1","chatId":"c1","turnId":"t1","seq":1,"role":"user","status":"complete","blocks":[{"type":"text","text":"Look"},{"type":"image","attachmentId":"a1","mimeType":"image/png","filename":"one.png","sizeBytes":1},{"type":"file","attachmentId":"a2","mimeType":"application/pdf","filename":"two.pdf","sizeBytes":2},{"type":"text","text":"and"},{"type":"image","attachmentId":"a3","mimeType":"image/jpeg","filename":"three.jpg","sizeBytes":3}],"createdAt":"2026-01-02T03:04:05Z"}
            """
        )
        #expect(message.text == "Look\n\nand")
        #expect(message.attachments.map(\.attachmentId) == ["a1", "a2", "a3"])
        #expect(message.attachments.map(\.filename) == ["one.png", "two.pdf", "three.jpg"])
    }

    @Test func pictureKeepsKnownSignaturesUnchanged() throws {
        let cases: [(Data, String, String)] = [
            (Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2]), "Photo.jpg", "image/jpeg"),
            (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2]), "Photo.png", "image/png"),
            (Data(Array("GIF87a".utf8) + [1, 2]), "Photo.gif", "image/gif"),
            (Data(Array("GIF89a".utf8) + [1, 2]), "Photo.gif", "image/gif"),
            (
                Data(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8) + [1, 2]),
                "Photo.webp",
                "image/webp"
            ),
        ]
        for (data, filename, mimeType) in cases {
            let draft = try AttachmentDraft.picture(data: data)
            #expect(draft.filename == filename)
            #expect(draft.mimeType == mimeType)
            #expect(draft.data == data)
        }
    }

    @Test func pictureReencodesOtherFormatsAsJPEG() throws {
        let tiff = try makeTIFFData()
        #expect(!tiff.starts(with: Data([0xFF, 0xD8, 0xFF])))
        let draft = try AttachmentDraft.picture(data: tiff, name: "Scan")
        #expect(draft.filename == "Scan.jpg")
        #expect(draft.mimeType == "image/jpeg")
        #expect(draft.data.starts(with: Data([0xFF, 0xD8, 0xFF])))
        #expect(draft.data != tiff)
        let source = try #require(CGImageSourceCreateWithData(draft.data as CFData, nil))
        let rawType = try #require(CGImageSourceGetType(source))
        #expect((rawType as String) == UTType.jpeg.identifier)
    }

    @Test func pictureRejectsEmptyGarbageAndTooLarge() throws {
        #expect(capturedProblem {
            try AttachmentDraft.picture(data: Data())
        } == .empty)

        #expect(capturedProblem {
            try AttachmentDraft.picture(data: Data([0x01, 0x02, 0x03, 0x04]))
        } == .unreadable)

        var large = Data([0xFF, 0xD8, 0xFF])
        large.append(Data(repeating: 0, count: AttachmentDraft.maxBytes))
        #expect(large.count > AttachmentDraft.maxBytes)
        #expect(capturedProblem {
            try AttachmentDraft.picture(data: large)
        } == .tooLarge)
    }

    @Test func fileReadsTemporaryFilesAndReportsProblems() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let textURL = directory.appendingPathComponent("notes.txt")
        let textData = Data("hello".utf8)
        try textData.write(to: textURL)
        let text = try AttachmentDraft.file(at: textURL)
        #expect(text.filename == "notes.txt")
        #expect(text.mimeType == "text/plain")
        #expect(text.data == textData)

        let emptyURL = directory.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        #expect(capturedProblem {
            try AttachmentDraft.file(at: emptyURL)
        } == .empty)

        #expect(capturedProblem {
            try AttachmentDraft.file(at: directory)
        } == .unreadable)

        let missingURL = directory.appendingPathComponent("missing.txt")
        #expect(capturedProblem {
            try AttachmentDraft.file(at: missingURL)
        } == .unreadable)
    }

    @Test func attachmentProblemMapsEveryError() {
        #expect(AttachmentProblem(AttachmentProblem.tooMany) == .tooMany)
        #expect(AttachmentProblem(AttachmentProblem.unreadable) == .unreadable)
        #expect(
            AttachmentProblem(TapsClientError.attachmentTooLarge(limitBytes: 10))
                == .tooLarge
        )
        #expect(
            AttachmentProblem(TapsClientError.server(
                status: 413,
                code: "payload_too_large",
                message: "Big."
            )) == .refusedAsTooLarge
        )
        #expect(
            AttachmentProblem(TapsClientError.server(
                status: 400,
                code: "invalid_request",
                message: "Bad."
            )) == .rejected("Bad.")
        )
        #expect(
            AttachmentProblem(TapsClientError.server(
                status: 404,
                code: "not_found",
                message: nil
            )) == .rejected(nil)
        )
        #expect(
            AttachmentProblem(TapsClientError.server(
                status: 500,
                code: "internal_error",
                message: "Boom."
            )) == .connection(.server("Boom."))
        )
        #expect(
            AttachmentProblem(TapsClientError.unreachable(.notConnectedToInternet))
                == .connection(.offline)
        )
        #expect(
            AttachmentProblem(FakeServiceError.failed)
                == .connection(.server(nil))
        )
    }

    @Test func attachmentProblemTextsUseCopy() {
        #expect(AttachmentProblem.tooMany.text == "A message can take up to 10 attachments.")
        #expect(AttachmentProblem.empty.text == "That file is empty.")
        #expect(AttachmentProblem.unreadable.text == "Taps couldn't open that file.")
        #expect(AttachmentProblem.tooLarge.text == "That file is too big. The limit is 20 MB.")
        #expect(AttachmentProblem.refusedAsTooLarge.text == "The server doesn't take files this big.")
        #expect(AttachmentProblem.rejected("Bad.").text == "Bad.")
        #expect(AttachmentProblem.rejected("   ").text == "The server didn't accept that file.")
        #expect(AttachmentProblem.rejected(nil).text == "The server didn't accept that file.")
        #expect(AttachmentProblem.connection(.offline).text == "You're offline")
    }
}
