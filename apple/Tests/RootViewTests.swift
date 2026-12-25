import Testing

@testable import Taps

struct RootViewTests {
    @Test func appModuleLoads() {
        #expect(String(describing: RootView.self) == "RootView")
    }
}
