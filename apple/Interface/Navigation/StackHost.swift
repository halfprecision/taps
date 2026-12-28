import SwiftUI

@MainActor
enum ScreenRouteBuilder {
    static func root(for tab: RootTab, workspace: Workspace) -> AnyView {
        switch tab {
        case .chat:
            return AnyView(ChatScreen(workspace: workspace))
        case .tasks:
            return AnyView(TasksScreen(workspace: workspace))
        case .pages:
            return AnyView(PagesScreen(workspace: workspace))
        }
    }

    static func destination(_ route: Route, workspace: Workspace) -> AnyView {
        switch route {
        case .task(let id):
            return AnyView(TaskDetailScreen(taskId: id, workspace: workspace))
        case .page(let id):
            return AnyView(PageReader(pageId: id, workspace: workspace))
        case .routines:
            return AnyView(RoutinesScreen(workspace: workspace))
        case .routine(let id):
            return AnyView(RoutineDetail(routineId: id, workspace: workspace))
        }
    }

    static func destination(_ destination: Destination, workspace: Workspace) -> AnyView {
        switch destination {
        case .chat:
            return root(for: .chat, workspace: workspace)
        case .tasks:
            return root(for: .tasks, workspace: workspace)
        case .pages:
            return root(for: .pages, workspace: workspace)
        case .connectors:
            return AnyView(ConnectorsScreen(workspace: workspace))
        case .memory:
            return AnyView(MemoryScreen(workspace: workspace))
        }
    }
}


#if os(iOS)
import UIKit

struct StackHost: UIViewControllerRepresentable {
    let path: [RouteToken]
    let root: () -> AnyView
    let destination: (Route) -> AnyView
    let onPop: () -> Void
    let canBeginPop: (CGPoint) -> Bool

    @Environment(\.style) private var style
    @Environment(\.openURL) private var openURL
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    private func configured<V: View>(_ view: V) -> AnyView {
        AnyView(
            view
                .environment(\.style, style)
                .environment(\.openURL, openURL)
                .environment(\.layoutDirection, layoutDirection)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.colorScheme, colorScheme)
        )
    }

    private func configuredRoot() -> AnyView {
        configured(root())
    }

    private func configuredDestination(_ route: Route) -> AnyView {
        configured(destination(route))
    }

    @MainActor
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
        var parent: StackHost
        let navigationController = UINavigationController()
        private let rootController: UIHostingController<AnyView>
        private var controllers: [UUID: UIHostingController<AnyView>] = [:]
        private var syncedIDs: [UUID] = []
        private var hasSynced = false
        private var isSyncing = false
        private var isTransitioning = false
        private var isInteractivePopInProgress = false
        private var pendingSync = false
        private var transitionGeneration = 0

        init(_ parent: StackHost) {
            self.parent = parent
            self.rootController = UIHostingController(rootView: parent.configuredRoot())
            super.init()
            rootController.safeAreaRegions = .container
        }

        private func makeController(for route: Route) -> UIHostingController<AnyView> {
            let controller = UIHostingController(rootView: parent.configuredDestination(route))
            controller.safeAreaRegions = .container
            return controller
        }

        func updateDirection() {
            navigationController.view.semanticContentAttribute = parent.layoutDirection == .rightToLeft
                ? .forceRightToLeft
                : .forceLeftToRight
        }

        func configure() {
            updateDirection()
            navigationController.setNavigationBarHidden(true, animated: false)
            navigationController.delegate = self
            navigationController.interactivePopGestureRecognizer?.isEnabled = true
            navigationController.interactivePopGestureRecognizer?.delegate = self
            navigationController.interactiveContentPopGestureRecognizer?.isEnabled = true
            navigationController.interactiveContentPopGestureRecognizer?.delegate = self
            navigationController.setViewControllers([rootController], animated: false)
            syncedIDs = []
            controllers = [:]
            hasSynced = false
        }

        func updateEnvironmentAndSync() {
            updateDirection()
            rootController.rootView = parent.configuredRoot()
            for token in parent.path {
                controllers[token.id]?.rootView = parent.configuredDestination(token.route)
            }
            sync()
        }

        func sync() {
            let targetIDs = parent.path.map(\.id)
            if targetIDs == syncedIDs {
                hasSynced = true
                return
            }
            if isTransitioning || isInteractivePopInProgress {
                pendingSync = true
                return
            }
            if !hasSynced {
                var nextControllers: [UUID: UIHostingController<AnyView>] = [:]
                var stack: [UIViewController] = [rootController]
                for token in parent.path {
                    let controller = controllers[token.id]
                        ?? makeController(for: token.route)
                    nextControllers[token.id] = controller
                    stack.append(controller)
                }
                isSyncing = true
                navigationController.setViewControllers(stack, animated: false)
                isSyncing = false
                controllers = nextControllers
                syncedIDs = targetIDs
                hasSynced = true
                return
            }
            var common = 0
            while common < min(syncedIDs.count, targetIDs.count),
                  syncedIDs[common] == targetIDs[common] {
                common += 1
            }
            if targetIDs.count < syncedIDs.count, common == targetIDs.count {
                let targetController = targetIDs.last.flatMap { controllers[$0] }
                    ?? rootController
                let keptIDs = Set(syncedIDs.prefix(targetIDs.count))
                controllers = controllers.filter { keptIDs.contains($0.key) }
                syncedIDs = targetIDs
                isSyncing = true
                navigationController.popToViewController(targetController, animated: true)
                isSyncing = false
                return
            }
            if targetIDs.count > syncedIDs.count, common == syncedIDs.count {
                var keptControllers: [UUID: UIHostingController<AnyView>] = [:]
                for id in syncedIDs {
                    if let controller = controllers[id] {
                        keptControllers[id] = controller
                    }
                }
                var toPush: [UIHostingController<AnyView>] = []
                for token in parent.path[common...] {
                    let controller = controllers[token.id]
                        ?? makeController(for: token.route)
                    keptControllers[token.id] = controller
                    toPush.append(controller)
                }
                controllers = keptControllers
                syncedIDs = targetIDs
                isSyncing = true
                for (index, controller) in toPush.enumerated() {
                    let animated = index == toPush.count - 1
                    navigationController.pushViewController(controller, animated: animated)
                }
                isSyncing = false
                return
            }
            var nextControllers: [UUID: UIHostingController<AnyView>] = [:]
            var stack: [UIViewController] = [rootController]
            for token in parent.path {
                let controller = controllers[token.id]
                    ?? makeController(for: token.route)
                nextControllers[token.id] = controller
                stack.append(controller)
            }
            isSyncing = true
            navigationController.setViewControllers(stack, animated: true)
            isSyncing = false
            controllers = nextControllers
            syncedIDs = targetIDs
        }

        func navigationController(
            _ navigationController: UINavigationController,
            willShow viewController: UIViewController,
            animated: Bool
        ) {
            guard animated, let coordinator = navigationController.transitionCoordinator else {
                return
            }
            transitionGeneration += 1
            let generation = transitionGeneration
            isTransitioning = true
            let interactive = coordinator.isInteractive
            if interactive {
                isInteractivePopInProgress = true
            }
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                guard let self, generation == self.transitionGeneration else {
                    return
                }
                self.isTransitioning = false
                self.isInteractivePopInProgress = false
                _ = context.isCancelled
                if self.pendingSync {
                    self.pendingSync = false
                    self.sync()
                }
            }
        }

        func navigationController(
            _ navigationController: UINavigationController,
            didShow viewController: UIViewController,
            animated: Bool
        ) {
            isTransitioning = false
            isInteractivePopInProgress = false
            if isSyncing {
                return
            }
            let expected = syncedIDs.count + 1
            let actual = navigationController.viewControllers.count
            if actual < expected {
                let removed = expected - actual
                for _ in 0..<removed {
                    if let id = syncedIDs.popLast() {
                        controllers.removeValue(forKey: id)
                    }
                    parent.onPop()
                }
            }
            if pendingSync {
                pendingSync = false
                sync()
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard navigationController.viewControllers.count > 1,
                  !isTransitioning,
                  !isSyncing else {
                return false
            }
            let point = gestureRecognizer.location(in: self.navigationController.view)
            guard parent.canBeginPop(point) else {
                return false
            }
            let view = self.navigationController.view!
            var current = view.hitTest(point, with: nil)
            while let candidate = current {
                if let scrollView = candidate as? UIScrollView,
                   scrollView.contentSize.width > scrollView.bounds.width + 1 {
                    return false
                }
                if let textView = candidate as? UITextView, textView.isFirstResponder {
                    return false
                }
                if let field = candidate as? UITextField, field.isFirstResponder {
                    return false
                }
                current = candidate.superview
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        context.coordinator.configure()
        context.coordinator.updateEnvironmentAndSync()
        return context.coordinator.navigationController
    }

    func updateUIViewController(
        _ uiViewController: UINavigationController,
        context: Context
    ) {
        context.coordinator.parent = self
        context.coordinator.updateEnvironmentAndSync()
    }
}
#else
struct StackHost: View {
    let path: [RouteToken]
    let root: () -> AnyView
    let destination: (Route) -> AnyView
    let onPop: () -> Void
    let canBeginPop: (CGPoint) -> Bool

    var body: some View {
        NavigationStack(
            path: Binding(
                get: { path },
                set: { newPath in
                    if newPath.count < path.count {
                        for _ in 0..<(path.count - newPath.count) {
                            onPop()
                        }
                    }
                }
            )
        ) {
            root()
                .navigationDestination(for: RouteToken.self) { token in
                    destination(token.route)
                }
        }
    }
}
#endif
