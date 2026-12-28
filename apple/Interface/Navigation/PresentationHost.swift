import SwiftUI
import TapsCore

private struct PresentedSheet: Identifiable {
    let id: String
    let route: SheetRoute
}

struct SheetRouteView: View {
    let workspace: Workspace
    let route: SheetRoute
    var onQuestionHeightChange: ((CGFloat) -> Void)? = nil

    var body: some View {
        switch route {
        case .question(let approvalId):
            QuestionSheet(
                workspace: workspace,
                approvalId: approvalId,
                onHeightChange: onQuestionHeightChange
            )
        case .connectors:
            ConnectorsScreen(workspace: workspace)
        case .connector(let id):
            ConnectorDetail(connectorId: id, workspace: workspace)
        case .connectorAdd(let presetId):
            ConnectorForm(workspace: workspace, mode: .add(presetId: presetId))
        case .connectorEdit(let id):
            ConnectorForm(workspace: workspace, mode: .edit(id: id))
        case .memory:
            MemoryScreen(workspace: workspace)
        case .memoryDetail(let id):
            MemoryDetail(memoryId: id, workspace: workspace)
        case .memoryOptions:
            MemoryOptions(workspace: workspace)
        case .memoryForm(let memoryId):
            MemoryForm(memoryId: memoryId, workspace: workspace)
        case .settings:
            SettingsScreen(workspace: workspace)
        case .settingsMemory:
            MemoryScreen(workspace: workspace)
        case .webSearch:
            SettingsDetails(workspace: workspace)
        case .licences:
            LocalPreview(kind: .licences, workspace: workspace)
        case .flick:
            FlickScreen(workspace: workspace)
        case .search:
            SearchScreen(workspace: workspace)
        case .newTask:
            WorkForm(mode: .newTask, workspace: workspace)
        case .newRoutine:
            WorkForm(mode: .newRoutine, workspace: workspace)
        case .routine(let id):
            RoutineDetail(routineId: id, workspace: workspace)
        case .routineEditor(let id):
            WorkForm(mode: .routine(id: id), workspace: workspace)
        case .pageEditor(let pageId):
            PageForm(pageId: pageId, workspace: workspace)
        case .pageHistory(let pageId):
            PageHistoryView(pageId: pageId, workspace: workspace)
        case .chatRename(let chatId):
            ChatRenameSheet(chatId: chatId, workspace: workspace)
        case .localPreview(let kind):
            LocalPreview(kind: kind, workspace: workspace)
        }
    }
}


struct PresentationHost: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var questionHeight: CGFloat = GeometryTokens.questionSheetMinimumHeight

    private var sheetBinding: Binding<PresentedSheet?> {
        Binding(
            get: {
                guard let first = workspace.router.sheetStack.first else {
                    return nil
                }
                return PresentedSheet(
                    id: String(describing: first),
                    route: first
                )
            },
            set: { newValue in
                if newValue == nil {
                    workspace.requestSheetClose()
                }
            }
        )
    }

    private var questionDetents: Set<PresentationDetent> {
        guard let route = workspace.router.topSheet, route.isQuestion else {
            return [.large]
        }
        if dynamicTypeSize.isAccessibilitySize {
            return [.large]
        }
        let available = max(
            GeometryTokens.questionSheetMinimumHeight,
            chrome.windowHeight - 44
        )
        let height = min(
            max(questionHeight, GeometryTokens.questionSheetMinimumHeight),
            available
        )
        return [.height(height)]
    }

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .sheet(
                item: sheetBinding,
                onDismiss: {
                    if workspace.router.hasSheet {
                        workspace.requestSheetClose()
                        return
                    }
                    workspace.router.finishSheetDismissal()
                }
            ) { presented in
                SheetStackView(
                    workspace: workspace,
                    rootRoute: presented.route,
                    onQuestionHeightChange: { height in
                        let clamped = max(
                            GeometryTokens.questionSheetMinimumHeight,
                            height
                        )
                        if abs(questionHeight - clamped) > 0.5 {
                            questionHeight = clamped
                        }
                    }
                )
                .presentationDetents(questionDetents)
                .presentationDragIndicator(
                    (workspace.router.topSheet ?? presented.route).isQuestion
                        ? .visible
                        : .hidden
                )
                .interactiveDismissDisabled(
                    workspace.dirtyForms.hasDirtyForm(scope: .main)
                )
                .background(style.plane.color.ignoresSafeArea())
                .leaveGuardAlert(workspace: workspace, scope: .main)
                .modifier(LinkNote())
            }
    }
}

private struct SheetStackView: View {
    let workspace: Workspace
    let rootRoute: SheetRoute
    let onQuestionHeightChange: (CGFloat) -> Void

    private var pathBinding: Binding<[SheetRoute]> {
        Binding(
            get: {
                Array(workspace.router.sheetStack.dropFirst())
            },
            set: { newPath in
                let targetCount = newPath.count + 1
                while workspace.router.sheetStack.count > targetCount {
                    _ = workspace.router.popSheet()
                }
                let existingCount = workspace.router.sheetStack.count
                if newPath.count + 1 > existingCount {
                    for route in newPath.dropFirst(max(0, existingCount - 1)) {
                        workspace.router.pushSheet(route)
                    }
                }
            }
        )
    }

    var body: some View {
        NavigationStack(path: pathBinding) {
            view(for: rootRoute, isRoot: true)
                .navigationDestination(for: SheetRoute.self) { route in
                    view(for: route, isRoot: false)
                }
        }
        .onKeyPress(.escape) {
            workspace.requestSheetClose()
            return .handled
        }
        .accessibilityAction(.escape) {
            workspace.requestSheetClose()
        }
    }

    private func navigation(isRoot: Bool) -> PlaceNavigation {
        PlaceNavigation(
            presentation: .sheet,
            surface: .plane,
            isRoot: isRoot,
            canPop: !isRoot,
            push: { route in
                workspace.router.pushSheet(route)
            },
            pop: {
                _ = workspace.router.popSheet()
            },
            close: {
                workspace.requestSheetClose()
            }
        )
    }

    @ViewBuilder
    private func view(for route: SheetRoute, isRoot: Bool) -> some View {
        SheetRouteView(
            workspace: workspace,
            route: route,
            onQuestionHeightChange: onQuestionHeightChange
        )
            .environment(\.placeNavigation, navigation(isRoot: isRoot))
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
    }
}

@MainActor
@Observable
private final class LocalPlaceModel {
    var root: SheetRoute
    var path: [SheetRoute] = []
    let presentation: PlacePresentation

    init(root: SheetRoute, presentation: PlacePresentation) {
        self.root = root
        self.presentation = presentation
    }

    func push(_ route: SheetRoute) {
        path.append(route)
    }

    func pop() {
        guard !path.isEmpty else {
            return
        }
        path.removeLast()
    }

    func reset(to newRoot: SheetRoute) {
        root = newRoot
        path = []
    }
}

struct PlaceStackHost: View {
    let workspace: Workspace
    let root: SheetRoute
    let presentation: PlacePresentation
    var chrome: WorkspaceChrome? = nil

    @State private var model: LocalPlaceModel
    @State private var ownerID = UUID()

    init(
        workspace: Workspace,
        root: SheetRoute,
        presentation: PlacePresentation,
        chrome: WorkspaceChrome? = nil
    ) {
        self.workspace = workspace
        self.root = root
        self.presentation = presentation
        self.chrome = chrome
        _model = State(
            initialValue: LocalPlaceModel(
                root: root,
                presentation: presentation
            )
        )
    }

    var body: some View {
        let _ = model.path
        let _ = model.root
        NavigationStack(
            path: Binding(
                get: { model.path },
                set: { newPath in
                    model.path = newPath
                }
            )
        ) {
            view(for: model.root, isRoot: true)
                .navigationDestination(for: SheetRoute.self) { route in
                    view(for: route, isRoot: false)
                }
        }
        .onChange(of: root) { _, newRoot in
            model.reset(to: newRoot)
        }
        .onKeyPress(.escape) {
            guard presentation == .window, !model.path.isEmpty else {
                return .ignored
            }
            workspace.leave(.settings) {
                model.pop()
            }
            return .handled
        }
        .onAppear {
            syncWidePlaceState()
        }
        .onChange(of: model.path) { _, _ in
            syncWidePlaceState()
        }
        .onDisappear {
            guard presentation == .page,
                  let chrome,
                  chrome.widePlaceOwner == ownerID else {
                return
            }
            chrome.widePlaceCanPop = false
            chrome.widePlacePop = nil
            chrome.widePlaceOwner = nil
        }
    }

    private func syncWidePlaceState() {
        guard presentation == .page, let chrome else {
            return
        }
        chrome.widePlaceOwner = ownerID
        chrome.widePlaceCanPop = !model.path.isEmpty
        let model = self.model
        chrome.widePlacePop = {
            model.pop()
        }
    }

    private func navigation(isRoot: Bool) -> PlaceNavigation {
        let model = self.model
        let workspace = self.workspace
        return PlaceNavigation(
            presentation: presentation,
            surface: presentation == .page ? .canvas : .plane,
            isRoot: isRoot,
            canPop: !isRoot,
            push: { route in
                model.push(route)
            },
            pop: {
                model.pop()
            },
            close: {
                if presentation == .sheet {
                    workspace.requestSheetClose()
                } else {
                    model.pop()
                }
            }
        )
    }

    @ViewBuilder
    private func view(for route: SheetRoute, isRoot: Bool) -> some View {
        SheetRouteView(workspace: workspace, route: route)
            .environment(\.placeNavigation, navigation(isRoot: isRoot))
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
    }
}

struct SettingsWindowHost: View {
    let workspace: Workspace

    var body: some View {
        PlaceStackHost(
            workspace: workspace,
            root: .settings,
            presentation: .window
        )
        .leaveGuardAlert(workspace: workspace, scope: .settings)
        .focusedSceneValue(\.leaveScope, .settings)
    }
}

struct LinkNote: ViewModifier {
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .environment(
                \.openURL,
                OpenURLAction { _ in
                    isPresented = true
                    return .handled
                }
            )
            .alert("Not in this demo", isPresented: $isPresented) {
                Button("Close", role: .cancel) {}
            } message: {
                Text("Links don't open in the demo.")
            }
    }
}

@MainActor
@Observable
private final class ChatRenameModel {
    var title = ""
    var original = ""
    var problem: String?
    var isSaving = false

    var isDirty: Bool {
        title != original
    }
}

private struct ChatRenameSheet: View {
    let chatId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @State private var model = ChatRenameModel()
    @FocusState private var isNameFocused: Bool

    private var registrationID: String {
        "chat-rename-\(chatId)"
    }

    private var currentTitle: String {
        if let main = workspace.session.mainChat.chat, main.id == chatId {
            return main.title
        }
        return workspace.session.sideChats.first { $0.id == chatId }?.title ?? ""
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { model.title },
            set: { newValue in
                model.title = newValue
                model.problem = nil
                workspace.dirtyForms.refresh()
            }
        )
    }

    private var canSave: Bool {
        let trimmed = model.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != model.original && !model.isSaving
    }

    var body: some View {
        ScreenFrame(
            title: "Rename chat",
            surface: .plane,
            leading: AnyView(
                TextAction(title: "Cancel") {
                    workspace.requestSheetClose()
                }
            ),
            trailing: AnyView(
                HeaderSave(isEnabled: canSave) {
                    Task {
                        if await save() {
                            workspace.router.dismissSheet(force: true)
                        }
                    }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                TextField("Chat name", text: titleBinding)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .padding(.horizontal, Spacing.md)
                    .frame(minHeight: GeometryTokens.rowOneLine)
                    .focused($isNameFocused)
                    .background(
                        style.group.color,
                        in: TokenShape(spec: .field())
                    )
                    .overlay {
                        TokenShape(spec: .field())
                            .stroke(style.line.color, lineWidth: style.hairlineWidth)
                    }
                    .appFieldFocusRing(isFocused: isNameFocused, shape: .field)
                if let problem = model.problem {
                    Text(problem)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .accessibilityLabel("Error: \(problem)")
                }
                Spacer()
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
        }
        .onAppear {
            if model.original.isEmpty && model.title.isEmpty {
                let title = currentTitle
                model.original = title
                model.title = title
            }
            workspace.dirtyForms.register(
                DirtyFormRegistration(
                    id: registrationID,
                    name: model.original.isEmpty ? "chat" : model.original,
                    isDirty: { model.isDirty },
                    canSave: { canSave },
                    save: { await save() },
                    discard: {
                        model.title = model.original
                        model.problem = nil
                        workspace.dirtyForms.refresh()
                    },
                    finish: {
                        workspace.requestSheetClose()
                    }
                )
            )
        }
        .onDisappear {
            workspace.dirtyForms.unregister(id: registrationID)
        }
    }

    @MainActor
    private func save() async -> Bool {
        let trimmed = model.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            model.problem = "Give the chat a name."
            workspace.dirtyForms.refresh()
            return false
        }
        guard trimmed != model.original else {
            model.title = trimmed
            return true
        }
        guard !model.isSaving else {
            return false
        }
        model.isSaving = true
        model.problem = nil
        defer {
            model.isSaving = false
        }
        do {
            _ = try await workspace.renameChat(chatId, trimmed)
            model.original = trimmed
            model.title = trimmed
            workspace.dirtyForms.refresh()
            return true
        } catch is CancellationError {
            return false
        } catch {
            model.problem = Self.plainError(error)
            workspace.dirtyForms.refresh()
            return false
        }
    }

    private static func plainError(_ error: any Error) -> String {
        if let taps = error as? TapsClientError,
           case .server(status: _, code: _, message: let message) = taps,
           let message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        return "The chat couldn't be renamed. Try again."
    }
}
