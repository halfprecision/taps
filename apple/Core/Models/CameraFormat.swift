import CoreGraphics

public enum CameraFormat: CaseIterable, Equatable, Sendable {
    case fourThree
    case square
    case sixteenNine

    public var next: CameraFormat {
        switch self {
        case .fourThree:
            return .square
        case .square:
            return .sixteenNine
        case .sixteenNine:
            return .fourThree
        }
    }

    public var title: String {
        switch self {
        case .fourThree:
            return "4:3"
        case .square:
            return "square"
        case .sixteenNine:
            return "16:9"
        }
    }

    /// The centred crop inside an already oriented picture.
    public func cropRect(width: CGFloat, height: CGFloat) -> CGRect {
        guard width > 0, height > 0 else {
            return .zero
        }
        let landscapeRatio: CGFloat
        switch self {
        case .fourThree:
            landscapeRatio = 4.0 / 3.0
        case .square:
            landscapeRatio = 1
        case .sixteenNine:
            landscapeRatio = 16.0 / 9.0
        }
        let ratio = height >= width ? 1 / landscapeRatio : landscapeRatio
        let current = width / height
        if current > ratio {
            let cropWidth = height * ratio
            return CGRect(
                x: (width - cropWidth) / 2,
                y: 0,
                width: cropWidth,
                height: height
            )
        }
        if current < ratio {
            let cropHeight = width / ratio
            return CGRect(
                x: 0,
                y: (height - cropHeight) / 2,
                width: width,
                height: cropHeight
            )
        }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }
}
