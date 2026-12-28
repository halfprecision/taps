import Foundation
import Testing
import TapsCore

@Suite("Navigation and router")
@MainActor
struct NavigationTests {
    @Test func routesAndTokensPerRoot() {
        var router = WorkspaceRouter()
        let first = router.push(.task(id: "t-1"), in: .chat)
        let second = router.push(.routine(id: "r-1"), in: .tasks)
        #expect(router.path(for: .chat) == [.task(id: "t-1")])
        #expect(router.path(for: .tasks) == [.routine(id: "r-1")])
        #expect(router.routeTokens(for: .chat).first == first)
        #expect(router.routeTokens(for: .tasks).first == second)
        #expect(router.currentToken(for: .chat)?.route == .task(id: "t-1"))
        #expect(router.isInnerPage == true)
        let popped = router.pop(in: .chat)
        #expect(popped == .task(id: "t-1"))
        #expect(router.path(for: .chat).isEmpty)
        #expect(router.routeTokens(for: .chat).isEmpty)
        #expect(router.path(for: .tasks) == [.routine(id: "r-1")])
        router.popToRoot(in: .tasks)
        #expect(router.path(for: .tasks).isEmpty)
        #expect(router.isInnerPage == false)
    }

    @Test func oneSheetAtATimeAndNesting() {
        var router = WorkspaceRouter()
        #expect(!router.hasSheet)
        router.presentSheet(.settings)
        #expect(router.sheet == .settings)
        #expect(router.sheetStack.count == 1)
        router.pushSheet(.settingsMemory)
        #expect(router.sheetStack == [.settings, .settingsMemory])
        #expect(router.sheet == .settings)
        #expect(router.topSheet == .settingsMemory)
        let poppedSheet = router.popSheet()
        #expect(poppedSheet == .settingsMemory)
        #expect(router.sheetStack == [.settings])
        router.presentSheet(.search)
        #expect(router.sheetStack == [.search])
        #expect(router.hasSheet)
        let dismissed = router.dismissSheet()
        #expect(dismissed)
        #expect(!router.hasSheet)
        #expect(router.topSheet == nil)
    }

    @Test func dirtyGuardsBlockSheetAndPendingOpen() {
        var router = WorkspaceRouter()
        router.presentSheet(.connectors)
        let blockedDismiss = router.dismissSheet(hasUnsavedChanges: true)
        #expect(!blockedDismiss)
        #expect(router.hasSheet)
        #expect(router.sheet == .connectors)
        let blockedOpen = router.openFromSheet(
            .destination(.tasks),
            hasUnsavedChanges: true
        )
        #expect(!blockedOpen)
        #expect(router.pendingDestination == nil)
        #expect(router.hasSheet)
        let openedFromSheet = router.openFromSheet(
            .route(tab: .tasks, route: .task(id: "t-7")),
            hasUnsavedChanges: false
        )
        #expect(openedFromSheet)
        #expect(!router.hasSheet)
        #expect(router.pendingDestination == .route(tab: .tasks, route: .task(id: "t-7")))
        router.finishSheetDismissal()
        #expect(router.pendingDestination == nil)
        #expect(router.selectedTab == .tasks)
        #expect(router.path(for: .tasks) == [.task(id: "t-7")])
        router.presentSheet(.memory)
        let forced = router.dismissSheet(force: true, hasUnsavedChanges: true)
        #expect(forced)
        #expect(!router.hasSheet)
        let emptyDismiss = router.dismissSheet()
        #expect(!emptyDismiss)
    }

    @Test func selectionPerRootAndActiveTabBehaviour() {
        var router = WorkspaceRouter(selectedTab: .chat)
        router.openChat(.side(id: "c-storage"))
        _ = router.push(.task(id: "t-1"), in: .chat)
        router.setAnchor("anchor-chat", for: "chat")
        let toPages = router.tapTab(.pages)
        #expect(toPages == .switched)
        #expect(router.selectedTab == .pages)
        #expect(router.path(for: .chat) == [.task(id: "t-1")])
        _ = router.push(.page(id: "p-1"), in: .pages)
        let toTasks = router.tapTab(.tasks)
        #expect(toTasks == .switched)
        #expect(router.path(for: .pages) == [.page(id: "p-1")])
        let againTasks = router.tapTab(.tasks)
        #expect(againTasks == .scrollToTop)
        let backToPages = router.tapTab(.pages)
        #expect(backToPages == .switched)
        #expect(router.path(for: .pages) == [.page(id: "p-1")])
        let toRootPages = router.tapTab(.pages)
        #expect(toRootPages == .poppedToRoot)
        #expect(router.path(for: .pages).isEmpty)
        let toChat = router.tapTab(.chat)
        #expect(toChat == .switched)
        #expect(router.chatPlace == .side(id: "c-storage"))
        #expect(router.path(for: .chat) == [.task(id: "t-1")])
        #expect(router.anchor(for: "chat") == "anchor-chat")
        let chatRoot = router.tapTab(.chat)
        #expect(chatRoot == .poppedToRoot)
        let chatNewest = router.tapTab(.chat)
        #expect(chatNewest == .scrollToNewest)
        #expect(router.chatPlace == .side(id: "c-storage"))
        router.open(.connectors)
        #expect(router.sheet == .connectors)
        router.open(.chat)
        #expect(router.selectedTab == .chat)
    }

    @Test func searchRoutingSourceGoneAndMemoryReturn() {
        var router = WorkspaceRouter(selectedTab: .chat)
        let message = SearchResult(
            type: .message,
            id: "m-404",
            title: "Main chat",
            snippet: "line",
            updatedAt: Date(),
            chatId: "c-main",
            messageId: "m-404"
        )
        let goneOutcome = router.openSearchResult(message, mainChatId: "c-main", messageExists: { _ in false })
        #expect(goneOutcome == .sourceGone)
        #expect(router.pendingMessageJump == nil)
        let messageOutcome = router.openSearchResult(message, mainChatId: "c-main", messageExists: { $0 == "m-404" })
        #expect(messageOutcome == .opened)
        #expect(router.pendingMessageJump == PendingMessageJump(chatId: "c-main", messageId: "m-404"))
        #expect(router.selectedTab == .chat)
        #expect(router.chatPlace == .main)
        let page = SearchResult(
            type: .page,
            id: "p-2",
            title: "Page",
            snippet: "line",
            updatedAt: Date(),
            pageId: "p-2"
        )
        let pageOutcome = router.openSearchResult(page, mainChatId: "c-main", messageExists: { _ in true })
        #expect(pageOutcome == .opened)
        #expect(router.selectedTab == .pages)
        #expect(router.path(for: .pages) == [.page(id: "p-2")])
        let task = SearchResult(
            type: .task,
            id: "t-9",
            title: "Task",
            snippet: "line",
            updatedAt: Date(),
            taskId: "t-9"
        )
        let taskOutcome = router.openSearchResult(task, mainChatId: "c-main", messageExists: { _ in true })
        #expect(taskOutcome == .opened)
        #expect(router.selectedTab == .tasks)
        #expect(router.path(for: .tasks) == [.task(id: "t-9")])
        let memory = SearchResult(
            type: .memory,
            id: "mem-1",
            title: "Memory",
            snippet: "line",
            updatedAt: Date(),
            memoryId: "mem-1"
        )
        let memoryOutcome = router.openSearchResult(memory, mainChatId: "c-main", messageExists: { _ in true })
        #expect(memoryOutcome == .memory(id: "mem-1"))
        #expect(router.sheetStack == [.memoryDetail(id: "mem-1")])

        router.presentSheet(.memory)
        router.pushSheet(.memoryDetail(id: "mem-1"))
        let token = router.openMemorySource(
            memoryId: "mem-1",
            query: "lantern",
            memoryAnchor: "memory-anchor",
            mainChatId: "c-main",
            chatId: "c-main",
            messageId: "m-004",
            anchor: "chat-anchor"
        )
        #expect(router.memoryReturnToken == token)
        #expect(!router.hasSheet)
        #expect(router.selectedTab == .chat)
        #expect(router.pendingMessageJump == PendingMessageJump(chatId: "c-main", messageId: "m-004"))
        #expect(router.canReturnToMemory)
        let restored = router.backToMemory()
        #expect(restored?.token == token.token)
        #expect(restored?.query == "lantern")
        #expect(restored?.anchor == "chat-anchor")
        #expect(restored?.memoryAnchor == "memory-anchor")
        #expect(router.sheetStack == [.memory, .memoryDetail(id: "mem-1")])
        #expect(router.pendingMessageJump == nil)
        #expect(!router.canReturnToMemory)
        let noReturn = router.backToMemory()
        #expect(noReturn == nil)
    }

    @Test func chatIdentityMigrationKeepsPlaceAndAnchors() {
        var router = WorkspaceRouter(selectedTab: .chat)
        let draftID = router.startDraft()
        #expect(router.chatPlace == .draft(id: draftID))
        _ = router.push(.task(id: "t-3"), in: .chat)
        let draftKey = router.anchorKey(tab: .chat, place: .draft(id: draftID), route: nil)
        router.setAnchor("scroll-42", for: draftKey)
        router.adoptChat(draftID: draftID, chatId: "c-new-1")
        #expect(router.chatPlace == .side(id: "c-new-1"))
        #expect(router.path(for: .chat) == [.task(id: "t-3")])
        let sideKey = router.anchorKey(tab: .chat, place: .side(id: "c-new-1"), route: nil)
        #expect(router.anchor(for: sideKey) == "scroll-42")
        #expect(router.anchor(for: draftKey) == nil)
        let second = router.startDraft()
        #expect(second != draftID)
        router.adoptChat(draftID: draftID, chatId: "c-unused")
        #expect(router.chatPlace == .draft(id: second))
    }

    @Test func sheetRouteCoversEveryFlow() {
        let question = SheetRoute.question(approvalId: "q-1")
        #expect(question.isQuestion)
        #expect(!question.isFullHeight)
        let allOthers: [SheetRoute] = [
            .connectors,
            .connector(id: "team-mail"),
            .connectorAdd(presetId: "shared-notes"),
            .connectorEdit(id: "team-mail"),
            .memory,
            .memoryDetail(id: "mem-1"),
            .memoryOptions,
            .memoryForm(memoryId: nil),
            .settings,
            .settingsMemory,
            .webSearch,
            .licences,
            .flick,
            .search,
            .newTask,
            .newRoutine,
            .routine(id: "r-1"),
            .routineEditor(routineId: nil),
            .pageEditor(pageId: nil),
            .pageHistory(pageId: "p-1"),
            .chatRename(chatId: "c-main"),
            .localPreview(.chatExport(chatId: "c-main")),
        ]
        for route in allOthers {
            #expect(!route.isQuestion)
            #expect(route.isFullHeight)
        }
        let encoded = try? JSONEncoder().encode(SheetRoute.flick)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(SheetRoute.self, from: $0) }
        #expect(decoded == .flick)
        let preview = SheetRoute.localPreview(.licences)
        let previewData = try? JSONEncoder().encode(preview)
        let previewDecoded = previewData.flatMap { try? JSONDecoder().decode(SheetRoute.self, from: $0) }
        #expect(previewDecoded == preview)
    }

    @Test func splitSelectionReplacesSearchRouteAndSurvivesResize() {
        var router = WorkspaceRouter(
            layout: WorkspaceLayout.resolve(windowWidth: 1020)
        )
        router.selectTab(.pages)
        _ = router.push(.page(id: "p-old"), in: .pages)
        router.presentSheet(.search)
        let opened = router.openFromSheet(
            .route(tab: .pages, route: .page(id: "p-new"))
        )
        #expect(opened)
        router.finishSheetDismissal()
        #expect(router.selectedTab == .pages)
        #expect(router.path(for: .pages) == [.page(id: "p-new")])
        var compact = router
        compact.resize(toWidth: 600)
        #expect(compact.path(for: .pages) == [.page(id: "p-new")])
        var wide = compact
        wide.resize(toWidth: 1020)
        #expect(wide.layout.showsSplit)
        #expect(wide.currentRoute(for: .pages) == .page(id: "p-new"))
        #expect(wide.path(for: .pages) == [.page(id: "p-new")])
    }

    @Test func widthThresholdsAndSelectionAfterResize() {
        let compact = WorkspaceLayout.resolve(windowWidth: 819, isMac: false)
        #expect(compact.kind == .compact)
        #expect(compact.sidebarWidth == 0)
        #expect(!compact.showsSplit)
        let wide = WorkspaceLayout.resolve(windowWidth: 820, isMac: false)
        #expect(wide.kind == .wide)
        #expect(wide.sidebarWidth == 260)
        #expect(wide.remainingWidth == 560)
        #expect(!wide.showsSplit)
        #expect(!WorkspaceLayout.showsSplit(remainingWidth: 759))
        #expect(WorkspaceLayout.showsSplit(remainingWidth: 760))
        let justBelow = WorkspaceLayout.resolve(windowWidth: 1019, isMac: false)
        #expect(justBelow.remainingWidth == 759)
        #expect(!justBelow.showsSplit)
        let split = WorkspaceLayout.resolve(windowWidth: 1020, isMac: false)
        #expect(split.remainingWidth == 760)
        #expect(split.showsSplit)
        #expect(split.listWidth == 300)
        #expect(split.detailWidth == 459)
        #expect(split.detailWidth >= 420)
        #expect(split.dividerWidth == 1)
        let macSmall = WorkspaceLayout.resolve(windowWidth: 720, isMac: true)
        #expect(macSmall.kind == .wide)
        #expect(macSmall.sidebarWidth == 236)
        #expect(macSmall.remainingWidth == 484)
        #expect(!macSmall.showsSplit)
        let macWide = WorkspaceLayout.resolve(windowWidth: 1200, isMac: true)
        #expect(macWide.sidebarWidth == 236)
        #expect(macWide.showsSplit)

        var router = WorkspaceRouter(selectedTab: .chat)
        router.openChat(.side(id: "c-storage"))
        _ = router.push(.task(id: "t-5"), in: .chat)
        router.selectTab(.tasks)
        _ = router.push(.routine(id: "r-2"), in: .tasks)
        router.setAnchor("tasks-scroll", for: "tasks")
        router.resize(toWidth: 819)
        #expect(router.layout.kind == .compact)
        #expect(router.selectedTab == .tasks)
        #expect(router.path(for: .tasks) == [.routine(id: "r-2")])
        #expect(router.path(for: .chat) == [.task(id: "t-5")])
        #expect(router.chatPlace == .side(id: "c-storage"))
        router.resize(toWidth: 820)
        #expect(router.layout.kind == .wide)
        #expect(router.selectedTab == .tasks)
        #expect(router.path(for: .tasks) == [.routine(id: "r-2")])
        #expect(router.anchor(for: "tasks") == "tasks-scroll")
        router.resize(toWidth: 1020)
        #expect(router.layout.showsSplit)
        #expect(router.selectedTab == .tasks)
        #expect(router.path(for: .tasks) == [.routine(id: "r-2")])
        #expect(router.chatPlace == .side(id: "c-storage"))
    }
    @Test func wideContentPlanNeverSplitsChat() {
        #expect(WideContentPlan.resolve(tab: .chat, showsSplit: true) == .full)
        #expect(WideContentPlan.resolve(tab: .chat, showsSplit: false) == .full)
        #expect(WideContentPlan.resolve(tab: .tasks, showsSplit: true) == .split)
        #expect(WideContentPlan.resolve(tab: .tasks, showsSplit: false) == .pushed)
        #expect(WideContentPlan.resolve(tab: .pages, showsSplit: true) == .split)
        #expect(WideContentPlan.resolve(tab: .pages, showsSplit: false) == .pushed)
    }

    @Test func dirtyFormRegistryTracksRegisteredForms() async {
        let registry = DirtyFormRegistry()
        let probe = DirtyProbe()
        let registration = DirtyFormRegistration(
            id: "form-1",
            name: "Draft",
            isDirty: { probe.isDirty },
            save: {
                probe.saved += 1
                return true
            },
            discard: {
                probe.discarded += 1
                probe.isDirty = false
            }
        )
        registry.register(registration)
        #expect(registry.hasDirtyForm)
        #expect(registry.activeDirty()?.id == "form-1")
        registry.requestLeavePrompt()
        let prompt = registry.leavePromptToken
        #expect(prompt == 1)
        let saved = await registry.activeDirty()?.save() ?? false
        #expect(saved)
        #expect(probe.saved == 1)
        probe.isDirty = false
        #expect(!registry.hasDirtyForm)
        probe.isDirty = true
        registry.activeDirty()?.discard()
        #expect(probe.discarded == 1)
        #expect(!registry.hasDirtyForm)
        registry.unregister(id: "form-1")
        #expect(registry.dirtyRegistrations.isEmpty)
    }

}


@MainActor
private final class DirtyProbe {
    var isDirty = true
    var saved = 0
    var discarded = 0

    @Test func leaveGuardWaitsSavesDiscardsAndScopesHosts() async {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .standard),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        let workspace = runtime.workspace
        var cleanRan = false
        workspace.leave {
            cleanRan = true
        }
        #expect(cleanRan)
        #expect(workspace.pendingLeave(scope: .main) == nil)

        final class Probe {
            var dirty = true
            var saved = true
            var saveCount = 0
            var discardCount = 0
            var finishCount = 0
        }
        let probe = Probe()
        let registration = DirtyFormRegistration(
            id: "guard-form",
            name: "Draft",
            scope: .main,
            isDirty: { probe.dirty },
            canSave: { true },
            save: {
                probe.saveCount += 1
                if probe.saved {
                    probe.dirty = false
                }
                return probe.saved
            },
            discard: {
                probe.discardCount += 1
                probe.dirty = false
            },
            finish: {
                probe.finishCount += 1
            }
        )
        workspace.dirtyForms.register(registration)

        var left = 0
        workspace.leave {
            left += 1
        }
        #expect(left == 0)
        #expect(workspace.pendingLeave(scope: .main)?.registration.id == "guard-form")
        workspace.cancelPendingLeave(.main)
        #expect(workspace.pendingLeave(scope: .main) == nil)
        #expect(left == 0)
        #expect(workspace.dirtyForms.activeDirty(scope: .main)?.id == "guard-form")

        probe.saved = false
        workspace.leave {
            left += 1
        }
        await workspace.savePendingLeave(.main)
        #expect(probe.saveCount == 1)
        #expect(left == 0)
        #expect(workspace.pendingLeave(scope: .main) == nil)
        #expect(workspace.dirtyForms.hasDirtyForm(scope: .main))

        workspace.leave {
            left += 1
        }
        workspace.discardPendingLeave(.main)
        #expect(probe.discardCount == 1)
        #expect(left == 1)
        #expect(workspace.pendingLeave(scope: .main) == nil)
        #expect(!workspace.dirtyForms.hasDirtyForm(scope: .main))

        probe.dirty = true
        probe.saved = true
        workspace.dirtyForms.register(registration)
        workspace.leave {
            left += 1
        }
        await workspace.savePendingLeave(.main)
        #expect(left == 2)
        #expect(workspace.pendingLeave(scope: .main) == nil)
        #expect(probe.finishCount == 0)

        let settingsRegistration = DirtyFormRegistration(
            id: "settings-form",
            name: "Settings draft",
            scope: .settings,
            isDirty: { true },
            canSave: { true },
            save: { true },
            discard: {},
            finish: {}
        )
        workspace.dirtyForms.register(settingsRegistration)
        var mainStillRan = false
        workspace.leave(.main) {
            mainStillRan = true
        }
        #expect(mainStillRan)
        #expect(workspace.pendingLeave(scope: .main) == nil)
        #expect(workspace.dirtyForms.hasDirtyForm(scope: .settings))
        var settingsRan = false
        workspace.leave(.settings) {
            settingsRan = true
        }
        #expect(!settingsRan)
        #expect(workspace.pendingLeave(scope: .settings)?.registration.id == "settings-form")
        workspace.cancelPendingLeave(.settings)
        #expect(workspace.pendingLeave(scope: .settings) == nil)
    }
}
