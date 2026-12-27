import CoreGraphics
import Testing
@testable import TapsCore

struct TabBarGeometryTests {
    @Test func centersUseEightyPointsWhenThereIsRoom() {
        let geometry = TabBarGeometry(width: 402)
        #expect(geometry.spacing == 80)
        #expect(geometry.centers == [81, 161, 241, 321])
        #expect(geometry.pillRange(for: .chat) == 47...115)
        #expect(geometry.pillRange(for: .connectors) == 287...355)
        #expect(geometry.nearestSection(to: 0) == .chat)
        #expect(geometry.nearestSection(to: 100) == .chat)
        #expect(geometry.nearestSection(to: 140) == .tasks)
        #expect(geometry.nearestSection(to: 200) == .tasks)
        #expect(geometry.nearestSection(to: 500) == .connectors)
    }

    @Test func centersSpreadEvenlyWhenNarrow() {
        let geometry = TabBarGeometry(width: 200)
        #expect(geometry.spacing == 50)
        #expect(geometry.centers == [25, 75, 125, 175])
        #expect(geometry.nearestSection(to: 130) == .pages)
        #expect(geometry.nearestSection(to: 160) == .connectors)
        #expect(geometry.pillRange(for: .chat) == -9...59)
    }

    @Test func progressAtCentersMidpointsAndOutOfBounds() {
        let geometry = TabBarGeometry(width: 402)
        #expect(geometry.progress(for: 81) == 0)
        #expect(geometry.progress(for: 161) == 1)
        #expect(geometry.progress(for: 241) == 2)
        #expect(geometry.progress(for: 321) == 3)
        #expect(close(geometry.progress(for: 121), 0.5))
        #expect(close(geometry.progress(for: 201), 1.5))
        #expect(close(geometry.progress(for: 281), 2.5))
        #expect(close(geometry.progress(for: 41), -0.5))
        #expect(close(geometry.progress(for: 361), 3.5))
        #expect(close(geometry.progress(for: 1000), (1000 - 81) / 80))
    }

    @Test func progressOnNarrowAndZeroWidths() {
        let narrow = TabBarGeometry(width: 200)
        #expect(narrow.progress(for: 25) == 0)
        #expect(close(narrow.progress(for: 50), 0.5))
        #expect(narrow.progress(for: 125) == 2)
        #expect(narrow.progress(for: 175) == 3)

        let empty = TabBarGeometry(width: 0)
        #expect(empty.progress(for: 0) == 0)
        #expect(empty.progress(for: 50) == 0)
        #expect(empty.progress(for: -50) == 0)
    }

    private func close(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) < 0.000_001
    }
}
