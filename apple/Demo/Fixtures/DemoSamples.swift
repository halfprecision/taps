import CoreGraphics
import Foundation
import ImageIO
import TapsCore
import UniformTypeIdentifiers

enum DemoSampleKind: String, Equatable, Sendable {
    case photo
    case file
}

struct DemoSampleAttachment: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let kind: DemoSampleKind
    let draft: AttachmentDraft
}

enum DemoSamples {
    static let backupText = "Backup check\nAll four volumes finished at 02:14.\nThe photo volume grew by 38 GB.\n"
    static let backupFilename = "backup.txt"

    static func photos() -> [DemoSampleAttachment] {
        [
            DemoSampleAttachment(
                id: "sample-backup-flow",
                title: "Backup flow",
                subtitle: "Diagram, 480 × 360",
                kind: .photo,
                draft: AttachmentDraft(
                    filename: "backup-flow.png",
                    mimeType: "image/png",
                    data: diagramData(style: 0)
                )
            ),
            DemoSampleAttachment(
                id: "sample-storage-boxes",
                title: "Storage boxes",
                subtitle: "Diagram, 480 × 360",
                kind: .photo,
                draft: AttachmentDraft(
                    filename: "storage-boxes.png",
                    mimeType: "image/png",
                    data: diagramData(style: 1)
                )
            ),
        ]
    }

    static func files() -> [DemoSampleAttachment] {
        [
            DemoSampleAttachment(
                id: "sample-backup-file",
                title: backupFilename,
                subtitle: "Plain text sample",
                kind: .file,
                draft: AttachmentDraft(
                    filename: backupFilename,
                    mimeType: "text/plain",
                    data: Data(backupText.utf8)
                )
            ),
        ]
    }

    static func all() -> [DemoSampleAttachment] {
        photos() + files()
    }

    static func oversizedFile() -> AttachmentDraft {
        AttachmentDraft(
            filename: "oversized-backup.bin",
            mimeType: "application/octet-stream",
            data: Data(count: AttachmentDraft.maxBytes + 1)
        )
    }

    private static func diagramData(style: Int) -> Data {
        if let rendered = renderDiagram(style: style) {
            return rendered
        }
        return fallbackPNG(style: style)
    }

    private static func renderDiagram(style: Int) -> Data? {
        let width = 480
        let height = 360
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        setFill(context, 0.97, 0.97, 0.975)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if style == 0 {
            drawBackupFlow(in: context)
        } else {
            drawStorageBoxes(in: context)
        }
        guard let image = context.makeImage() else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        let data = output as Data
        return data.isEmpty ? nil : data
    }

    private static func drawBackupFlow(in context: CGContext) {
        setFill(context, 0.72, 0.8, 0.88)
        context.addRect(CGRect(x: 36, y: 150, width: 112, height: 72))
        context.fillPath()
        setFill(context, 0.8, 0.84, 0.88)
        context.addRect(CGRect(x: 184, y: 214, width: 112, height: 56))
        context.fillPath()
        context.addRect(CGRect(x: 184, y: 136, width: 112, height: 56))
        context.fillPath()
        context.addRect(CGRect(x: 184, y: 58, width: 112, height: 56))
        context.fillPath()
        setFill(context, 0.62, 0.72, 0.82)
        context.addEllipse(in: CGRect(x: 340, y: 120, width: 96, height: 96))
        context.fillPath()
        setStroke(context, 0.25, 0.3, 0.36)
        context.setLineWidth(3)
        context.move(to: CGPoint(x: 148, y: 186))
        context.addLine(to: CGPoint(x: 184, y: 186))
        context.strokePath()
        context.move(to: CGPoint(x: 296, y: 242))
        context.addLine(to: CGPoint(x: 340, y: 186))
        context.move(to: CGPoint(x: 296, y: 164))
        context.addLine(to: CGPoint(x: 340, y: 168))
        context.move(to: CGPoint(x: 296, y: 86))
        context.addLine(to: CGPoint(x: 340, y: 150))
        context.strokePath()
        setFill(context, 0.55, 0.66, 0.76)
        context.addEllipse(in: CGRect(x: 368, y: 148, width: 40, height: 40))
        context.fillPath()
    }

    private static func drawStorageBoxes(in context: CGContext) {
        let baseline: CGFloat = 72
        let heights: [CGFloat] = [118, 164, 202]
        let fills: [(CGFloat, CGFloat, CGFloat)] = [
            (0.72, 0.8, 0.86),
            (0.66, 0.76, 0.84),
            (0.6, 0.7, 0.8),
        ]
        for index in 0..<3 {
            let x = CGFloat(52 + index * 132)
            let height = heights[index]
            setFill(context, fills[index].0, fills[index].1, fills[index].2)
            context.addRect(CGRect(x: x, y: baseline, width: 96, height: height))
            context.fillPath()
            setStroke(context, 0.26, 0.32, 0.38)
            context.setLineWidth(3)
            context.addRect(CGRect(x: x, y: baseline, width: 96, height: height))
            context.strokePath()
        }
        setFill(context, 0.3, 0.36, 0.42)
        context.addRect(CGRect(x: 36, y: baseline - 6, width: 408, height: 4))
        context.fillPath()
        setFill(context, 0.5, 0.58, 0.66)
        context.addEllipse(in: CGRect(x: 356, y: 292, width: 48, height: 48))
        context.fillPath()
    }


    private static func setFill(
        _ context: CGContext,
        _ r: CGFloat,
        _ g: CGFloat,
        _ b: CGFloat
    ) {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let color = CGColor(colorSpace: space, components: [r, g, b, 1]) else {
            return
        }
        context.setFillColor(color)
    }

    private static func setStroke(
        _ context: CGContext,
        _ r: CGFloat,
        _ g: CGFloat,
        _ b: CGFloat
    ) {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let color = CGColor(colorSpace: space, components: [r, g, b, 1]) else {
            return
        }
        context.setStrokeColor(color)
    }

    private static func fallbackPNG(style: Int) -> Data {
        // The local check target has no ImageIO renderer; keep valid image bytes.
        let encoded = style == 0
            ? "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOo6FkAAAMkAaWqdVhVAAAAAElFTkSuQmCC"
            : "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPYsu8EAARkAjuX0xT7AAAAAElFTkSuQmCC"
        return Data(base64Encoded: encoded) ?? Data()
    }
}
