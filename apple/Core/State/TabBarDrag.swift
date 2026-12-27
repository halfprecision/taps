import CoreGraphics

/// Pure state for dragging the tab bar pill.
public struct TabBarDrag: Equatable, Sendable {
    public let geometry: TabBarGeometry
    public private(set) var center: CGFloat
    public private(set) var hovered: AppSection
    private let grabOffset: CGFloat

    public init(geometry: TabBarGeometry, section: AppSection, startX: CGFloat) {
        self.geometry = geometry
        let sectionCenter = geometry.centerX(for: section)
        self.center = sectionCenter
        self.hovered = section
        if geometry.pillRange(for: section).contains(startX) {
            self.grabOffset = startX - sectionCenter
        } else {
            self.grabOffset = 0
        }
    }

    public mutating func move(to x: CGFloat) {
        let raw = x - grabOffset
        let limit = Metrics.tabRubberBand
        guard let first = geometry.centers.first,
              let last = geometry.centers.last else {
            center = raw
            updateHovered()
            return
        }
        if raw < first {
            center = first - rubberBand(first - raw, limit: limit)
        } else if raw > last {
            center = last + rubberBand(raw - last, limit: limit)
        } else {
            center = raw
        }
        updateHovered()
    }

    public var progress: CGFloat {
        geometry.progress(for: center)
    }

    /// Horizontal offset for a side-by-side strip of tab pages of width `pageWidth`.
    public static func contentOffset(
        progress: CGFloat,
        pageWidth: CGFloat,
        sectionCount: Int = AppSection.allCases.count
    ) -> CGFloat {
        guard pageWidth > 0, sectionCount > 1 else {
            return 0
        }
        let maxProgress = CGFloat(sectionCount - 1)
        let overscrollLimit = min(pageWidth * 0.15, Metrics.tabPageOverscroll)
        if progress < 0 {
            let overscroll = -progress * pageWidth
            return rubberBand(overscroll, limit: overscrollLimit)
        }
        if progress > maxProgress {
            let overscroll = (progress - maxProgress) * pageWidth
            return -maxProgress * pageWidth - rubberBand(overscroll, limit: overscrollLimit)
        }
        return -progress * pageWidth
    }

    private mutating func updateHovered() {
        let nearest = geometry.nearestSection(to: center)
        guard nearest != hovered else {
            return
        }
        let currentDistance = abs(center - geometry.centerX(for: hovered))
        let newDistance = abs(center - geometry.centerX(for: nearest))
        if currentDistance - newDistance > 8 {
            hovered = nearest
        }
    }
}

/// Maps a distance past an edge to a bounded, easing pull.
public func rubberBand(_ distance: CGFloat, limit: CGFloat) -> CGFloat {
    guard distance > 0, limit > 0 else {
        return 0
    }
    return limit * (1 - 1 / (distance * 0.55 / limit + 1))
}
