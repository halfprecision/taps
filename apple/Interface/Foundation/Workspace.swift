import Foundation
import Observation
import SwiftUI
import TapsCore

enum LocalSampleKind: String, Equatable, Sendable {
    case photo
    case file
}

struct LocalSample: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let kind: LocalSampleKind
    let draft: AttachmentDraft

    init(
        id: String,
        title: String,
        subtitle: String,
        kind: LocalSampleKind,
        draft: AttachmentDraft
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.draft = draft
    }
}

enum LocalPreviewKind: Codable, Hashable, Equatable, Sendable {
    case chatExport(chatId: String)
    case pageExport(pageId: String)
    case licences
    case sampleAttachment(name: String)
    case sharedText(title: String, text: String)
}

enum WorkspaceScrollRequest: Equatable, Sendable {
    case top(RootTab)
    case chatNewest
}

@MainActor
@Observable
final class WorkspaceChrome {
    var isDrawerOpen = false
    var wideDestination: Destination?
    var widePlaceCanPop = false
    @ObservationIgnored var widePlacePop: (@MainActor () -> Void)?
    @ObservationIgnored var widePlaceOwner: UUID?
    var isMacSidebarHidden = false
    var menuFocusRequest = 0
    var softwareKeyboardVisible = false
    var keyboardOverlap: CGFloat = 0
    var hasOpenRow = false
    var scrollRequest: WorkspaceScrollRequest?
    var modalOverlayCount = 0
    @ObservationIgnored var modalOverlayClose: (@MainActor () -> Void)?
    var windowHeight: CGFloat = 0
    var bottomSafeInset: CGFloat = 0
    var topSafeInset: CGFloat = 0

    var hasModalOverlay: Bool {
        modalOverlayCount > 0
    }

    @ObservationIgnored private var lastResetGeneration: Int?

    func resetNavigation(forGeneration generation: Int) {
        guard lastResetGeneration != generation else {
            return
        }
        lastResetGeneration = generation
        resetNavigation()
    }

    func resetNavigation() {
        isDrawerOpen = false
        wideDestination = nil
        widePlaceCanPop = false
        widePlacePop = nil
        widePlaceOwner = nil
        hasOpenRow = false
        scrollRequest = nil
        modalOverlayCount = 0
        modalOverlayClose = nil
        softwareKeyboardVisible = false
        keyboardOverlap = 0
        menuFocusRequest = 0
    }
}

struct WorkspaceScreenMetrics: Equatable, Sendable {
    var usesCompactShell = false
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var keyboardVisible = false

    func bottomReserve(isInnerPage: Bool) -> CGFloat {
        guard usesCompactShell, !isInnerPage else {
            return 0
        }
        if keyboardVisible {
            return Spacing.xs
        }
        let hasHomeIndicator = bottomInset > 0
        let barInset = GeometryTokens.bottomBarInset(hasHomeIndicator: hasHomeIndicator)
        let minimalGap = GeometryTokens.tabBarHeight + Spacing.xs + barInset - bottomInset
        return max(0, minimalGap)
    }
}

struct TaskFormSeed: Equatable, Sendable {
    let title: String
    let prompt: String

    init(title: String, prompt: String) {
        self.title = title
        self.prompt = prompt
    }
}

struct LocalPreviewDocument: Equatable, Sendable {
    let filename: String
    let title: String
    let contentTypeIdentifier: String
    let data: Data

    init(
        filename: String,
        title: String,
        contentTypeIdentifier: String,
        data: Data
    ) {
        self.filename = filename
        self.title = title
        self.contentTypeIdentifier = contentTypeIdentifier
        self.data = data
    }
}

@MainActor
protocol SettingsContract: AnyObject {
    var addressText: String { get set }
    var serverVersion: String? { get }
    var isReachable: Bool? { get }
    var isWorking: Bool { get }
    var problem: String? { get }
    var savedNote: Bool { get }
    var pendingAddress: String? { get }
    var addressWarning: String? { get }
    var webSearch: WebSearchSettingsModel { get }
    var connectors: ConnectorsModel { get }
    var availableProviders: [Provider] { get }
    var availableModels: [String] { get }

    func load() async
    func check() async
    func use(provider: String, model: String) async -> String?
    func requestAddressChange() -> String?
    func confirmAddressChange() async -> String?
    func cancelAddressChange()
}



enum PlacePresentation: Equatable, Sendable {
    case sheet
    case window
    case page
}

enum ConnectionCopy {
    static let unreachable = "Can't reach your server."

    static func isUnreachable(_ problem: ConnectionProblem) -> Bool {
        switch problem {
        case .offline, .cannotReach, .needsSecureAddress:
            return true
        case .invalidAddress, .notTaps, .server:
            return false
        }
    }

    static func isUnreachable(_ problem: DemoMemoryLoadProblem) -> Bool {
        if case .connection(let connection) = problem {
            return isUnreachable(connection)
        }
        return false
    }

    static func isUnreachable(text: String) -> Bool {
        text.hasPrefix("You're offline.")
            || text.hasPrefix("Can't reach the server.")
            || text.hasPrefix("This address needs https.")
    }

    static func message(_ problem: ConnectionProblem) -> String {
        if isUnreachable(problem) {
            return unreachable
        }
        return "\(problem.title). \(problem.advice)"
    }

    static func message(text: String) -> String {
        if isUnreachable(text: text) {
            return unreachable
        }
        return text
    }

    static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

enum LeaveScope: Equatable, Hashable, Sendable {
    case main
    case settings
}

struct PlaceNavigation: Sendable {
    let presentation: PlacePresentation
    let surface: InterfaceSurface
    let isRoot: Bool
    let canPop: Bool
    let push: @MainActor @Sendable (SheetRoute) -> Void
    let pop: @MainActor @Sendable () -> Void
    let close: @MainActor @Sendable () -> Void

    init(
        presentation: PlacePresentation = .sheet,
        surface: InterfaceSurface = .plane,
        isRoot: Bool = true,
        canPop: Bool = false,
        push: @escaping @MainActor @Sendable (SheetRoute) -> Void = { _ in },
        pop: @escaping @MainActor @Sendable () -> Void = {},
        close: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.presentation = presentation
        self.surface = surface
        self.isRoot = isRoot
        self.canPop = canPop
        self.push = push
        self.pop = pop
        self.close = close
    }

    @MainActor
    func finish() {
        if canPop {
            pop()
        } else {
            close()
        }
    }

    var leaveScope: LeaveScope {
        presentation == .window ? .settings : .main
    }
}

private struct PlaceNavigationKey: EnvironmentKey {
    static let defaultValue = PlaceNavigation()
}

extension EnvironmentValues {
    var placeNavigation: PlaceNavigation {
        get { self[PlaceNavigationKey.self] }
        set { self[PlaceNavigationKey.self] = newValue }
    }
}

enum PageDateGroup: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case today
    case thisWeek
    case earlier

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .today:
            return "Today"
        case .thisWeek:
            return "This week"
        case .earlier:
            return "Earlier"
        }
    }
}

struct PageListGroup: Identifiable, Equatable, Sendable {
    let group: PageDateGroup
    let pages: [PageListItem]

    var id: PageDateGroup {
        group
    }
}

enum PageListSections {
    static func group(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> PageDateGroup {
        if calendar.isDate(date, inSameDayAs: now) {
            return .today
        }
        if let week = calendar.dateInterval(of: .weekOfYear, for: now),
           week.contains(date) {
            return .thisWeek
        }
        return .earlier
    }

    static func groups(
        _ pages: [PageListItem],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PageListGroup] {
        var buckets: [PageDateGroup: [PageListItem]] = [:]
        for page in pages {
            let bucket = group(for: page.updatedAt, now: now, calendar: calendar)
            buckets[bucket, default: []].append(page)
        }
        return PageDateGroup.allCases.compactMap { bucket in
            guard let items = buckets[bucket], !items.isEmpty else {
                return nil
            }
            return PageListGroup(group: bucket, pages: items)
        }
    }

    static func timeText(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter.string(from: date)
    }

    static func editedText(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "Edited today"
        }
        if calendar.isDateInYesterday(date) {
            return "Edited yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return "Edited on \(formatter.string(from: date))"
    }
}

struct SearchDisplayGroup: Identifiable, Equatable, Sendable {
    let kind: SearchResultGroupKind
    let title: String
    let items: [SearchResult]

    var id: SearchResultGroupKind {
        kind
    }
}

enum SearchSections {
    static let order: [SearchResultGroupKind] = [
        .chatsAndMessages,
        .tasks,
        .pages,
        .memories,
    ]

    static func title(for kind: SearchResultGroupKind) -> String {
        switch kind {
        case .chatsAndMessages:
            return "Chats"
        case .tasks:
            return "Tasks"
        case .pages:
            return "Pages"
        case .memories:
            return "Memories"
        }
    }

    static func groups(from groups: [SearchResultGroup]) -> [SearchDisplayGroup] {
        order.compactMap { kind in
            guard let group = groups.first(where: { $0.kind == kind }),
                  !group.items.isEmpty else {
                return nil
            }
            return SearchDisplayGroup(
                kind: kind,
                title: title(for: kind),
                items: group.items
            )
        }
    }
}

struct ConnectorOffer: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let summary: String
    let detail: String
    let address: String?
    let available: Bool
    let note: String

    var preset: ConnectorPreset? {
        guard available else {
            return nil
        }
        return ConnectorPreset(
            id: id,
            name: name,
            url: address,
            addressPlaceholder: address,
            keyUrl: nil,
            hint: note
        )
    }
}

struct ConnectorLibrary: Equatable, Sendable {
    let attention: [Connector]
    let connected: [Connector]
    let available: [ConnectorOffer]
    let notPossible: [ConnectorOffer]

    var isEmpty: Bool {
        attention.isEmpty
            && connected.isEmpty
            && available.isEmpty
            && notPossible.isEmpty
    }
}

enum ConnectorRules {
    static func approvalNeedsConfirmation(
        from current: ConnectorApprovalMode,
        to next: ConnectorApprovalMode
    ) -> Bool {
        next == .never && current != .never
    }

    static func canChangeApproval(
        _ connector: Connector,
        canManage: Bool
    ) -> Bool {
        canManage && connector.supportsApproval
    }

    static func isAttention(_ connector: Connector) -> Bool {
        switch connector.status {
        case .error, .unknown:
            return true
        case .connected, .disabled, .disconnected:
            return false
        }
    }

    static func statusText(for connector: Connector) -> String {
        switch connector.status {
        case .connected:
            return "Connected"
        case .error:
            let message = connector.lastError?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return message.isEmpty ? "Couldn't connect" : message
        case .disabled:
            return "Turned off"
        case .disconnected:
            return "Not connected yet"
        case .unknown:
            return "Status unknown"
        }
    }

    static func folded(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    static func organize(
        connectors: [Connector],
        offers: [ConnectorOffer],
        query: String
    ) -> ConnectorLibrary {
        let needle = folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let matchingConnectors = connectors.filter { connector in
            guard !needle.isEmpty else {
                return true
            }
            if folded(connector.displayName).contains(needle) {
                return true
            }
            if let message = connector.lastError,
               folded(message).contains(needle) {
                return true
            }
            if let url = connector.url, folded(url).contains(needle) {
                return true
            }
            return connector.tools.contains { tool in
                folded(tool.name).contains(needle)
                    || folded(tool.description).contains(needle)
                    || folded(tool.offeredAs).contains(needle)
            }
        }
        let matchingOffers = offers.filter { offer in
            guard !needle.isEmpty else {
                return true
            }
            return folded(offer.name).contains(needle)
                || folded(offer.summary).contains(needle)
                || folded(offer.detail).contains(needle)
                || folded(offer.note).contains(needle)
        }
        return ConnectorLibrary(
            attention: matchingConnectors.filter { isAttention($0) },
            connected: matchingConnectors.filter { !isAttention($0) },
            available: matchingOffers.filter(\.available),
            notPossible: matchingOffers.filter { !$0.available }
        )
    }
}

struct DirtyFormRegistration {
    let id: String
    let name: String
    let scope: LeaveScope
    let isDirty: @MainActor () -> Bool
    let canSave: @MainActor () -> Bool
    let save: @MainActor () async -> Bool
    let discard: @MainActor () -> Void
    let finish: @MainActor () -> Void

    init(
        id: String,
        name: String,
        scope: LeaveScope = .main,
        isDirty: @escaping @MainActor () -> Bool,
        canSave: @escaping @MainActor () -> Bool = { true },
        save: @escaping @MainActor () async -> Bool,
        discard: @escaping @MainActor () -> Void,
        finish: @escaping @MainActor () -> Void = {}
    ) {
        self.id = id
        self.name = name
        self.scope = scope
        self.isDirty = isDirty
        self.canSave = canSave
        self.save = save
        self.discard = discard
        self.finish = finish
    }
}

@MainActor
@Observable
final class DirtyFormRegistry {
    private(set) var registrations: [DirtyFormRegistration] = []
    private(set) var revision = 0
    private(set) var leavePromptToken = 0

    var dirtyRegistrations: [DirtyFormRegistration] {
        registrations.filter { $0.isDirty() }
    }

    var hasDirtyForm: Bool {
        registrations.contains { $0.isDirty() }
    }

    func hasDirtyForm(scope: LeaveScope) -> Bool {
        registrations.contains { $0.scope == scope && $0.isDirty() }
    }

    func activeDirty(scope: LeaveScope) -> DirtyFormRegistration? {
        registrations.reversed().first { $0.scope == scope && $0.isDirty() }
    }

    func register(_ registration: DirtyFormRegistration) {
        registrations.removeAll { $0.id == registration.id }
        registrations.append(registration)
        revision += 1
    }

    func unregister(id: String) {
        let before = registrations.count
        registrations.removeAll { $0.id == id }
        if registrations.count != before {
            revision += 1
        }
    }

    func refresh() {
        revision += 1
    }

    func activeDirty() -> DirtyFormRegistration? {
        activeDirty(scope: .main)
    }

    func requestLeavePrompt() {
        leavePromptToken += 1
        revision += 1
    }
}

struct PendingLeaveRequest {
    let registration: DirtyFormRegistration
    let action: @MainActor () -> Void
}

@MainActor
@Observable
final class Workspace {
    let session: SessionModel
    let connectors: ConnectorsModel
    let webSearch: WebSearchSettingsModel
    let settings: any SettingsContract
    let memory: any MemoryOperations
    let flick: FlickStore
    var router: WorkspaceRouter
    let activity: ActivityIndex
    let decisions: DecisionController
    let dirtyForms = DirtyFormRegistry()
    var chrome: WorkspaceChrome?
    var screenMetrics = WorkspaceScreenMetrics()
    var newTaskSeed: TaskFormSeed?
    let renameChat: @MainActor (String, String) async throws -> Chat
    let loadFullFacts: @MainActor (String) async throws -> [ApprovalFact]
    let reconcileDecision: @MainActor (String) async -> DecisionReconciliation
    let decisionReceipt: @MainActor (String) async -> DecisionReceipt?
    let localSamples: @MainActor () -> [LocalSample]
    let preparePreview: @MainActor (LocalPreviewKind) async -> LocalPreviewDocument?
    var demoGroup: (@MainActor () -> AnyView)?
    private(set) var mainLeaveRequest: PendingLeaveRequest?
    private(set) var settingsLeaveRequest: PendingLeaveRequest?
    let currentAppearance: @MainActor () -> AppearanceChoice
    let connectorOffers: @MainActor () -> [ConnectorOffer]
    let changeAppearance: @MainActor (AppearanceChoice) -> Void
    let resetDemo: @MainActor () async -> Void
    let hasUnsavedEdits: @MainActor () -> Bool

    init(
        session: SessionModel,
        connectors: ConnectorsModel,
        webSearch: WebSearchSettingsModel,
        settings: any SettingsContract,
        memory: any MemoryOperations,
        flick: FlickStore,
        router: WorkspaceRouter,
        activity: ActivityIndex,
        renameChat: @escaping @MainActor (String, String) async throws -> Chat,
        loadFullFacts: @escaping @MainActor (String) async throws -> [ApprovalFact],
        reconcileDecision: @escaping @MainActor (String) async -> DecisionReconciliation,
        decisionReceipt: @escaping @MainActor (String) async -> DecisionReceipt?,
        answerApproval: @escaping @MainActor (Approval, ApprovalAnswer) async -> Void,
        decisionFeedback: @escaping @MainActor () -> Void,
        now: @escaping @MainActor () -> Date,
        localSamples: @escaping @MainActor () -> [LocalSample],
        preparePreview: @escaping @MainActor (LocalPreviewKind) async -> LocalPreviewDocument?,
        demoGroup: (@MainActor () -> AnyView)? = nil,
        currentAppearance: @escaping @MainActor () -> AppearanceChoice = { .system },
        connectorOffers: @escaping @MainActor () -> [ConnectorOffer] = { [] },
        changeAppearance: @escaping @MainActor (AppearanceChoice) -> Void = { _ in },
        resetDemo: @escaping @MainActor () async -> Void = {},
        hasUnsavedEdits: @escaping @MainActor () -> Bool = { false }
    ) {
        self.session = session
        self.connectors = connectors
        self.webSearch = webSearch
        self.settings = settings
        self.memory = memory
        self.flick = flick
        self.router = router
        self.activity = activity
        self.renameChat = renameChat
        self.loadFullFacts = loadFullFacts
        self.reconcileDecision = reconcileDecision
        self.decisionReceipt = decisionReceipt
        self.localSamples = localSamples
        self.preparePreview = preparePreview
        self.demoGroup = demoGroup
        self.currentAppearance = currentAppearance
        self.connectorOffers = connectorOffers
        self.changeAppearance = changeAppearance
        self.resetDemo = resetDemo
        self.hasUnsavedEdits = hasUnsavedEdits
        self.decisions = DecisionController(
            dependencies: DecisionDependencies(
                answer: answerApproval,
                loadFullFacts: loadFullFacts,
                reconcile: reconcileDecision,
                receipt: decisionReceipt,
                feedback: decisionFeedback,
                now: now
            )
        )
    }

    var appearanceChoice: AppearanceChoice {
        currentAppearance()
    }

    var showsSplitList: Bool {
        guard router.layout.kind == .wide, chrome?.wideDestination == nil else {
            return false
        }
        let sidebarHidden = chrome?.isMacSidebarHidden == true
        let remaining = max(
            0,
            router.layout.windowWidth - (sidebarHidden ? 0 : router.layout.sidebarWidth)
        )
        return WorkspaceLayout.showsSplit(remainingWidth: remaining)
    }

    func openDetailRoute(_ route: Route, in tab: RootTab) {
        if showsSplitList {
            router.select(route, in: tab)
        } else {
            _ = router.push(route, in: tab)
        }
    }

    func isSplitFirstDetail(tab: RootTab, route: Route) -> Bool {
        showsSplitList
            && router.selectedTab == tab
            && router.path(for: tab).count == 1
            && router.currentRoute(for: tab) == route
    }

    func pendingLeave(scope: LeaveScope) -> PendingLeaveRequest? {
        scope == .settings ? settingsLeaveRequest : mainLeaveRequest
    }

    func leave(
        _ scope: LeaveScope = .main,
        then action: @escaping @MainActor () -> Void
    ) {
        guard let dirty = dirtyForms.activeDirty(scope: scope) else {
            action()
            return
        }
        let request = PendingLeaveRequest(
            registration: dirty,
            action: action
        )
        switch scope {
        case .main:
            mainLeaveRequest = request
        case .settings:
            settingsLeaveRequest = request
        }
    }

    func cancelPendingLeave(_ scope: LeaveScope = .main) {
        switch scope {
        case .main:
            mainLeaveRequest = nil
        case .settings:
            settingsLeaveRequest = nil
        }
    }

    func discardPendingLeave(_ scope: LeaveScope = .main) {
        guard let request = pendingLeave(scope: scope) else {
            return
        }
        cancelPendingLeave(scope)
        request.registration.discard()
        dirtyForms.unregister(id: request.registration.id)
        request.action()
    }

    func savePendingLeave(_ scope: LeaveScope = .main) async {
        guard let request = pendingLeave(scope: scope) else {
            return
        }
        cancelPendingLeave(scope)
        await save(request)
    }

    /// Clears the question at once, so the alert can't come back while the save runs.
    func beginSavingPendingLeave(_ scope: LeaveScope = .main) {
        guard let request = pendingLeave(scope: scope) else {
            return
        }
        cancelPendingLeave(scope)
        Task { @MainActor in
            await save(request)
        }
    }

    private func save(_ request: PendingLeaveRequest) async {
        let saved = await request.registration.save()
        if saved {
            dirtyForms.unregister(id: request.registration.id)
            request.action()
        } else {
            dirtyForms.refresh()
        }
    }

    func requestSheetClose() {
        guard router.hasSheet else {
            return
        }
        leave(.main) {
            _ = self.router.dismissSheet(force: true)
        }
    }

    @ObservationIgnored private var retired = false

    var isRetired: Bool {
        retired
    }

    func retire() {
        retired = true
    }
}
