import CoreGraphics
import Foundation
import TapsCore

struct TabSlide: Equatable, Sendable {
    let barWidth: CGFloat
    let cellWidth: CGFloat
    let centers: [CGFloat]
    let normalizedCenters: [CGFloat]
    private(set) var center: CGFloat
    private(set) var hovered: RootTab
    private(set) var ticks: Int = 0
    private let grabOffset: CGFloat

    init(barWidth: CGFloat, tab: RootTab = .chat, startX: CGFloat) {
        let width = max(0, barWidth)
        self.barWidth = width
        let count = RootTab.allCases.count
        let cell = width / CGFloat(count)
        self.cellWidth = cell
        let computed = (0..<count).map { index in
            cell * (CGFloat(index) + 0.5)
        }
        self.centers = computed
        self.normalizedCenters = width > 0
            ? computed.map { $0 / width }
            : computed.map { _ in 0 }
        let index = Self.index(of: tab)
        let startCenter = computed.indices.contains(index) ? computed[index] : width / 2
        self.center = startCenter
        self.hovered = tab
        let halfPill = max(0, cell / 2 - Insets.tabSelection)
        if abs(startX - startCenter) <= halfPill {
            self.grabOffset = startX - startCenter
        } else {
            self.grabOffset = 0
        }
    }

    static func index(of tab: RootTab) -> Int {
        RootTab.allCases.firstIndex(of: tab) ?? 0
    }

    static func tab(at index: Int) -> RootTab {
        let tabs = RootTab.allCases
        guard tabs.indices.contains(index) else {
            return .chat
        }
        return tabs[index]
    }

    static func centerX(for tab: RootTab, barWidth: CGFloat) -> CGFloat {
        let width = max(0, barWidth)
        let count = RootTab.allCases.count
        let cell = width / CGFloat(count)
        let index = Self.index(of: tab)
        return cell * (CGFloat(index) + 0.5)
    }

    init(
        caughtCenter: CGFloat,
        barWidth: CGFloat,
        selected: RootTab,
        startX: CGFloat
    ) {
        let width = max(0, barWidth)
        let count = RootTab.allCases.count
        let cell = width / CGFloat(count)
        self.barWidth = width
        self.cellWidth = cell
        let computed = (0..<count).map { index in
            cell * (CGFloat(index) + 0.5)
        }
        self.centers = computed
        self.normalizedCenters = width > 0
            ? computed.map { $0 / width }
            : computed.map { _ in 0 }
        self.center = caughtCenter
        self.hovered = selected
        let halfPill = max(0, cell / 2 - Insets.tabSelection)
        if abs(startX - caughtCenter) <= halfPill {
            self.grabOffset = startX - caughtCenter
        } else {
            self.grabOffset = 0
        }
        updateHovered()
    }

    func centerX(for tab: RootTab) -> CGFloat {
        let index = Self.index(of: tab)
        guard centers.indices.contains(index) else {
            return barWidth / 2
        }
        return centers[index]
    }

    func pillRange(for tab: RootTab) -> ClosedRange<CGFloat> {
        let center = centerX(for: tab)
        let half = max(0, cellWidth / 2 - Insets.tabSelection)
        return (center - half)...(center + half)
    }

    mutating func move(to x: CGFloat) {
        let raw = x - grabOffset
        guard let first = centers.first, let last = centers.last else {
            center = raw
            return
        }
        if raw < first {
            center = first - rubberBand(first - raw, limit: GeometryTokens.tabSlideGive)
        } else if raw > last {
            center = last + rubberBand(raw - last, limit: GeometryTokens.tabSlideGive)
        } else {
            center = raw
        }
        updateHovered()
    }

    var progress: CGFloat {
        guard let first = centers.first, centers.count > 1, cellWidth > 0 else {
            return 0
        }
        return (center - first) / cellWidth
    }

    static func contentOffset(
        progress: CGFloat,
        pageWidth: CGFloat,
        isRightToLeft: Bool = false
    ) -> CGFloat {
        guard pageWidth > 0 else {
            return 0
        }
        let maxProgress = CGFloat(RootTab.allCases.count - 1)
        if isRightToLeft {
            if progress < 0 {
                return rubberBand(-progress * pageWidth, limit: GeometryTokens.tabSlideGive)
            }
            if progress > maxProgress {
                return maxProgress * pageWidth
                    - rubberBand((progress - maxProgress) * pageWidth, limit: GeometryTokens.tabSlideGive)
            }
            return progress * pageWidth
        }
        if progress < 0 {
            return rubberBand(-progress * pageWidth, limit: GeometryTokens.tabSlideGive)
        }
        if progress > maxProgress {
            return -maxProgress * pageWidth
                - rubberBand((progress - maxProgress) * pageWidth, limit: GeometryTokens.tabSlideGive)
        }
        return -progress * pageWidth
    }

    private mutating func updateHovered() {
        guard !centers.isEmpty else {
            return
        }
        var bestIndex = 0
        var bestDistance = abs(center - centers[0])
        for index in 1..<centers.count {
            let distance = abs(center - centers[index])
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        let nearest = Self.tab(at: bestIndex)
        guard nearest != hovered else {
            return
        }
        let currentDistance = abs(center - centerX(for: hovered))
        let newDistance = abs(center - centerX(for: nearest))
        if currentDistance - newDistance > GeometryTokens.tabSlideDeadband {
            hovered = nearest
            ticks += 1
        }
    }
}
