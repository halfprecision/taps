import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TapsCore

private enum ThumbnailTestError: Error {
    case failed
}

private func makePNGData(width: Int, height: Int) throws -> Data {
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
        throw ThumbnailTestError.failed
    }
    context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else {
        throw ThumbnailTestError.failed
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        output as CFMutableData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw ThumbnailTestError.failed
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw ThumbnailTestError.failed
    }
    return output as Data
}

struct AttachmentThumbnailTests {
    @Test func downsamplesToTheRequestedMaximum() throws {
        let data = try makePNGData(width: 100, height: 50)
        let image = try #require(AttachmentThumbnail.make(data: data, maxPixel: 30))
        #expect(abs(max(image.width, image.height) - 30) <= 1)
        #expect(abs(Double(image.width) / Double(image.height) - 2) < 0.1)
    }

    @Test func keepsSmallImagesAndRejectsBadInput() throws {
        let data = try makePNGData(width: 20, height: 10)
        let image = try #require(AttachmentThumbnail.make(data: data, maxPixel: 200))
        #expect(image.width == 20)
        #expect(image.height == 10)

        #expect(AttachmentThumbnail.make(data: Data(), maxPixel: 30) == nil)
        #expect(AttachmentThumbnail.make(data: Data([1, 2, 3]), maxPixel: 30) == nil)
        #expect(AttachmentThumbnail.make(data: data, maxPixel: 0) == nil)
    }
}
