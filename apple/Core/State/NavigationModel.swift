import CoreGraphics
import Foundation
import Observation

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
    public private(set) var shownTabLabel: AppSection?
    public private(set) var hoveredTab: AppSection?

    public var visibleTabLabel: AppSection? {
        hoveredTab ?? shownTabLabel
    }

    private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var labelTask: Task<Void, Never>?

    public init(
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.pause = pause
    }

    public func select(_ section: AppSection) {
        let changed = self.section != section
        isSidebarOpen = false
        openTaskId = nil
        openPageId = nil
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

    public func openMainChat() {
        cancelTabLabel()
        section = .chat
        chatPlace = .main
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = nil
    }

    public func openSideChat(id: String) {
        cancelTabLabel()
        section = .chat
        chatPlace = .side(id)
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = nil
    }

    public func openDraft() {
        cancelTabLabel()
        section = .chat
        chatPlace = .draft
        isSidebarOpen = false
        overlay = nil
        openTaskId = nil
        openPageId = nil
    }

    public func hoverTab(_ section: AppSection?) {
        if hoveredTab != section {
            hoveredTab = section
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
        cancelTabLabel()
        section = .chat
        chatPlace = .main
        isSidebarOpen = false
        isSidebarVisible = true
        overlay = nil
        openTaskId = nil
        openPageId = nil
        shownTabLabel = nil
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
    }
}
