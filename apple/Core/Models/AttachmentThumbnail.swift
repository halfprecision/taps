import CoreGraphics
import Foundation
import ImageIO

public enum AttachmentThumbnail {
    public static func make(data: Data, maxPixel: Int) -> CGImage? {
        guard maxPixel > 0, !data.isEmpty else {
            return nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
