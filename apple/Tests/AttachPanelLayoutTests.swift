import CoreGraphics
import Testing
@testable import TapsCore

struct AttachPanelLayoutTests {
    @Test func menuSitsAboveTheButton() {
        let container = CGSize(width: 402, height: 874)
        let button = CGRect(x: 20, y: 760, width: 44, height: 44)
        let rect = AttachPanelLayout.menuRect(
            button: button,
            contentHeight: 296,
            container: container
        )
        #expect(rect.width == 280)
        #expect(rect.height == 296)
        #expect(rect.minX == 12)
        #expect(rect.maxY == button.maxY + 12)
        #expect(rect.minY == rect.maxY - 296)
    }

    @Test func menuClampsLeadingEdge() {
        let container = CGSize(width: 402, height: 874)
        let button = CGRect(x: 4, y: 700, width: 44, height: 44)
        let rect = AttachPanelLayout.menuRect(
            button: button,
            contentHeight: 296,
            container: container
        )
        #expect(rect.minX == 8)
    }

    @Test func menuUsesContentHeightAndFitsContainer() {
        let container = CGSize(width: 402, height: 874)
        let button = CGRect(x: 20, y: 760, width: 44, height: 44)
        let tall = AttachPanelLayout.menuRect(
            button: button,
            contentHeight: 420,
            container: container
        )
        #expect(tall.height == 420)
        #expect(tall.minY >= 8)

        let huge = AttachPanelLayout.menuRect(
            button: button,
            contentHeight: 2000,
            container: container
        )
        #expect(huge.height <= button.maxY + 12 - 8)
        #expect(huge.minY >= 8)
    }

    @Test func mediaRectOnPhone() {
        let container = CGSize(width: 402, height: 874)
        let rect = AttachPanelLayout.mediaRect(container: container)
        #expect(abs(rect.minX - 12) <= 1)
        #expect(abs(rect.width - 378) <= 1)
        #expect(abs(rect.height - 504) <= 1)
        #expect(abs(rect.minY - 358) <= 1)
        #expect(abs(rect.maxY - (container.height - 12)) <= 1)
    }

    @Test func mediaRectOnPadIsCentredAndCapped() {
        let container = CGSize(width: 820, height: 1180)
        let rect = AttachPanelLayout.mediaRect(container: container)
        #expect(rect.width == 480)
        #expect(rect.height == 560)
        #expect(abs(rect.midX - container.width / 2) <= 0.5)
        #expect(rect.maxY == container.height - 12)
    }

    @Test func mediaRectOnSmallPhoneFits() {
        let container = CGSize(width: 375, height: 667)
        let rect = AttachPanelLayout.mediaRect(container: container)
        #expect(rect.minX >= 0)
        #expect(rect.maxX <= container.width)
        #expect(rect.minY >= 60)
        #expect(rect.maxY <= container.height)
    }
}
