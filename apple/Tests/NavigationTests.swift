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

    @Test func routineNavigationClearsOnTabSwitchesAndReset() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.tasks)
        navigation.showingAllRoutines = true
        navigation.openRoutineId = "r1"
        navigation.taskReturnRoutineId = "r1"
        navigation.taskSheetMode = .editRoutine(id: "r1")
        navigation.select(.chat)
        #expect(!navigation.showingAllRoutines)
        #expect(navigation.openRoutineId == nil)
        #expect(navigation.taskReturnRoutineId == nil)
        #expect(navigation.taskSheetMode == nil)

        navigation.select(.tasks)
        navigation.showingAllRoutines = true
        navigation.openRoutineId = "r1"
        navigation.taskReturnRoutineId = "r1"
        navigation.openMainChat()
        #expect(!navigation.showingAllRoutines)
        #expect(navigation.openRoutineId == nil)
        #expect(navigation.taskReturnRoutineId == nil)

        navigation.select(.tasks)
        navigation.showingAllRoutines = true
        navigation.openRoutineId = "r1"
        navigation.taskReturnRoutineId = "r1"
        navigation.openSideChat(id: "c1")
        #expect(!navigation.showingAllRoutines)
        #expect(navigation.openRoutineId == nil)
        #expect(navigation.taskReturnRoutineId == nil)

        navigation.select(.tasks)
        navigation.showingAllRoutines = true
        navigation.openRoutineId = "r1"
        navigation.taskReturnRoutineId = "r1"
        navigation.openDraft()
        #expect(!navigation.showingAllRoutines)
        #expect(navigation.openRoutineId == nil)
        #expect(navigation.taskReturnRoutineId == nil)

        navigation.select(.tasks)
        navigation.showingAllRoutines = true
        navigation.openRoutineId = "r1"
        navigation.taskReturnRoutineId = "r1"
        navigation.taskSheetMode = .new
        navigation.reset()
        #expect(!navigation.showingAllRoutines)
        #expect(navigation.openRoutineId == nil)
        #expect(navigation.taskReturnRoutineId == nil)
        #expect(navigation.taskSheetMode == nil)
    }

    @Test func taskSheetModeIsIdentifiable() {
        #expect(TaskSheetMode.new.id == "new")
        #expect(TaskSheetMode.editRoutine(id: "r1").id == "edit-r1")
        #expect(TaskSheetMode.new != TaskSheetMode.editRoutine(id: "r1"))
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

    @Test func unsavedEditsRefuseSelectSameSectionUntilConfirmed() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.pages)
        navigation.openPage(id: "p1")
        #expect(navigation.openPageId == "p1")
        navigation.hasUnsavedEdits = { true }
        navigation.select(.pages)
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == "p1")
        #expect(navigation.isConfirmingLeave)
        navigation.cancelLeave()
        #expect(!navigation.isConfirmingLeave)
        #expect(navigation.openPageId == "p1")

        navigation.select(.pages)
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(!navigation.isConfirmingLeave)
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == nil)
    }

    @Test func unsavedEditsRefuseEachNavigationMethodUntilConfirmed() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.section = .pages
        navigation.openPageId = "p1"
        navigation.hasUnsavedEdits = { true }

        navigation.select(.tasks)
        #expect(navigation.section == .pages)
        #expect(navigation.isConfirmingLeave)
        navigation.cancelLeave()
        navigation.select(.tasks)
        navigation.confirmLeave()
        #expect(navigation.section == .tasks)

        navigation.hasUnsavedEdits = { false }
        navigation.openPage(id: "p1")
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == "p1")
        navigation.hasUnsavedEdits = { true }
        navigation.openMainChat()
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == "p1")
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .main)
        #expect(navigation.openPageId == nil)

        navigation.section = .pages
        navigation.hasUnsavedEdits = { true }
        navigation.openSideChat(id: "side-1")
        #expect(navigation.section == .pages)
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .side("side-1"))

        navigation.section = .pages
        navigation.hasUnsavedEdits = { true }
        navigation.openDraft()
        #expect(navigation.section == .pages)
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .draft)

        navigation.section = .pages
        navigation.openPageId = "p1"
        navigation.hasUnsavedEdits = { true }
        navigation.openPage(id: "p2")
        #expect(navigation.openPageId == "p1")
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(navigation.openPageId == "p2")

        navigation.hasUnsavedEdits = { true }
        navigation.closePage()
        #expect(navigation.openPageId == "p2")
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(navigation.openPageId == nil)
    }

    @Test func resetNeverAsksAndDropsPendingLeave() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.pages)
        navigation.openPageId = "p1"
        navigation.hasUnsavedEdits = { true }
        navigation.select(.tasks)
        #expect(navigation.isConfirmingLeave)
        #expect(navigation.section == .pages)

        navigation.reset()
        #expect(!navigation.isConfirmingLeave)
        #expect(navigation.section == .chat)
        #expect(navigation.openPageId == nil)

        navigation.hasUnsavedEdits = { false }
        navigation.section = .pages
        navigation.select(.tasks)
        #expect(!navigation.isConfirmingLeave)
        #expect(navigation.section == .tasks)

        navigation.hasUnsavedEdits = { true }
        navigation.section = .pages
        navigation.select(.tasks)
        #expect(navigation.isConfirmingLeave)
        navigation.reset()
        navigation.confirmLeave()
        #expect(navigation.section == .chat)
    }

    @Test func addingConnectorFlagClearsOnRealSectionChangeAndReset() {
        let navigation = NavigationModel(pause: { _ in })
        #expect(!navigation.isAddingConnector)
        navigation.select(.connectors)
        navigation.isAddingConnector = true
        navigation.select(.tasks)
        #expect(!navigation.isAddingConnector)

        navigation.select(.connectors)
        navigation.isAddingConnector = true
        navigation.select(.connectors)
        #expect(!navigation.isAddingConnector)

        navigation.isAddingConnector = true
        navigation.reset()
        #expect(!navigation.isAddingConnector)
    }

    @Test func addingConnectorFlagWaitsForTheLeaveGuard() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.section = .pages
        navigation.isAddingConnector = true
        navigation.hasUnsavedEdits = { true }
        navigation.select(.tasks)
        #expect(navigation.isConfirmingLeave)
        #expect(navigation.isAddingConnector)
        navigation.cancelLeave()
        #expect(navigation.isAddingConnector)
        navigation.select(.tasks)
        navigation.confirmLeave()
        #expect(navigation.section == .tasks)
        #expect(!navigation.isAddingConnector)
    }

    @Test func openPageAndClosePageGoThroughTheGuard() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.openPage(id: "p1")
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == "p1")
        navigation.closePage()
        #expect(navigation.openPageId == nil)
        navigation.openPage(id: "p2")
        navigation.openTaskId = "t1"
        navigation.openSearch()
        navigation.openPage(id: "p3")
        #expect(navigation.openPageId == "p3")
        #expect(navigation.openTaskId == nil)
        #expect(navigation.overlay == nil)
    }

    @Test func scrubbingTracksProgressHoveredAndDisplayedSection() {
        let navigation = NavigationModel(pause: { _ in })
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.activeTabProgress == 0)
        #expect(navigation.displayedSection == .chat)

        navigation.scrubTab(progress: 0.5, hovered: .chat)
        #expect(navigation.isScrubbingTabs)
        #expect(navigation.tabScrubProgress == 0.5)
        #expect(navigation.activeTabProgress == 0.5)
        #expect(navigation.hoveredTab == .chat)
        #expect(navigation.displayedSection == .chat)
        #expect(navigation.visibleTabLabel == .chat)
        #expect(navigation.section == .chat)

        navigation.scrubTab(progress: 1.4, hovered: .tasks)
        #expect(navigation.hoveredTab == .tasks)
        #expect(navigation.displayedSection == .tasks)
        #expect(navigation.activeTabProgress == 1.4)

        navigation.scrubTab(progress: 2.8, hovered: .connectors)
        #expect(navigation.hoveredTab == .connectors)
        #expect(navigation.displayedSection == .connectors)
        #expect(navigation.activeTabProgress == 2.8)

        navigation.scrubTab(progress: 1.1, hovered: .tasks)
        #expect(navigation.hoveredTab == .tasks)
        #expect(navigation.displayedSection == .tasks)
        #expect(navigation.activeTabProgress == 1.1)
        #expect(navigation.section == .chat)
    }

    @Test func endingAScrubSettlesOnTheNewTab() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.scrubTab(progress: 2.4, hovered: .pages)
        navigation.endTabScrub(target: .pages)
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.tabScrubProgress == nil)
        #expect(navigation.hoveredTab == nil)
        #expect(navigation.section == .pages)
        #expect(navigation.activeTabProgress == 2)
        #expect(navigation.displayedSection == .pages)
    }

    @Test func endingAScrubOnTheSameTabKeepsItsState() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.pages)
        navigation.openPageId = "p1"
        navigation.openTaskId = "t1"
        navigation.scrubTab(progress: 2.3, hovered: .pages)
        navigation.endTabScrub(target: .pages)
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == "p1")
        #expect(navigation.openTaskId == "t1")
        #expect(navigation.hoveredTab == nil)
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.activeTabProgress == 2)

        navigation.openSideChat(id: "side-1")
        navigation.openPageId = "p2"
        navigation.openTaskId = "t2"
        navigation.scrubTab(progress: 0.4, hovered: .chat)
        navigation.endTabScrub(target: .chat)
        #expect(navigation.section == .chat)
        #expect(navigation.chatPlace == .side("side-1"))
        #expect(navigation.openPageId == "p2")
        #expect(navigation.openTaskId == "t2")
        #expect(!navigation.isScrubbingTabs)
    }

    @Test func cancellingAScrubReturnsToTheCurrentTab() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.select(.tasks)
        navigation.scrubTab(progress: 1.8, hovered: .pages)
        navigation.endTabScrub(target: nil)
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.hoveredTab == nil)
        #expect(navigation.section == .tasks)
        #expect(navigation.displayedSection == .tasks)
        #expect(navigation.activeTabProgress == 1)
    }

    @Test func endingAScrubRespectsTheLeaveGuardAndSpringsBack() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.section = .pages
        navigation.openPageId = "p1"
        navigation.hasUnsavedEdits = { true }
        navigation.scrubTab(progress: 2.6, hovered: .connectors)
        navigation.endTabScrub(target: .connectors)
        #expect(navigation.section == .pages)
        #expect(navigation.openPageId == "p1")
        #expect(navigation.isConfirmingLeave)
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.tabScrubProgress == nil)
        #expect(navigation.hoveredTab == nil)
        #expect(navigation.activeTabProgress == 2)
        #expect(navigation.displayedSection == .pages)
        navigation.confirmLeave()
        #expect(navigation.section == .connectors)
        #expect(navigation.openPageId == nil)
    }

    @Test func resetAndProgrammaticNavigationClearScrubProgress() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.scrubTab(progress: 1.2, hovered: .tasks)
        navigation.select(.pages)
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.activeTabProgress == 2)

        navigation.scrubTab(progress: 0.4, hovered: .chat)
        navigation.openMainChat()
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.hoveredTab == nil)

        navigation.scrubTab(progress: 1.4, hovered: .tasks)
        navigation.openSideChat(id: "side-1")
        #expect(!navigation.isScrubbingTabs)

        navigation.scrubTab(progress: 1.4, hovered: .tasks)
        navigation.openDraft()
        #expect(!navigation.isScrubbingTabs)

        navigation.scrubTab(progress: 0.4, hovered: .chat)
        navigation.openPage(id: "p1")
        #expect(!navigation.isScrubbingTabs)

        navigation.scrubTab(progress: 0.4, hovered: .chat)
        navigation.closePage()
        #expect(!navigation.isScrubbingTabs)

        navigation.scrubTab(progress: 2.4, hovered: .pages)
        navigation.reset()
        #expect(!navigation.isScrubbingTabs)
        #expect(navigation.tabScrubProgress == nil)
        #expect(navigation.activeTabProgress == 0)
    }

    @Test func memoryNavigationOpenCloseAndClearsOnOtherNavigation() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.openTaskId = "t1"
        navigation.openPageId = "p1"
        navigation.targetMessageId = "msg"
        navigation.isAddingConnector = true
        navigation.showingAllRoutines = true
        navigation.openRoutineId = "r1"
        navigation.taskSheetMode = .new
        navigation.isSidebarOpen = true
        navigation.openSettings()

        navigation.openMemory()
        #expect(navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)
        #expect(navigation.overlay == nil)
        #expect(!navigation.isSidebarOpen)
        #expect(navigation.openTaskId == nil)
        #expect(navigation.openPageId == nil)
        #expect(navigation.targetMessageId == nil)
        #expect(!navigation.isAddingConnector)
        #expect(!navigation.showingAllRoutines)
        #expect(navigation.openRoutineId == nil)
        #expect(navigation.taskSheetMode == nil)

        navigation.openMemory(id: "m1")
        #expect(navigation.isShowingMemory)
        #expect(navigation.openMemoryId == "m1")
        navigation.closeMemory()
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)

        navigation.openMemory(id: "m1")
        navigation.select(.tasks)
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)
        #expect(navigation.section == .tasks)

        navigation.openMemory(id: "m1")
        navigation.openMainChat()
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)

        navigation.openMemory(id: "m1")
        navigation.openSideChat(id: "side-1")
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)

        navigation.openMemory(id: "m1")
        navigation.openDraft()
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)

        navigation.openMemory(id: "m1")
        navigation.openPage(id: "p1")
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)

        navigation.openMemory(id: "m1")
        navigation.openTask(id: "t1")
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)

        navigation.openMemory(id: "m1")
        navigation.reset()
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)
    }

    @Test func memoryNavigationRespectsTheLeaveGuard() {
        let navigation = NavigationModel(pause: { _ in })
        navigation.openMemory()
        #expect(navigation.isShowingMemory)
        navigation.hasUnsavedEdits = { true }

        navigation.closeMemory()
        #expect(navigation.isShowingMemory)
        #expect(navigation.isConfirmingLeave)
        navigation.cancelLeave()
        #expect(navigation.isShowingMemory)
        #expect(!navigation.isConfirmingLeave)

        navigation.openMemory(id: "m1")
        #expect(navigation.isConfirmingLeave)
        #expect(navigation.openMemoryId == nil)
        navigation.confirmLeave()
        #expect(navigation.isShowingMemory)
        #expect(navigation.openMemoryId == "m1")
        #expect(!navigation.isConfirmingLeave)

        navigation.select(.chat)
        #expect(navigation.isShowingMemory)
        #expect(navigation.isConfirmingLeave)
        navigation.confirmLeave()
        #expect(!navigation.isShowingMemory)
        #expect(navigation.openMemoryId == nil)
        #expect(navigation.section == .chat)
    }

    @Test func appSectionStillHasFourCases() {
        #expect(AppSection.allCases.count == 4)
        #expect(AppSection.allCases == [.chat, .tasks, .pages, .connectors])
    }
}
