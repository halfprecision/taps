import CoreGraphics
import Foundation
import Testing
import TapsCore

@Suite("Gestures, tabs and motion")
@MainActor
struct GestureTests {
    @Test func ninePrioritiesInOrder() {
        let all = GestureContext(
            hasPresentation: true,
            startsOnTabBar: true,
            startsInFocusedEditor: true,
            startsOnSelectedText: true,
            startsInHorizontalScroller: true,
            hasOpenRow: true,
            isInnerPage: true,
            isDrawerOpen: true,
            startsOnRow: true,
            startX: 10,
            velocity: CGSize(width: 200, height: 0),
            isTap: true
        )
        #expect(GestureArbiter.owner(all) == .presentation)

        var context = all
        context.hasPresentation = false
        #expect(GestureArbiter.owner(context) == .tabSliding)

        context.startsOnTabBar = false
        #expect(GestureArbiter.owner(context) == .textEditing)
        context.startsInFocusedEditor = false
        #expect(GestureArbiter.owner(context) == .textEditing)
        context.startsOnSelectedText = false
        #expect(GestureArbiter.owner(context) == .horizontalScroll)

        context.startsInHorizontalScroller = false
        #expect(GestureArbiter.owner(context) == .closeRow)
        context.isTap = false
        context.velocity = CGSize(width: 50, height: 0)
        #expect(GestureArbiter.owner(context) == .closeRow)
        context.hasOpenRow = false
        context.isInnerPage = false
        context.isDrawerOpen = false
        context.startsOnRow = false
        context.startX = 200
        context.velocity = CGSize(width: 50, height: 10)
        #expect(GestureArbiter.owner(context) == .drawer)
        context.isInnerPage = true
        #expect(GestureArbiter.owner(context) == .back)
        context.isInnerPage = false
        context.startsOnRow = true
        context.velocity = CGSize(width: -50, height: 10)
        #expect(GestureArbiter.owner(context) == .rowReveal)
        context.velocity = CGSize(width: 0, height: 80)
        #expect(GestureArbiter.owner(context) == .verticalScroll)
    }

    @Test func rightToLeftMirrorsDirectionsAndEdge() {
        let drawer = GestureContext(
            startX: 380,
            containerWidth: 393,
            velocity: CGSize(width: -20, height: 5),
            isRightToLeft: true
        )
        #expect(GestureArbiter.owner(drawer) == .drawer)
        var wrong = drawer
        wrong.velocity = CGSize(width: 20, height: 5)
        #expect(GestureArbiter.owner(wrong) == .verticalScroll)
        let row = GestureContext(
            startsOnRow: true,
            velocity: CGSize(width: 30, height: 5),
            isRightToLeft: true
        )
        #expect(GestureArbiter.owner(row) == .rowReveal)
        let inner = GestureContext(
            isInnerPage: true,
            velocity: CGSize(width: -30, height: 5),
            isRightToLeft: true
        )
        #expect(GestureArbiter.owner(inner) == .back)
        var edge = GestureContext(
            startX: 370,
            containerWidth: 393,
            velocity: CGSize(width: -11, height: 10),
            isRightToLeft: true
        )
        #expect(GestureArbiter.owner(edge) == .drawer)
        edge.velocity = CGSize(width: -10, height: 10)
        #expect(GestureArbiter.owner(edge) == .verticalScroll)
        let width: CGFloat = 360
        #expect(TabSlide.contentOffset(progress: 0, pageWidth: width, isRightToLeft: true) == 0)
        #expect(TabSlide.contentOffset(progress: 1, pageWidth: width, isRightToLeft: true) == width)
        #expect(TabSlide.contentOffset(progress: 2, pageWidth: width, isRightToLeft: true) == width * 2)
        #expect(TabSlide.contentOffset(progress: -0.1, pageWidth: width, isRightToLeft: true) > 0)
        #expect(TabSlide.contentOffset(progress: 2.1, pageWidth: width, isRightToLeft: true) < width * 2)
        #expect(TabSlide.contentOffset(progress: 0.1, pageWidth: width, isRightToLeft: true) < 0.12 * width)
    }

    @Test func edgeRatioAndStrictThresholds() {
        func context(x: CGFloat, width: CGFloat, height: CGFloat) -> GestureContext {
            GestureContext(
                startX: x,
                containerWidth: 393,
                velocity: CGSize(width: width, height: height)
            )
        }
        #expect(GestureArbiter.owner(context(x: 30, width: 10, height: 10)) == .verticalScroll)
        #expect(GestureArbiter.owner(context(x: 30, width: 10.1, height: 10)) == .drawer)
        #expect(GestureArbiter.owner(context(x: 30.01, width: 15, height: 10)) == .verticalScroll)
        #expect(GestureArbiter.owner(context(x: 30.01, width: 15.1, height: 10)) == .drawer)
        #expect(GestureArbiter.owner(context(x: 200, width: 0, height: 0)) == .verticalScroll)
        #expect(GestureArbiter.owner(context(x: 200, width: -20, height: 0)) == .verticalScroll)
        var edge = context(x: 30, width: 10.1, height: 10)
        edge.isDrawerOpen = true
        edge.velocity = CGSize(width: -20, height: 5)
        #expect(GestureArbiter.owner(edge) == .drawer)
    }

    @Test func openDrawerClosesFromAnywhereAndRowDirection() {
        let closing = GestureContext(
            isDrawerOpen: true,
            startX: 200,
            velocity: CGSize(width: -30, height: 5)
        )
        #expect(GestureArbiter.owner(closing) == .drawer)
        var tabBar = closing
        tabBar.startsOnTabBar = true
        #expect(GestureArbiter.owner(tabBar) == .drawer)
        var editor = closing
        editor.startsInFocusedEditor = true
        #expect(GestureArbiter.owner(editor) == .drawer)
        var selected = closing
        selected.startsOnSelectedText = true
        #expect(GestureArbiter.owner(selected) == .drawer)
        var scroller = closing
        scroller.startsInHorizontalScroller = true
        #expect(GestureArbiter.owner(scroller) == .drawer)
        var row = closing
        row.startsOnRow = true
        #expect(GestureArbiter.owner(row) == .drawer)
        var presentation = closing
        presentation.hasPresentation = true
        #expect(GestureArbiter.owner(presentation) == .presentation)
        var rightOnRow = GestureContext(
            isDrawerOpen: true,
            startsOnRow: true,
            velocity: CGSize(width: 30, height: 5)
        )
        #expect(GestureArbiter.owner(rightOnRow) != .rowReveal)
        rightOnRow.isDrawerOpen = false
        #expect(GestureArbiter.owner(rightOnRow) != .rowReveal)
        let leftOnRow = GestureContext(
            startsOnRow: true,
            velocity: CGSize(width: -30, height: 5)
        )
        #expect(GestureArbiter.owner(leftOnRow) == .rowReveal)
        let rtlClosing = GestureContext(
            startsOnTabBar: true,
            startsInFocusedEditor: true,
            isDrawerOpen: true,
            velocity: CGSize(width: 30, height: 5),
            isRightToLeft: true
        )
        #expect(GestureArbiter.owner(rtlClosing) == .drawer)
        let verticalWithOpenRow = GestureContext(
            hasOpenRow: true,
            startsOnRow: true,
            velocity: CGSize(width: 4, height: 40)
        )
        #expect(GestureArbiter.owner(verticalWithOpenRow) == .verticalScroll)
        let horizontalCloseRow = GestureContext(
            hasOpenRow: true,
            startsOnRow: true,
            velocity: CGSize(width: 30, height: 5)
        )
        #expect(GestureArbiter.owner(horizontalCloseRow) == .closeRow)
        let tapCloseRow = GestureContext(
            hasOpenRow: true,
            isTap: true
        )
        #expect(GestureArbiter.owner(tapCloseRow) == .closeRow)
    }

    @Test func drawerWidthCornerCapAndMirroredLeadingShape() {
        #expect(abs(GeometryTokens.drawerWidth(windowWidth: 393) - 322.26) < 0.01)
        #expect(GeometryTokens.drawerWidth(windowWidth: 500) == 340)
        #expect(abs(GeometryTokens.drawerWidth(windowWidth: 300) - 246) < 0.001)
        #expect(GeometryTokens.drawerWidth(windowWidth: -10) == 0)
        #expect(GeometryTokens.drawerCornerRadius(hasHomeIndicator: true) == 55)
        #expect(GeometryTokens.drawerCornerRadius(hasHomeIndicator: false) == 12)
        #expect(GeometryTokens.bottomBarInset(hasHomeIndicator: true) == 20)
        #expect(GeometryTokens.bottomBarInset(hasHomeIndicator: false) == 8)
        let leading = CornerRadii.leading(55, direction: .leftToRight)
        #expect(leading.topLeading == 55)
        #expect(leading.bottomLeading == 55)
        #expect(leading.topTrailing == 0)
        #expect(leading.bottomTrailing == 0)
        let mirrored = CornerRadii.leading(55, direction: .rightToLeft)
        #expect(mirrored.topLeading == 0)
        #expect(mirrored.bottomLeading == 0)
        #expect(mirrored.topTrailing == 55)
        #expect(mirrored.bottomTrailing == 55)
        let outer = CornerRadii.all(26)
        let inner = outer.inner(inset: 6)
        #expect(inner.topLeading == 20)
        #expect(inner.bottomTrailing == 20)
        #expect(GeometryTokens.nestedRadius(outer: 26, inset: 6) == 20)
        #expect(GeometryTokens.nestedRadius(outer: 20, inset: 4) == 16)
        let shape = ContinuousShapeSpec.openDrawerPage(hasHomeIndicator: true)
        #expect(shape.continuous)
        #expect(shape.radii.topLeading == 55)
        #expect(shape.radii.topTrailing == 0)
        let mirroredCompactShape = ContinuousShapeSpec.openDrawerPage(
            hasHomeIndicator: false,
            direction: .rightToLeft
        )
        #expect(mirroredCompactShape.radii.topTrailing == 12)
        #expect(GeometryTokens.rowTextStart(hasIcon: false, hasLogo: false) == 20)
        #expect(GeometryTokens.rowTextStart(hasIcon: true, hasLogo: false) == 56)
        #expect(GeometryTokens.rowTextStart(hasIcon: false, hasLogo: true) == 72)
    }

    @Test func tabSlideDeadbandGrabAndOvershoot() {
        let width: CGFloat = 393
        let centers: [CGFloat] = [width / 6, width / 2, width * 5 / 6]
        var slide = TabSlide(barWidth: width, tab: .chat, startX: centers[0])
        #expect(slide.centers == centers)
        #expect(slide.normalizedCenters == [1.0 / 6.0, 0.5, 5.0 / 6.0])
        #expect(slide.hovered == .chat)
        #expect(TabSlide.contentOffset(progress: 0, pageWidth: 300) == 0)
        #expect(TabSlide.contentOffset(progress: 1, pageWidth: 300) == -300)
        #expect(TabSlide.contentOffset(progress: 2, pageWidth: 300) == -600)
        slide.move(to: 135)
        #expect(slide.hovered == .chat)
        #expect(slide.ticks == 0)
        slide.move(to: 135.1)
        #expect(slide.hovered == .tasks)
        #expect(slide.ticks == 1)
        slide.move(to: 150)
        #expect(slide.hovered == .tasks)
        #expect(slide.ticks == 1)
        slide.move(to: 132.5)
        #expect(slide.hovered == .tasks)
        slide.move(to: 125)
        #expect(slide.hovered == .chat)
        #expect(slide.ticks == 2)
        slide.move(to: 1000)
        #expect(slide.center > centers[2])
        #expect(slide.center < centers[2] + GeometryTokens.tabSlideGive)
        #expect(abs(slide.center - centers[2]) <= 20)
        slide.move(to: -1000)
        #expect(slide.center < centers[0])
        #expect(abs(slide.center - centers[0]) <= 20)
        let overshootLeft = TabSlide.contentOffset(progress: -0.4, pageWidth: 300)
        #expect(overshootLeft > 0)
        #expect(overshootLeft <= 20)
        let overshootRight = TabSlide.contentOffset(progress: 2.4, pageWidth: 300)
        #expect(overshootRight < -600)
        #expect(overshootRight >= -620)
        #expect(rubberBand(1000, limit: 20) <= 20)
        #expect(rubberBand(1000, limit: 20) > 0)
        #expect(rubberBand(0, limit: 20) == 0)
        #expect(rubberBand(10, limit: 0) == 0)
        let grabbed = TabSlide(barWidth: width, tab: .tasks, startX: centers[1] + 12)
        var moved = grabbed
        moved.move(to: centers[1] + 12)
        #expect(abs(moved.center - centers[1]) < 0.001)
        #expect(grabbed.pillRange(for: .tasks).contains(centers[1] + 12))
        #expect(!grabbed.pillRange(for: .tasks).contains(centers[1] + 100))
        var outside = TabSlide(barWidth: width, tab: .tasks, startX: centers[1] + 100)
        outside.move(to: centers[1] + 100)
        #expect(abs(outside.center - (centers[1] + 100)) < 0.001)
    }

    @Test func interruptedSettleAndSpeedCarry() {
        let driver = SettleDriver(from: 0, to: 100, initialVelocity: 0, startTime: 10, duration: 0.34)
        let start = driver.sample(at: 10)
        #expect(start.position == 0)
        #expect(start.velocity == 0)
        #expect(!start.isFinished)
        let mid = driver.sample(at: 10.12)
        #expect(mid.position > 0)
        #expect(mid.position < 100)
        let caught = SettleContinuation(driver: driver, sampledAt: 10.12)
        let reversed = caught.catching(toward: 0)
        let atCatch = reversed.sample(at: 10.12)
        #expect(atCatch.position == mid.position)
        #expect(atCatch.velocity == mid.velocity)
        let shortlyAfter = reversed.sample(at: 10.12 + 0.0001)
        #expect(abs(shortlyAfter.position - atCatch.position) < 1)
        let noSpeed = SettleDriver(from: 0, to: 100, initialVelocity: 0, startTime: 0)
        let withSpeed = SettleDriver(from: 0, to: 100, initialVelocity: 40, startTime: 0)
        #expect(withSpeed.position(at: 0.05) > noSpeed.position(at: 0.05))
        let done = driver.sample(at: 10.35)
        #expect(done.position == 100)
        #expect(done.velocity == 0)
        #expect(done.isFinished)
        let restMotion = SettleDriver(
            from: 0,
            to: 100,
            startTime: 2,
            reduceMotion: true
        )
        #expect(restMotion.position(at: 2) == 100)
        #expect(restMotion.velocity(at: 2) == 0)
        #expect(!restMotion.sample(at: 2).isFinished)
        #expect(restMotion.sample(at: 2.15).isFinished)
        #expect(restMotion.fade(at: 2)?.progress(at: 2) == 0)
        let fade = restMotion.fade(at: 2)
        #expect(abs((fade?.progress(at: 2.075) ?? 0) - 0.5) < 0.0001)
        #expect(fade?.progress(at: 2.2) == 1)
        #expect(driver.fade(at: 10) == nil)
        #expect(InteractionMotion.settle.duration == 0.34)
        #expect(InteractionMotion.settle.bounce == 0)
        #expect(InteractionMotion.swap.duration == 0.24)
        #expect(InteractionMotion.press.duration == 0.15)
        #expect(InteractionMotion.reducedMotionFade == 0.15)
        #expect(InteractionMotion.track == nil)
    }

    @Test func focusCancelsDrawerAndKeyboardFieldLatch() {
        let focused = GestureContext(
            startsInFocusedEditor: true,
            startX: 10,
            velocity: CGSize(width: 120, height: 0)
        )
        #expect(GestureArbiter.owner(focused) == .textEditing)
        let selected = GestureContext(
            startsOnSelectedText: true,
            startX: 10,
            velocity: CGSize(width: 120, height: 0)
        )
        #expect(GestureArbiter.owner(selected) == .textEditing)
        #expect(ChromeVisibility.tabBarVisible(isInnerPage: false, softwareKeyboardVisible: false))
        #expect(!ChromeVisibility.tabBarVisible(isInnerPage: false, softwareKeyboardVisible: true))
        #expect(!ChromeVisibility.tabBarVisible(isInnerPage: true, softwareKeyboardVisible: false))
        let innerPageBarVisible: Bool = ChromeVisibility.tabBarVisible(
            isInnerPage: true,
            softwareKeyboardOccludesWindow: false
        )
        #expect(!innerPageBarVisible)
        let innerPageKeyboardBarVisible: Bool = ChromeVisibility.tabBarVisible(
            isInnerPage: false,
            softwareKeyboardOccludesWindow: true
        )
        #expect(!innerPageKeyboardBarVisible)
        var sizing = FieldSizingState()
        let shortResult = sizing.update(
            text: "short",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(!shortResult)
        let newlineResult = sizing.update(
            text: "two\nlines",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(newlineResult)
        #expect(sizing.isTall)
        let latched = sizing.update(
            text: "short",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(latched)
        #expect(sizing.isTall)
        let cleared = sizing.update(
            text: "",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(!cleared)
        #expect(!sizing.isTall)
        let tooWide = sizing.update(
            text: "wide text",
            fitsCompactWidth: false,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(tooWide)
        #expect(sizing.isTall)
        let clearedAgain = sizing.update(
            text: "",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(!clearedAgain)
        let attachmentTall = sizing.update(
            text: "",
            fitsCompactWidth: true,
            hasAttachments: true,
            accessibilityTextSize: false
        )
        #expect(attachmentTall)
        let attachmentCleared = sizing.update(
            text: "",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(!attachmentCleared)
        let accessibilityTall = sizing.update(
            text: "a",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: true
        )
        #expect(accessibilityTall)
        #expect(sizing.isTall)
        let accessibilityCleared = sizing.update(
            text: "",
            fitsCompactWidth: true,
            hasAttachments: false,
            accessibilityTextSize: true
        )
        #expect(!accessibilityCleared)
    }
    @Test func drawerRetargetKeepsCurrentValueAndVelocity() {
        let first = DrawerSettle.retarget(
            currentPosition: 0,
            currentVelocity: 0,
            to: 100,
            at: 0,
            reduceMotion: false
        )
        let sampled = first.sample(at: 0.1)
        let second = DrawerSettle.retarget(
            from: first,
            sampledAt: 0.1,
            to: 0,
            reduceMotion: false
        )
        #expect(abs(second.from - sampled.position) < 0.0001)
        #expect(abs(second.initialVelocity - sampled.velocity) < 0.0001)
        #expect(second.to == 0)
        #expect(abs(second.startTime - 0.1) < 0.0001)
        #expect(abs(second.sample(at: 0.1).position - sampled.position) < 0.0001)
        #expect(abs(second.sample(at: InteractionMotion.settle.duration + 0.1).position) < 0.0001)
    }

    @Test func tabStripSettlesFromCurrentCenterAndVelocity() {
        let barWidth: CGFloat = 300
        let center = TabSlide.centerX(for: .chat, barWidth: barWidth)
        let target = TabSlide.centerX(for: .tasks, barWidth: barWidth)
        let still = TabStripSettle.driver(
            from: center,
            velocity: 0,
            to: .tasks,
            barWidth: barWidth,
            at: 0,
            reduceMotion: false
        )
        let moving = TabStripSettle.driver(
            from: center,
            velocity: 600,
            to: .tasks,
            barWidth: barWidth,
            at: 0,
            reduceMotion: false
        )
        #expect(still.from == center)
        #expect(still.to == target)
        #expect(moving.initialVelocity == 600)
        #expect(moving.sample(at: 0.04).position > still.sample(at: 0.04).position)
        #expect(abs(still.sample(at: InteractionMotion.settle.duration).position - target) < 0.0001)
        #expect(abs(moving.sample(at: InteractionMotion.settle.duration).position - target) < 0.0001)
        let reduced = TabStripSettle.driver(
            from: center,
            velocity: 300,
            to: .pages,
            barWidth: barWidth,
            at: 0,
            reduceMotion: true
        )
        #expect(reduced.sample(at: 0).position == TabSlide.centerX(for: .pages, barWidth: barWidth))
        #expect(reduced.sample(at: 0).isFinished == false)
        #expect(reduced.sample(at: 0.2).isFinished)
        let caught = TabSlide(
            caughtCenter: 137,
            barWidth: barWidth,
            selected: .chat,
            startX: 140
        )
        #expect(caught.center == 137)
        caughtMoveCheck(caught)
    }

    private func caughtMoveCheck(_ initial: TabSlide) {
        var slide = initial
        slide.move(to: 152)
        #expect(slide.center > initial.center)
    }

}
