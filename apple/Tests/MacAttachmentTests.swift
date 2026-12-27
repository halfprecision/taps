import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TapsCore
#if os(macOS)
import AppKit
#endif

private enum AttachmentTestError: Error {
    case failed
}

private func makeImageData(_ type: UTType, width: Int = 4, height: Int = 4) throws -> Data {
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
        throw AttachmentTestError.failed
    }
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else {
        throw AttachmentTestError.failed
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        output as CFMutableData,
        type.identifier as CFString,
        1,
        nil
    ) else {
        throw AttachmentTestError.failed
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw AttachmentTestError.failed
    }
    return output as Data
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func draft(
    from result: Result<AttachmentDraft, AttachmentProblem>
) -> AttachmentDraft? {
    if case .success(let draft) = result {
        return draft
    }
    return nil
}

private func problem(
    from result: Result<AttachmentDraft, AttachmentProblem>
) -> AttachmentProblem? {
    if case .failure(let problem) = result {
        return problem
    }
    return nil
}

@MainActor
struct AttachmentIntakeTests {
    @Test func fileDraftReadsImagesAndDocuments() throws {
        let directory = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let pngData = try makeImageData(.png)
        let pngURL = directory.appendingPathComponent("picture.png")
        try pngData.write(to: pngURL)
        let pngDraft = try #require(draft(from: AttachmentIntake.draft(fromFileURL: pngURL)))
        #expect(pngDraft.filename == "picture.png")
        #expect(pngDraft.mimeType == "image/png")
        #expect(pngDraft.data == pngData)

        let tiffData = try makeImageData(.tiff)
        let tiffURL = directory.appendingPathComponent("scan.tiff")
        try tiffData.write(to: tiffURL)
        let tiffDraft = try #require(draft(from: AttachmentIntake.draft(fromFileURL: tiffURL)))
        #expect(tiffDraft.filename == "scan.jpg")
        #expect(tiffDraft.mimeType == "image/jpeg")
        #expect(tiffDraft.data.starts(with: Data([0xFF, 0xD8, 0xFF])))
        #expect(tiffDraft.data != tiffData)

        let notesData = Data("hello".utf8)
        let notesURL = directory.appendingPathComponent("notes.txt")
        try notesData.write(to: notesURL)
        let notesDraft = try #require(draft(from: AttachmentIntake.draft(fromFileURL: notesURL)))
        #expect(notesDraft.filename == "notes.txt")
        #expect(notesDraft.mimeType == "text/plain")
        #expect(notesDraft.data == notesData)

        let pdfData = Data("%PDF-1.4\n".utf8)
        let pdfURL = directory.appendingPathComponent("doc.pdf")
        try pdfData.write(to: pdfURL)
        let pdfDraft = try #require(draft(from: AttachmentIntake.draft(fromFileURL: pdfURL)))
        #expect(pdfDraft.filename == "doc.pdf")
        #expect(pdfDraft.mimeType == "application/pdf")
        #expect(pdfDraft.data == pdfData)
    }

    @Test func fileDraftRejectsBadInputs() throws {
        let remote = try #require(URL(string: "https://example.com/a.png"))
        #expect(problem(from: AttachmentIntake.draft(fromFileURL: remote)) == .unreadable)

        let directory = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let emptyURL = directory.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        #expect(problem(from: AttachmentIntake.draft(fromFileURL: emptyURL)) == .empty)

        #expect(problem(from: AttachmentIntake.draft(fromFileURL: directory)) == .unreadable)

        let missingURL = directory.appendingPathComponent("missing.txt")
        #expect(problem(from: AttachmentIntake.draft(fromFileURL: missingURL)) == .unreadable)

        let largeURL = directory.appendingPathComponent("large.bin")
        try Data(repeating: 0, count: AttachmentDraft.maxBytes + 1).write(to: largeURL)
        #expect(problem(from: AttachmentIntake.draft(fromFileURL: largeURL)) == .tooLarge)
    }

    @Test func draftsPreserveOrderAndMixOutcomes() throws {
        let directory = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let pngURL = directory.appendingPathComponent("picture.png")
        try makeImageData(.png).write(to: pngURL)
        let textURL = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: textURL)
        let missingURL = directory.appendingPathComponent("missing.txt")

        let outcomes = AttachmentIntake.drafts(
            fromFileURLs: [pngURL, missingURL, textURL]
        )
        #expect(outcomes.count == 3)
        #expect(draft(from: outcomes[0])?.filename == "picture.png")
        #expect(problem(from: outcomes[1]) == .unreadable)
        #expect(draft(from: outcomes[2])?.filename == "notes.txt")
    }

    @Test func imageDataDraftHandlesSignaturesAndErrors() throws {
        let pngData = try makeImageData(.png)
        let pngDraft = try #require(draft(from: AttachmentIntake.draft(fromImageData: pngData)))
        #expect(pngDraft.filename == "Dropped image.png")
        #expect(pngDraft.mimeType == "image/png")
        #expect(pngDraft.data == pngData)

        let namedPNG = try #require(
            draft(from: AttachmentIntake.draft(fromImageData: pngData, name: "Shot"))
        )
        #expect(namedPNG.filename == "Shot.png")

        let jpegData = try makeImageData(.jpeg)
        let jpegDraft = try #require(
            draft(from: AttachmentIntake.draft(fromImageData: jpegData, name: "Shot"))
        )
        #expect(jpegDraft.filename == "Shot.jpg")
        #expect(jpegDraft.mimeType == "image/jpeg")
        #expect(jpegDraft.data == jpegData)

        let tiffData = try makeImageData(.tiff)
        let tiffDraft = try #require(
            draft(from: AttachmentIntake.draft(fromImageData: tiffData, name: "Scan"))
        )
        #expect(tiffDraft.filename == "Scan.jpg")
        #expect(tiffDraft.mimeType == "image/jpeg")
        #expect(tiffDraft.data.starts(with: Data([0xFF, 0xD8, 0xFF])))
        #expect(tiffDraft.data != tiffData)

        #expect(problem(from: AttachmentIntake.draft(fromImageData: Data())) == .empty)
        #expect(
            problem(from: AttachmentIntake.draft(fromImageData: Data([0x01, 0x02, 0x03, 0x04])))
                == .unreadable
        )

        var large = Data([0xFF, 0xD8, 0xFF])
        large.append(Data(repeating: 0, count: AttachmentDraft.maxBytes))
        #expect(problem(from: AttachmentIntake.draft(fromImageData: large)) == .tooLarge)
    }

    @Test func processHandlesBothPayloadKinds() throws {
        let pngData = try makeImageData(.png)
        let imageOutcomes = AttachmentIntake.process(
            .imageData(pngData, name: "Dropped image")
        )
        #expect(imageOutcomes.count == 1)
        let imageDraft = try #require(draft(from: imageOutcomes[0]))
        #expect(imageDraft.filename == "Dropped image.png")
        #expect(imageDraft.mimeType == "image/png")

        let directory = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let textData = Data("hello".utf8)
        let textURL = directory.appendingPathComponent("notes.txt")
        try textData.write(to: textURL)
        let fileOutcomes = AttachmentIntake.process(.fileURLs([textURL]))
        #expect(fileOutcomes.count == 1)
        let fileDraft = try #require(draft(from: fileOutcomes[0]))
        #expect(fileDraft.filename == "notes.txt")
        #expect(fileDraft.mimeType == "text/plain")
        #expect(fileDraft.data == textData)
    }

    @Test func stageAddsImageAndFileAndRemovesThem() throws {
        let directory = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let pngURL = directory.appendingPathComponent("picture.png")
        try makeImageData(.png).write(to: pngURL)
        let textURL = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: textURL)

        let model = ChatModel(chat: nil, service: FakeTapsService())
        let outcomes = AttachmentIntake.process(.fileURLs([pngURL, textURL]))
        AttachmentIntake.stage(outcomes, into: model)

        #expect(model.draftText.isEmpty)
        #expect(model.waitingAttachments.map(\.draft.filename) == ["picture.png", "notes.txt"])
        #expect(model.waitingAttachments.map(\.draft.mimeType) == ["image/png", "text/plain"])
        #expect(model.canSend)

        let firstID = try #require(model.waitingAttachments.first?.id)
        model.removeAttachment(id: firstID)
        #expect(model.waitingAttachments.map(\.draft.filename) == ["notes.txt"])
    }

    @Test func stageStopsAtAttachmentLimit() throws {
        let pngData = try makeImageData(.png)
        let outcomes = (0..<(ChatModel.maxAttachments + 1)).map { _ in
            AttachmentIntake.draft(fromImageData: pngData, name: "Photo")
        }
        let model = ChatModel(chat: nil, service: FakeTapsService())
        AttachmentIntake.stage(outcomes, into: model)

        #expect(model.waitingAttachments.count == ChatModel.maxAttachments)
        #expect(model.notice == .attachment(.tooMany))
    }

    @Test func stageReportsProblemOutcomes() {
        let problems: [AttachmentProblem] = [.tooLarge, .empty, .unreadable]
        for problem in problems {
            let model = ChatModel(chat: nil, service: FakeTapsService())
            let outcomes: [Result<AttachmentDraft, AttachmentProblem>] = [.failure(problem)]
            AttachmentIntake.stage(outcomes, into: model)
            #expect(model.notice == .attachment(problem))
            #expect(model.waitingAttachments.isEmpty)
            #expect(!model.canSend)
        }
    }
}

#if os(macOS)
@MainActor
private func outcomesForPastedURL(
    _ url: URL
) throws -> [Result<AttachmentDraft, AttachmentProblem>] {
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
        pasteboard.releaseGlobally()
    }
    _ = pasteboard.clearContents()
    _ = pasteboard.writeObjects([url as NSURL])
    let outcomes = MacPasteboardAttachment.extract(from: pasteboard)
    return try #require(outcomes)
}

@MainActor
struct MacPasteboardAttachmentTests {
    @Test func extractsPNGDataAsPastedImagePNG() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        let pngData = try makeImageData(.png)
        _ = pasteboard.clearContents()
        _ = pasteboard.setData(pngData, forType: .png)

        let outcomes = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        #expect(outcomes.count == 1)
        let extracted = try #require(draft(from: outcomes[0]))
        #expect(extracted.filename == "Pasted image.png")
        #expect(extracted.mimeType == "image/png")
        #expect(extracted.data == pngData)
    }

    @Test func extractsJPEGDataAsPastedImageJPG() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        let jpegData = try makeImageData(.jpeg)
        _ = pasteboard.clearContents()
        _ = pasteboard.setData(
            jpegData,
            forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        )

        let outcomes = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        #expect(outcomes.count == 1)
        let extracted = try #require(draft(from: outcomes[0]))
        #expect(extracted.filename == "Pasted image.jpg")
        #expect(extracted.mimeType == "image/jpeg")
        #expect(extracted.data == jpegData)
    }

    @Test func reencodesTIFFDataAsPastedImageJPG() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        let tiffData = try makeImageData(.tiff)
        _ = pasteboard.clearContents()
        _ = pasteboard.setData(tiffData, forType: .tiff)

        let outcomes = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        #expect(outcomes.count == 1)
        let extracted = try #require(draft(from: outcomes[0]))
        #expect(extracted.filename == "Pasted image.jpg")
        #expect(extracted.mimeType == "image/jpeg")
        #expect(extracted.data.starts(with: Data([0xFF, 0xD8, 0xFF])))
        #expect(extracted.data != tiffData)
    }

    @Test func prefersPNGOverTIFF() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        let pngData = try makeImageData(.png)
        let tiffData = try makeImageData(.tiff)
        _ = pasteboard.clearContents()
        _ = pasteboard.declareTypes([.png, .tiff], owner: nil)
        _ = pasteboard.setData(tiffData, forType: .tiff)
        _ = pasteboard.setData(pngData, forType: .png)

        let outcomes = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        #expect(outcomes.count == 1)
        let extracted = try #require(draft(from: outcomes[0]))
        #expect(extracted.filename == "Pasted image.png")
        #expect(extracted.mimeType == "image/png")
        #expect(extracted.data == pngData)
    }

    @Test func preservesPlainTextPasteAloneAndWithTIFF() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        _ = pasteboard.clearContents()
        _ = pasteboard.setString("hello", forType: .string)
        #expect(MacPasteboardAttachment.readPayload(from: pasteboard) == nil)
        #expect(MacPasteboardAttachment.extract(from: pasteboard) == nil)

        let tiffData = try makeImageData(.tiff)
        _ = pasteboard.clearContents()
        _ = pasteboard.declareTypes([.tiff, .string], owner: nil)
        _ = pasteboard.setData(tiffData, forType: .tiff)
        _ = pasteboard.setString("hello", forType: .string)
        #expect(MacPasteboardAttachment.readPayload(from: pasteboard) == nil)
        #expect(MacPasteboardAttachment.extract(from: pasteboard) == nil)
    }

    @Test func emptyPasteboardReturnsNil() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        _ = pasteboard.clearContents()
        #expect(MacPasteboardAttachment.readPayload(from: pasteboard) == nil)
        #expect(MacPasteboardAttachment.extract(from: pasteboard) == nil)
    }

    @Test func reportsCorruptAndOversizedImageData() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        _ = pasteboard.clearContents()
        _ = pasteboard.setData(Data([0x01, 0x02, 0x03, 0x04]), forType: .png)

        let corrupt = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        #expect(corrupt.count == 1)
        #expect(problem(from: corrupt[0]) == .unreadable)

        var large = Data([0xFF, 0xD8, 0xFF])
        large.append(Data(repeating: 0, count: AttachmentDraft.maxBytes))
        _ = pasteboard.clearContents()
        _ = pasteboard.setData(large, forType: .png)

        let oversized = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        #expect(oversized.count == 1)
        #expect(problem(from: oversized[0]) == .tooLarge)
    }

    @Test func extractsCopiedFileURLs() throws {
        let directory = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let pngData = try makeImageData(.png)
        let pngURL = directory.appendingPathComponent("picture.png")
        try pngData.write(to: pngURL)
        let pngOutcomes = try outcomesForPastedURL(pngURL)
        #expect(pngOutcomes.count == 1)
        let pngDraft = try #require(draft(from: pngOutcomes[0]))
        #expect(pngDraft.filename == "picture.png")
        #expect(pngDraft.mimeType == "image/png")
        #expect(pngDraft.data == pngData)

        let textData = Data("hello".utf8)
        let textURL = directory.appendingPathComponent("notes.txt")
        try textData.write(to: textURL)
        let textOutcomes = try outcomesForPastedURL(textURL)
        #expect(textOutcomes.count == 1)
        let textDraft = try #require(draft(from: textOutcomes[0]))
        #expect(textDraft.filename == "notes.txt")
        #expect(textDraft.mimeType == "text/plain")
        #expect(textDraft.data == textData)

        let emptyURL = directory.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        let emptyOutcomes = try outcomesForPastedURL(emptyURL)
        #expect(emptyOutcomes.count == 1)
        #expect(problem(from: emptyOutcomes[0]) == .empty)

        let folderURL = directory.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folderURL,
            withIntermediateDirectories: true
        )
        let folderOutcomes = try outcomesForPastedURL(folderURL)
        #expect(folderOutcomes.count == 1)
        #expect(problem(from: folderOutcomes[0]) == .unreadable)
    }

    @Test func extractedPasteboardStagesIntoModel() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
        }
        let pngData = try makeImageData(.png)
        _ = pasteboard.clearContents()
        _ = pasteboard.setData(pngData, forType: .png)

        let outcomes = try #require(MacPasteboardAttachment.extract(from: pasteboard))
        let model = ChatModel(chat: nil, service: FakeTapsService())
        AttachmentIntake.stage(outcomes, into: model)

        #expect(model.waitingAttachments.map(\.draft.filename) == ["Pasted image.png"])
        #expect(model.waitingAttachments.map(\.draft.mimeType) == ["image/png"])
        #expect(model.canSend)
    }
}
#endif
