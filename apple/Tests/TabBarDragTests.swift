import CoreGraphics
import Testing
@testable import TapsCore

struct TabBarDragTests {
    private let geometry = TabBarGeometry(width: 402)

    @Test func grabOffsetIsKeptForTheWholeDrag() {
        var drag = TabBarDrag(geometry: geometry, section: .chat, startX: 100)
        #expect(drag.center == 81)
        #expect(drag.hovered == .chat)
        drag.move(to: 100)
        #expect(close(drag.center, 81))
        drag.move(to: 150)
        #expect(close(drag.center, 131))
        drag.move(to: 200)
        #expect(close(drag.center, 181))
    }

    @Test func startingAwayFromThePillBringsThePillToTheFinger() {
        var drag = TabBarDrag(geometry: geometry, section: .chat, startX: 300)
        #expect(drag.center == 81)
        #expect(drag.hovered == .chat)
        drag.move(to: 300)
        #expect(close(drag.center, 300))
        #expect(drag.hovered == .connectors)
    }

    @Test func trackingAcrossAllFourTabsIsExactWithHoveredSequence() {
        var drag = TabBarDrag(geometry: geometry, section: .chat, startX: 81)
        let samples: [(CGFloat, AppSection)] = [
            (81, .chat),
            (120, .chat),
            (126, .tasks),
            (161, .tasks),
            (200, .tasks),
            (206, .pages),
            (241, .pages),
            (286, .connectors),
            (321, .connectors),
        ]
        for (x, expected) in samples {
            drag.move(to: x)
            #expect(close(drag.center, x))
            #expect(drag.hovered == expected)
        }
    }

    @Test func hysteresisHoldsAtBothMidpoints() {
        var right = TabBarDrag(geometry: geometry, section: .chat, startX: 81)
        right.move(to: 125)
        #expect(right.hovered == .chat)
        right.move(to: 126)
        #expect(right.hovered == .tasks)
        right.move(to: 125)
        #expect(right.hovered == .tasks)
        right.move(to: 117)
        #expect(right.hovered == .tasks)
        right.move(to: 116)
        #expect(right.hovered == .chat)

        var left = TabBarDrag(geometry: geometry, section: .connectors, startX: 321)
        left.move(to: 277)
        #expect(left.hovered == .connectors)
        left.move(to: 276)
        #expect(left.hovered == .pages)
        left.move(to: 285)
        #expect(left.hovered == .pages)
        left.move(to: 286)
        #expect(left.hovered == .connectors)
    }

    @Test func multiTabJumpsStillWork() {
        var drag = TabBarDrag(geometry: geometry, section: .chat, startX: 81)
        drag.move(to: 300)
        #expect(drag.hovered == .connectors)
        drag.move(to: 160)
        #expect(drag.hovered == .tasks)
        drag.move(to: 82)
        #expect(drag.hovered == .chat)
    }

    @Test func rubberBandIsBoundedAndMonotonicAtBothEnds() {
        var left = TabBarDrag(geometry: geometry, section: .chat, startX: 81)
        var previous = -CGFloat.greatestFiniteMagnitude
        let leftSamples: [CGFloat] = [-1_000, -500, -100, 0, 40, 80]
        for x in leftSamples {
            left.move(to: x)
            #expect(left.center > 81 - Metrics.tabRubberBand)
            #expect(left.center < 81)
            #expect(left.center > previous)
            previous = left.center
            #expect(left.hovered == .chat)
        }

        var right = TabBarDrag(geometry: geometry, section: .connectors, startX: 321)
        previous = -CGFloat.greatestFiniteMagnitude
        let rightSamples: [CGFloat] = [322, 400, 500, 1_000, 10_000]
        for x in rightSamples {
            right.move(to: x)
            #expect(right.center > 321)
            #expect(right.center < 321 + Metrics.tabRubberBand)
            #expect(right.center > previous)
            previous = right.center
            #expect(right.hovered == .connectors)
        }

        #expect(rubberBand(0, limit: 24) == 0)
        #expect(rubberBand(-5, limit: 24) == 0)
        #expect(rubberBand(10, limit: 0) == 0)
        #expect(rubberBand(10, limit: -1) == 0)
        let expected: CGFloat = 24 * (1 - 1 / (10 * 0.55 / 24 + 1))
        #expect(close(rubberBand(10, limit: 24), expected))
    }

    @Test func narrowWidthTracksBetweenTheOuterCentres() {
        let narrow = TabBarGeometry(width: 200)
        var drag = TabBarDrag(geometry: narrow, section: .chat, startX: 25)
        #expect(drag.center == 25)
        #expect(drag.hovered == .chat)
        drag.move(to: 130)
        #expect(close(drag.center, 130))
        #expect(drag.hovered == .pages)
        drag.move(to: 170)
        #expect(close(drag.center, 170))
        #expect(drag.hovered == .connectors)
        drag.move(to: 10)
        #expect(drag.center > 25 - Metrics.tabRubberBand)
        #expect(drag.center < 25)
        #expect(drag.hovered == .chat)
    }

    @Test func zeroWidthIsSafe() {
        let empty = TabBarGeometry(width: 0)
        var drag = TabBarDrag(geometry: empty, section: .chat, startX: 0)
        #expect(drag.center == 0)
        #expect(drag.hovered == .chat)
        drag.move(to: 50)
        #expect(drag.center > 0)
        #expect(drag.center < Metrics.tabRubberBand)
        #expect(drag.hovered == .chat)

        var back = TabBarDrag(geometry: empty, section: .pages, startX: 0)
        #expect(back.center == 0)
        #expect(back.hovered == .pages)
        back.move(to: -50)
        #expect(back.center < 0)
        #expect(back.center > -Metrics.tabRubberBand)
        #expect(back.hovered == .pages)
    }

    private func close(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) < 0.000_001
    }
}
