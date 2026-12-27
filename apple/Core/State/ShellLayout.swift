import CoreGraphics
import Foundation

public enum Device: Equatable, Sendable {
    case phone
    case pad
    case mac
}

public enum ShellLayout: Equatable, Sendable {
    case phone
    case wide

    public static func resolve(device: Device, size: CGSize) -> ShellLayout {
        switch device {
        case .phone:
            return .phone
        case .mac:
            return .wide
        case .pad:
            if size.width >= 900 && size.width > size.height {
                return .wide
            }
            return .phone
        }
    }
}

/// Pure layout of the four bottom tabs: where each pill sits and which tab is
/// nearest to a drag position.
public struct TabBarGeometry: Equatable, Sendable {
    public let width: CGFloat
    public let spacing: CGFloat
    public let centers: [CGFloat]

    public init(width: CGFloat) {
        let safeWidth = max(0, width)
        let count = AppSection.allCases.count
        self.width = safeWidth
        let even = CGFloat(count) > 0 ? safeWidth / CGFloat(count) : 0
        let spacing = min(Metrics.tabSpacing, even)
        self.spacing = spacing
        let first = safeWidth / 2 - spacing * CGFloat(count - 1) / 2
        var centers: [CGFloat] = []
        for index in 0..<count {
            centers.append(first + spacing * CGFloat(index))
        }
        self.centers = centers
    }

    public func pillRange(for section: AppSection) -> ClosedRange<CGFloat> {
        let center = centerX(for: section)
        let half = Metrics.tabPillWidth / 2
        return (center - half)...(center + half)
    }

    public func centerX(for section: AppSection) -> CGFloat {
        guard let index = AppSection.allCases.firstIndex(of: section),
              centers.indices.contains(index) else {
            return width / 2
        }
        return centers[index]
    }

    public func nearestSection(to x: CGFloat) -> AppSection {
        let sections = AppSection.allCases
        guard let first = centers.first, !centers.isEmpty else {
            return .chat
        }
        var bestIndex = 0
        var bestDistance = abs(x - first)
        for index in 1..<centers.count {
            let distance = abs(x - centers[index])
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return sections.indices.contains(bestIndex) ? sections[bestIndex] : .chat
    }

    /// Continuous tab position for a horizontal point in the tab bar
    /// (0 for the first tab, 1 for the second, etc.).
    public func progress(for x: CGFloat) -> CGFloat {
        guard let first = centers.first, centers.count > 1, spacing > 0 else {
            return 0
        }
        return (x - first) / spacing
    }
}
