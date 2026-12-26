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
}
