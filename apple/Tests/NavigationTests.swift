import CoreGraphics
import Testing
@testable import TapsCore

@MainActor
struct NavigationModelTests {
    @Test func defaultsAndSelectCloseSidebarAndDetails() {
        let navigation = NavigationModel(pause: { _ in })
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .main)
        #expect(!navigation.isSidebarOpen)
        #expect(navigation.isSidebarVisible)
        #expect(navigation.overlay == nil)
        #expect(navigation.openTaskId == nil)
        #expect(navigation.openPageId == nil)

        navigation.isSidebarOpen = true
        navigation.openTaskId = "task-1"
        navigation.openPageId = "page-1"
        navigation.openSearch()
        navigation.openSideChat(id: "side-1")
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .side("side-1"))
        #expect(!navigation.isSidebarOpen)
        #expect(navigation.overlay == nil)

        navigation.isSidebarOpen = true
        navigation.openTaskId = "task-1"
        navigation.openPageId = "page-1"
        navigation.openSearch()
        navigation.select(.tasks)
        #expect(navigation.section == .tasks)
        #expect(!navigation.isSidebarOpen)
        #expect(navigation.openTaskId == nil)
        #expect(navigation.openPageId == nil)
        #expect(navigation.overlay == nil)

        navigation.openSideChat(id: "side-1")
        navigation.select(.chat)
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .main)
    }

    @Test func selectShowsTabLabelUntilThePauseEndsOrIsReplaced() async {
        let gate = AsyncGate()
        let navigation = NavigationModel(pause: { _ in
            await gate.wait()
        })
        navigation.select(.tasks)
        #expect(navigation.shownTabLabel == .tasks)
        navigation.select(.pages)
        #expect(navigation.shownTabLabel == .pages)
        gate.open()
        await waitUntil { navigation.shownTabLabel == nil }
        #expect(navigation.shownTabLabel == nil)
        #expect(navigation.section == .pages)
    }

    @Test func openHelpersAndReset() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.openDraft()
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .draft)
        navigation.openSearch()
        #expect(navigation.overlay == .search)
        navigation.openSettings()
        #expect(navigation.overlay == .settings)
        navigation.closeOverlay()
        #expect(navigation.overlay == nil)
        navigation.openPageId = "p1"
        navigation.openTaskId = "t1"
        navigation.isSidebarVisible = false
        navigation.isSidebarOpen = true
        navigation.openMainChat()
        #expect(navigation.chatPlace == .main)
        #expect(navigation.openPageId == nil)
        #expect(navigation.openTaskId == nil)

        navigation.select(.connectors)
        navigation.isSidebarVisible = false
        navigation.isSidebarOpen = true
        navigation.openTaskId = "t1"
        navigation.openPageId = "p1"
        navigation.openSettings()
        navigation.reset()
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .main)
        #expect(!navigation.isSidebarOpen)
        #expect(navigation.isSidebarVisible)
        #expect(navigation.overlay == nil)
        #expect(navigation.openTaskId == nil)
        #expect(navigation.openPageId == nil)
        #expect(navigation.shownTabLabel == nil)
    }

    @Test func selectingTheSameSectionClosesDetailsWithoutATabLabel() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.tasks)
        navigation.openTaskId = "task-1"
        navigation.openPageId = "page-1"
        navigation.isSidebarOpen = true
        navigation.openSearch()
        navigation.select(.tasks)
        #expect(navigation.section == .tasks)
        #expect(navigation.openTaskId == nil)
        #expect(navigation.openPageId == nil)
        #expect(!navigation.isSidebarOpen)
        #expect(navigation.overlay == nil)
        #expect(navigation.shownTabLabel == nil)
    }

    @Test func hoverTabShowsALabelWithoutSelecting() {
        let navigation = NavigationModel(pause: { _ in })
        #expect(navigation.hoveredTab == nil)
        #expect(navigation.visibleTabLabel == nil)
        navigation.hoverTab(.tasks)
        #expect(navigation.hoveredTab == .tasks)
        #expect(navigation.visibleTabLabel == .tasks)
        #expect(navigation.shownTabLabel == nil)
        #expect(navigation.section == .chat)
        navigation.hoverTab(nil)
        #expect(navigation.hoveredTab == nil)
        #expect(navigation.visibleTabLabel == nil)
    }

    @Test func hoveredTabBeatsTheShownLabel() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.tasks)
        #expect(navigation.shownTabLabel == .tasks)
        #expect(navigation.visibleTabLabel == .tasks)
        navigation.hoverTab(.pages)
        #expect(navigation.hoveredTab == .pages)
        #expect(navigation.visibleTabLabel == .pages)
        #expect(navigation.shownTabLabel == .tasks)
        #expect(navigation.section == .tasks)
        navigation.hoverTab(nil)
        #expect(navigation.visibleTabLabel == .tasks)
    }

    @Test func hoverTabIsClearedByNavigationActions() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.hoverTab(.pages)
        navigation.select(.connectors)
        #expect(navigation.hoveredTab == nil)

        navigation.hoverTab(.tasks)
        navigation.openMainChat()
        #expect(navigation.hoveredTab == nil)

        navigation.hoverTab(.tasks)
        navigation.openSideChat(id: "side-1")
        #expect(navigation.hoveredTab == nil)

        navigation.hoverTab(.tasks)
        navigation.openDraft()
        #expect(navigation.hoveredTab == nil)

        navigation.hoverTab(.tasks)
        navigation.reset()
        #expect(navigation.hoveredTab == nil)
        #expect(navigation.visibleTabLabel == nil)
    }
}
