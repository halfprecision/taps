import CoreGraphics
import Foundation
import Observation

public enum TaskSheetMode: Hashable, Sendable, Identifiable {
    case new
    case editRoutine(id: String)

    public var id: String {
        switch self {
        case .new:
            return "new"
        case .editRoutine(let id):
            return "edit-\(id)"
        }
    }
}

@MainActor
@Observable
public final class NavigationModel {
    public enum ChatPlace: Equatable, Sendable {
        case main
        case side(String)
        case draft
    }

    public enum Overlay: Equatable, Sendable {
        case search
        case settings
    }

    public var section: AppSection = .chat
    public var chatPlace: ChatPlace = .main
    public var isSidebarOpen: Bool = false
    public var isSidebarVisible: Bool = true
    public var overlay: Overlay?
    public var openTaskId: String?
    public var openPageId: String?
    public var isAddingConnector: Bool = false
    public var isShowingMemory: Bool = false
    public var openMemoryId: String?
    public var showingAllRoutines: Bool = false
    public var openRoutineId: String?
    public var taskReturnRoutineId: String?
    public var targetMessageId: String?
    public var taskSheetMode: TaskSheetMode?
    public private(set) var shownTabLabel: AppSection?
    public private(set) var hoveredTab: AppSection?
    public private(set) var tabScrubProgress: CGFloat?
    public private(set) var isConfirmingLeave = false

    @ObservationIgnored public var hasUnsavedEdits: @MainActor () -> Bool = { false }
    @ObservationIgnored private var pendingLeave: (@MainActor () -> Void)?

    public var visibleTabLabel: AppSection? {
        hoveredTab ?? shownTabLabel
    }

    public var isScrubbingTabs: Bool {
        tabScrubProgress != nil
    }

    public var activeTabProgress: CGFloat {
        tabScrubProgress ?? CGFloat(section.index)
    }

    public var displayedSection: AppSection {
        hoveredTab ?? section
    }

    private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var labelTask: Task<Void, Never>?

    public init(
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.pause = pause
    }

    public func select(_ section: AppSection) {
        leave { [weak self] in
            self?.selectNow(section)
        }
    }

    public func openMainChat(messageId: String? = nil) {
        leave { [weak self] in
            self?.openMainChatNow(messageId: messageId)
        }
    }

    public func openSideChat(id: String, messageId: String? = nil) {
        leave { [weak self] in
            self?.openSideChatNow(id: id, messageId: messageId)
        }
    }

    public func openDraft() {
        leave { [weak self] in
            self?.openDraftNow()
        }
    }

    public func openPage(id: String) {
        leave { [weak self] in
            self?.openPageNow(id: id)
        }
    }

    public func openTask(id: String) {
        leave { [weak self] in
            self?.openTaskNow(id: id)
        }
    }

    public func closePage() {
        leave { [weak self] in
            self?.closePageNow()
        }
    }

    public func openMemory(id: String? = nil) {
        leave { [weak self] in
            self?.openMemoryNow(id: id)
        }
    }

    public func closeMemory() {
        leave { [weak self] in
            self?.closeMemoryNow()
        }
    }

    public func confirmLeave() {
        let action = pendingLeave
        pendingLeave = nil
        isConfirmingLeave = false
        action?()
    }

    public func cancelLeave() {
        pendingLeave = nil
        isConfirmingLeave = false
    }

    public func hideLeavePrompt() {
        isConfirmingLeave = false
    }

    public func hoverTab(_ section: AppSection?) {
        if hoveredTab != section {
            hoveredTab = section
        }
    }

    public func scrubTab(progress: CGFloat, hovered: AppSection) {
        tabScrubProgress = progress
        if hoveredTab != hovered {
            hoveredTab = hovered
        }
    }

    public func endTabScrub(target: AppSection?) {
        tabScrubProgress = nil
        hoveredTab = nil
        if let target, target != section {
            select(target)
        }
    }

    public func openSearch() {
        overlay = .search
    }

    public func openSettings() {
        overlay = .settings
    }

    public func closeOverlay() {
        overlay = nil
    }

    public func reset() {
        pendingLeave = nil
        isConfirmingLeave = false
        cancelTabLabel()
        section = .chat
        chatPlace = .main
        isSidebarOpen = false
        isSidebarVisible = true
        overlay = nil
        openTaskId = nil
        openPageId = nil
        isShowingMemory = false
        openMemoryId = nil
        targetMessageId = nil
        isAddingConnector = false
        clearRoutineNavigation()
        shownTabLabel = nil
    }

    private func leave(_ action: @escaping @MainActor () -> Void) {
        if hasUnsavedEdits() {
            pendingLeave = action
            isConfirmingLeave = true
            return
        }
        action()
    }

    private func selectNow(_ section: AppSection) {
        let changed = self.section != section
        isAddingConnector = false
        isShowingMemory = false
        openMemoryId = nil
        isSidebarOpen = false
        openTaskId = nil
        openPageId = nil
        targetMessageId = nil
        clearRoutineNavigation()
        overlay = nil
        self.section = section
        if section == .chat {
            chatPlace = .main
        }
        cancelTabLabel()
        guard changed, section != .chat else {
            return
        }
        shownTabLabel = section
        let pause = self.pause
        let target = section
        labelTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.waitAndClearTabLabel(target, pause: pause)
        }
    }

    private func openMainChatNow(messageId: String?) {
        cancelTabLabel()
        isAddingConnector = false
        isShowingMemory = false
        openMemoryId = nil
        section = .chat
        chatPlace = .main
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = nil
        targetMessageId = messageId
        clearRoutineNavigation()
    }

    private func openSideChatNow(id: String, messageId: String?) {
        cancelTabLabel()
        isAddingConnector = false
        isShowingMemory = false
        openMemoryId = nil
        section = .chat
        chatPlace = .side(id)
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = nil
        targetMessageId = messageId
        clearRoutineNavigation()
    }

    private func openDraftNow() {
        cancelTabLabel()
        isAddingConnector = false
        isShowingMemory = false
        openMemoryId = nil
        section = .chat
        chatPlace = .draft
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = nil
        targetMessageId = nil
        clearRoutineNavigation()
    }

    private func openPageNow(id: String) {
        cancelTabLabel()
        isAddingConnector = false
        clearRoutineNavigation()
        isShowingMemory = false
        openMemoryId = nil
        section = .pages
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = id
        targetMessageId = nil
    }

    private func openTaskNow(id: String) {
        cancelTabLabel()
        isAddingConnector = false
        clearRoutineNavigation()
        section = .tasks
        openTaskId = id
        openPageId = nil
        isShowingMemory = false
        openMemoryId = nil
        targetMessageId = nil
        isSidebarOpen = false
        overlay = nil
    }

    private func closePageNow() {
        cancelTabLabel()
        openPageId = nil
    }

    private func openMemoryNow(id: String?) {
        cancelTabLabel()
        isAddingConnector = false
        clearRoutineNavigation()
        overlay = nil
        isSidebarOpen = false
        openTaskId = nil
        openPageId = nil
        targetMessageId = nil
        isShowingMemory = true
        openMemoryId = id
    }

    private func closeMemoryNow() {
        cancelTabLabel()
        isShowingMemory = false
        openMemoryId = nil
    }

    private func clearRoutineNavigation() {
        showingAllRoutines = false
        openRoutineId = nil
        taskReturnRoutineId = nil
        taskSheetMode = nil
    }

    private func waitAndClearTabLabel(
        _ target: AppSection,
        pause: @escaping @Sendable (Duration) async throws -> Void
    ) async {
        do {
            try await pause(Motion.tabLabelVisible)
        } catch {
            return
        }
        guard !Task.isCancelled else {
            return
        }
        if shownTabLabel == target {
            shownTabLabel = nil
        }
    }

    private func cancelTabLabel() {
        labelTask?.cancel()
        labelTask = nil
        shownTabLabel = nil
        hoveredTab = nil
        tabScrubProgress = nil
    }
}
