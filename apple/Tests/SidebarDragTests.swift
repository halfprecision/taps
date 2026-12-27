import CoreGraphics
import Testing
@testable import TapsCore

struct SidebarDragTests {
    private let width: CGFloat = 402

    @Test func directionMustMatchTheSidebarState() {
        let right = CGSize(width: 200, height: 10)
        let left = CGSize(width: -200, height: 10)
        #expect(SidebarDrag.shouldBegin(isOpen: false, startX: 20, velocity: right))
        #expect(!SidebarDrag.shouldBegin(isOpen: false, startX: 20, velocity: left))
        #expect(SidebarDrag.shouldBegin(isOpen: true, startX: 200, velocity: left))
        #expect(!SidebarDrag.shouldBegin(isOpen: true, startX: 200, velocity: right))
        #expect(!SidebarDrag.shouldBegin(isOpen: false, startX: 20, velocity: .zero))
        #expect(!SidebarDrag.shouldBegin(isOpen: true, startX: 20, velocity: .zero))
    }

    @Test func verticalGesturesAreRefused() {
        #expect(!SidebarDrag.shouldBegin(
            isOpen: false,
            startX: 10,
            velocity: CGSize(width: 0, height: 500)
        ))
        #expect(!SidebarDrag.shouldBegin(
            isOpen: true,
            startX: 10,
            velocity: CGSize(width: 0, height: -500)
        ))
        #expect(!SidebarDrag.shouldBegin(
            isOpen: false,
            startX: 10,
            velocity: CGSize(width: 10, height: 100)
        ))
    }

    @Test func edgeAllowsMoreVerticalDriftThanInterior() {
        let velocity = CGSize(width: 10, height: 8)
        #expect(SidebarDrag.shouldBegin(isOpen: false, startX: 30, velocity: velocity))
        #expect(!SidebarDrag.shouldBegin(isOpen: false, startX: 31, velocity: velocity))
        let openEdge = CGSize(width: -10, height: 8)
        #expect(!SidebarDrag.shouldBegin(isOpen: true, startX: 20, velocity: openEdge))
        let equal = CGSize(width: 10, height: 10)
        #expect(!SidebarDrag.shouldBegin(isOpen: false, startX: 10, velocity: equal))
    }

    @Test func clampedTranslationsStayOnTheCorrectSide() {
        #expect(SidebarDrag.clamped(translation: -50, width: width, isOpen: false) == 0)
        #expect(SidebarDrag.clamped(translation: 100, width: width, isOpen: false) == 100)
        #expect(SidebarDrag.clamped(translation: 500, width: width, isOpen: false) == width)
        #expect(SidebarDrag.clamped(translation: 50, width: width, isOpen: true) == 0)
        #expect(SidebarDrag.clamped(translation: -100, width: width, isOpen: true) == -100)
        #expect(SidebarDrag.clamped(translation: -500, width: width, isOpen: true) == -width)
        #expect(SidebarDrag.clamped(translation: 100, width: 0, isOpen: false) == 0)
        #expect(SidebarDrag.clamped(translation: -100, width: 0, isOpen: true) == 0)
        #expect(SidebarDrag.clamped(translation: 100, width: -10, isOpen: false) == 0)
    }

    @Test func slowReleaseDecidesByPosition() {
        #expect(!SidebarDrag.endsOpen(
            isOpen: false,
            translation: width * 0.4,
            velocity: 0,
            width: width
        ))
        #expect(SidebarDrag.endsOpen(
            isOpen: false,
            translation: width * 0.4 + 1,
            velocity: 0,
            width: width
        ))
        #expect(!SidebarDrag.endsOpen(
            isOpen: true,
            translation: -width * 0.4,
            velocity: 0,
            width: width
        ))
        #expect(SidebarDrag.endsOpen(
            isOpen: true,
            translation: -width * 0.4 + 1,
            velocity: 0,
            width: width
        ))
    }

    @Test func flickOpensAndCloses() {
        #expect(SidebarDrag.endsOpen(
            isOpen: false,
            translation: 20,
            velocity: 1_800,
            width: width
        ))
        #expect(!SidebarDrag.endsOpen(
            isOpen: true,
            translation: -20,
            velocity: -1_800,
            width: width
        ))
    }

    @Test func flickBackStaysOnTheCurrentSide() {
        #expect(SidebarDrag.endsOpen(
            isOpen: true,
            translation: -150,
            velocity: 2_000,
            width: width
        ))
        #expect(!SidebarDrag.endsOpen(
            isOpen: false,
            translation: 150,
            velocity: -2_000,
            width: width
        ))
    }

    @Test func zeroWidthKeepsTheCurrentState() {
        #expect(SidebarDrag.endsOpen(
            isOpen: true,
            translation: 100,
            velocity: 100,
            width: 0
        ))
        #expect(!SidebarDrag.endsOpen(
            isOpen: false,
            translation: -100,
            velocity: -100,
            width: 0
        ))
        #expect(SidebarDrag.clamped(translation: 100, width: 0, isOpen: false) == 0)
    }
}
