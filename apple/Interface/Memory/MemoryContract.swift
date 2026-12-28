import Foundation
import Observation
import TapsCore

enum MemoryScope: Codable, Equatable, Hashable, Sendable {
    case shared
    case bot(String)

    var botId: String? {
        switch self {
        case .shared:
            return nil
        case .bot(let id):
            return id
        }
    }

    var isShared: Bool {
        if case .shared = self {
            return true
        }
        return false
    }

    var key: String {
        switch self {
        case .shared:
            return "shared"
        case .bot(let id):
            return "bot:\(id)"
        }
    }
}

struct DemoMemoryProvenance: Codable, Equatable, Hashable, Sendable {
    let origin: MemoryOrigin
    let sourceChatId: String?
    let sourceMessageId: String?
    let sourceQuote: String?

    init(
        origin: MemoryOrigin = .user,
        sourceChatId: String? = nil,
        sourceMessageId: String? = nil,
        sourceQuote: String? = nil
    ) {
        self.origin = origin
        self.sourceChatId = sourceChatId
        self.sourceMessageId = sourceMessageId
        self.sourceQuote = sourceQuote
    }
}

enum DemoMemoryGroup: String, CaseIterable, Codable, Identifiable, Equatable, Hashable, Sendable {
    case rules
    case profile
    case world
    case workstreams
    case notes
    case finishedProjects
    case other

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .rules:
            return "Rules"
        case .profile:
            return "About you"
        case .world:
            return "People, places and things"
        case .workstreams:
            return "Projects"
        case .notes:
            return "Notes"
        case .finishedProjects:
            return "Finished projects"
        case .other:
            return "Other"
        }
    }

    static func from(path: String) -> DemoMemoryGroup {
        if path == "rules" {
            return .rules
        }
        if path == "profile" {
            return .profile
        }
        if path == "world" || path.hasPrefix("world/") {
            return .world
        }
        if path == "workstreams" || path.hasPrefix("workstreams/") {
            return .workstreams
        }
        if path == "notes" {
            return .notes
        }
        if path == "archive" || path.hasPrefix("archive/") {
            return .finishedProjects
        }
        return .other
    }

    static let editableCases: [DemoMemoryGroup] = [
        .profile,
        .rules,
        .world,
        .workstreams,
        .notes,
    ]
}

enum DemoMemoryPath: Sendable {
    static func slug(from name: String) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        let folded = name
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: locale)
            .lowercased(with: locale)
        var scalars: [Unicode.Scalar] = []
        var pendingSeparator = false
        for scalar in folded.unicodeScalars {
            if isASCIIAlphanumeric(scalar) || scalar == "-" || scalar == "_" {
                if pendingSeparator && !scalars.isEmpty && scalar != "-" && scalars.last != "-" {
                    scalars.append("-")
                }
                pendingSeparator = false
                if scalar == "-" && scalars.last == "-" {
                    continue
                }
                scalars.append(scalar)
            } else {
                pendingSeparator = true
            }
        }
        while let first = scalars.first, !isASCIIAlphanumeric(first) {
            scalars.removeFirst()
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        var result = String(view)
        if result.count > 64 {
            result = String(result.prefix(64))
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    static func path(for group: DemoMemoryGroup, name: String) -> String {
        let slug = slug(from: name)
        switch group {
        case .rules:
            return "rules"
        case .profile:
            return "profile"
        case .notes, .other:
            return "notes"
        case .world:
            return slug.isEmpty ? "world" : "world/\(slug)"
        case .workstreams:
            return slug.isEmpty ? "workstreams" : "workstreams/\(slug)"
        case .finishedProjects:
            return slug.isEmpty ? "archive" : "archive/\(slug)"
        }
    }

    static func defaultTitle(from body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: { $0.isWhitespace }).prefix(6)
        let joined = words.map(String.init).joined(separator: " ")
        if joined.count > 200 {
            return String(joined.prefix(200))
        }
        return joined
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 97 && scalar.value <= 122)
    }
}

enum MemoryExpiry: Sendable {
    static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    static var utcTimeZone: TimeZone {
        TimeZone(secondsFromGMT: 0) ?? TimeZone(identifier: "UTC") ?? .current
    }

    static func formatDisplay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = utcCalendar
        formatter.timeZone = utcTimeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    static func formatUntil(_ date: Date) -> String {
        "Until \(formatDisplay(date))"
    }

    static func dateString(from date: Date) -> String {
        let components = utcCalendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func utcDate(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return utcCalendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }
}

struct MemoryItem: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let scope: MemoryScope
    let path: String
    let title: String
    let body: String
    let status: MemoryStatus
    let confidence: MemoryConfidence
    let provenance: DemoMemoryProvenance
    let expiresAt: Date?
    let archivedAt: Date?
    let archiveReason: MemoryArchiveReason?
    let supersededBy: String?
    let createdAt: Date
    let updatedAt: Date

    init(
        id: String,
        scope: MemoryScope,
        path: String,
        title: String,
        body: String,
        status: MemoryStatus = .active,
        confidence: MemoryConfidence = .confirmed,
        provenance: DemoMemoryProvenance = DemoMemoryProvenance(),
        expiresAt: Date? = nil,
        archivedAt: Date? = nil,
        archiveReason: MemoryArchiveReason? = nil,
        supersededBy: String? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.scope = scope
        self.path = path
        self.title = title
        self.body = body
        self.status = status
        self.confidence = confidence
        self.provenance = provenance
        self.expiresAt = expiresAt
        self.archivedAt = archivedAt
        self.archiveReason = archiveReason
        self.supersededBy = supersededBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var botId: String? {
        scope.botId
    }

    var isShared: Bool {
        scope.isShared
    }

    var group: DemoMemoryGroup {
        DemoMemoryGroup.from(path: path)
    }

    var isVisibleInArchive: Bool {
        !(archiveReason?.isHiddenInArchive ?? false)
    }

    var formattedExpiresAt: String? {
        expiresAt.map(MemoryExpiry.formatDisplay)
    }

    var formattedUntil: String? {
        expiresAt.map(MemoryExpiry.formatUntil)
    }

    func withConfidence(_ confidence: MemoryConfidence) -> MemoryItem {
        MemoryItem(
            id: id,
            scope: scope,
            path: path,
            title: title,
            body: body,
            status: status,
            confidence: confidence,
            provenance: provenance,
            expiresAt: expiresAt,
            archivedAt: archivedAt,
            archiveReason: archiveReason,
            supersededBy: supersededBy,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    func archived(
        at date: Date,
        reason: MemoryArchiveReason
    ) -> MemoryItem {
        MemoryItem(
            id: id,
            scope: scope,
            path: path,
            title: title,
            body: body,
            status: .archived,
            confidence: confidence,
            provenance: provenance,
            expiresAt: expiresAt,
            archivedAt: date,
            archiveReason: reason,
            supersededBy: supersededBy,
            createdAt: createdAt,
            updatedAt: date
        )
    }

    func restored(at date: Date) -> MemoryItem {
        MemoryItem(
            id: id,
            scope: scope,
            path: path,
            title: title,
            body: body,
            status: .active,
            confidence: .confirmed,
            provenance: provenance,
            expiresAt: expiresAt,
            archivedAt: nil,
            archiveReason: nil,
            supersededBy: nil,
            createdAt: createdAt,
            updatedAt: date
        )
    }
}

struct DemoMemorySection: Equatable, Sendable, Identifiable {
    let group: DemoMemoryGroup
    let items: [MemoryItem]

    var id: DemoMemoryGroup {
        group
    }

    init(group: DemoMemoryGroup, items: [MemoryItem]) {
        self.group = group
        self.items = items
    }
}

struct DemoMemorySettings: Equatable, Sendable {
    var scopeKey: String
    var botId: String?
    var learningPaused: Bool
    var allowSensitive: Bool
    var memoryProvider: String?
    var memoryModel: String?
    var learningWatermark: Date?
    var generation: Int
    var forgetGeneration: Int
    var updatedAt: Date?

    init(
        scopeKey: String,
        botId: String?,
        learningPaused: Bool = false,
        allowSensitive: Bool = false,
        memoryProvider: String? = nil,
        memoryModel: String? = nil,
        learningWatermark: Date? = nil,
        generation: Int = 0,
        forgetGeneration: Int = 0,
        updatedAt: Date? = nil
    ) {
        self.scopeKey = scopeKey
        self.botId = botId
        self.learningPaused = learningPaused
        self.allowSensitive = allowSensitive
        self.memoryProvider = memoryProvider
        self.memoryModel = memoryModel
        self.learningWatermark = learningWatermark
        self.generation = generation
        self.forgetGeneration = forgetGeneration
        self.updatedAt = updatedAt
    }

    static func empty(botId: String?) -> DemoMemorySettings {
        DemoMemorySettings(scopeKey: botId ?? "global", botId: botId)
    }
}

enum MemoryDraftProblem: Equatable, Sendable {
    case emptyBody
    case bodyTooLong
    case titleTooLong
    case endDateInPast
    case unchanged

    var message: String {
        switch self {
        case .emptyBody:
            return "Write something to remember."
        case .bodyTooLong:
            return "Keep the memory to 4,000 characters or fewer."
        case .titleTooLong:
            return "Keep the title to 200 characters or fewer."
        case .endDateInPast:
            return "Choose today or a later date."
        case .unchanged:
            return "Nothing was changed."
        }
    }
}

struct MemoryDraft: Equatable, Sendable {
    static let titleLimit = 200
    static let bodyLimit = 4000

    var body: String
    var title: String
    var group: DemoMemoryGroup
    var hasEndDate: Bool
    var endDate: Date
    let original: MemoryItem?

    init() {
        self.body = ""
        self.title = ""
        self.group = .profile
        self.hasEndDate = false
        self.endDate = Self.defaultEndDate()
        self.original = nil
    }

    init(editing memory: MemoryItem) {
        self.body = memory.body
        self.title = memory.title
        self.group = memory.group
        self.hasEndDate = memory.expiresAt != nil
        self.endDate = memory.expiresAt ?? Self.defaultEndDate()
        self.original = memory
    }

    var isEditing: Bool {
        original != nil
    }

    var trimmedBody: String {
        body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var resolvedTitle: String {
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        let fallback = DemoMemoryPath.defaultTitle(from: trimmedBody)
        return fallback.isEmpty ? "Memory" : fallback
    }

    var resolvedPath: String {
        DemoMemoryPath.path(for: group, name: resolvedTitle)
    }

    var hasChanges: Bool {
        guard let original else {
            return !trimmedBody.isEmpty
                || !trimmedTitle.isEmpty
                || group != .profile
                || hasEndDate
        }
        if trimmedBody != original.body.trimmingCharacters(in: .whitespacesAndNewlines) {
            return true
        }
        if trimmedTitle != original.title.trimmingCharacters(in: .whitespacesAndNewlines) {
            return true
        }
        if group != original.group {
            return true
        }
        let originalHasEndDate = original.expiresAt != nil
        if hasEndDate != originalHasEndDate {
            return true
        }
        if hasEndDate,
           let originalEndDate = original.expiresAt,
           MemoryExpiry.dateString(from: endDate)
               != MemoryExpiry.dateString(from: originalEndDate) {
            return true
        }
        return false
    }

    var canSave: Bool {
        validationProblem(now: Date()) == nil && (!isEditing || hasChanges)
    }

    func validationProblem(now: Date = Date()) -> MemoryDraftProblem? {
        if trimmedBody.isEmpty {
            return .emptyBody
        }
        if trimmedBody.count > Self.bodyLimit {
            return .bodyTooLong
        }
        if trimmedTitle.count > Self.titleLimit {
            return .titleTooLong
        }
        if hasEndDate,
           MemoryExpiry.dateString(from: endDate)
               < MemoryExpiry.dateString(from: now) {
            return .endDateInPast
        }
        if isEditing && !hasChanges {
            return .unchanged
        }
        return nil
    }

    func makeCreate(scope: MemoryScope, now: Date = Date()) -> MemoryItem? {
        guard validationProblem(now: now) == nil else {
            return nil
        }
        let expiry = hasEndDate ? endDate : nil
        return MemoryItem(
            id: "",
            scope: scope,
            path: resolvedPath,
            title: resolvedTitle,
            body: trimmedBody,
            status: .active,
            confidence: .confirmed,
            provenance: DemoMemoryProvenance(),
            expiresAt: expiry,
            createdAt: now,
            updatedAt: now
        )
    }

    func makesEditChange(current: MemoryItem) -> Bool {
        resolvedTitle != current.title
            || resolvedPath != current.path
            || trimmedBody != current.body
            || group != current.group
            || hasEndDate != (current.expiresAt != nil)
            || (hasEndDate && current.expiresAt.map {
                MemoryExpiry.dateString(from: endDate) != MemoryExpiry.dateString(from: $0)
            } == true)
    }

    func expiryValue() -> Date? {
        hasEndDate ? endDate : nil
    }

    private static func defaultEndDate() -> Date {
        let future = Date().addingTimeInterval(30 * 24 * 60 * 60)
        let components = MemoryExpiry.utcCalendar.dateComponents([.year, .month, .day], from: future)
        return MemoryExpiry.utcDate(
            year: components.year ?? 2027,
            month: components.month ?? 1,
            day: components.day ?? 1
        )
    }
}

struct DemoMemorySettingsPatch: Equatable, Sendable {
    enum BoolChange: Equatable, Sendable {
        case keep
        case set(Bool)
        case clear
    }

    enum ModelChange: Equatable, Sendable {
        case keep
        case set(provider: String, model: String)
        case clear
    }

    var learningPaused: BoolChange
    var allowSensitive: BoolChange
    var model: ModelChange

    init(
        learningPaused: BoolChange = .keep,
        allowSensitive: BoolChange = .keep,
        model: ModelChange = .keep
    ) {
        self.learningPaused = learningPaused
        self.allowSensitive = allowSensitive
        self.model = model
    }

    var isEmpty: Bool {
        learningPaused == .keep && allowSensitive == .keep && model == .keep
    }
}

struct DemoMemoryUndoBanner: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let nonce: UUID
    let wasInferred: Bool
    let createdAt: Date
    let expiresAt: Date

    init(
        id: String,
        title: String,
        nonce: UUID = UUID(),
        wasInferred: Bool,
        createdAt: Date,
        expiresAt: Date
    ) {
        self.id = id
        self.title = title
        self.nonce = nonce
        self.wasInferred = wasInferred
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    var actionLabel: String {
        wasInferred ? "Restore as kept" : "Undo"
    }
}

enum DemoMemoryLoadProblem: Equatable, Sendable {
    case locked
    case serverNeedsUpdate
    case connection(ConnectionProblem)

    var title: String {
        switch self {
        case .locked:
            return "Memory is locked"
        case .serverNeedsUpdate:
            return "This server needs an update to show memories."
        case .connection(let problem):
            return problem.title
        }
    }

    var advice: String {
        switch self {
        case .locked:
            return "Use the sample access in this demo to see the saved memories."
        case .serverNeedsUpdate:
            return "Update the server, then try again."
        case .connection(let problem):
            return problem.advice
        }
    }
}

enum MemoryCopy {
    static let sampleAccessAction = "Use the sample access"
    static let emptyTitle = "Nothing saved yet."
    static let emptyText = "Taps remembers what you tell it, or add something yourself."
    static let limitNotice = "Showing the newest 200. Search to find older ones."
    static let staleMessage = "This memory changed. The list is up to date again."
    static let learningOn = "Learn from chats"
    static let learningExplanation =
        "This switch changes learning for every chat on your server."
    static let optionsRow = "Options and archive"
    static let sourceGone = "The original message is gone."

    static func noResults(query: String) -> String {
        "Nothing found for “\(query)”."
    }
}

@MainActor
protocol MemoryOperations: AnyObject {
    var toCheck: [MemoryItem] { get }
    var confirmed: [MemoryItem] { get }
    var archived: [MemoryItem] { get }
    var filteredToCheck: [MemoryItem] { get }
    var filteredGroups: [DemoMemorySection] { get }
    var settings: DemoMemorySettings? { get }
    var isLearningOn: Bool { get }
    var allowSensitive: Bool { get }
    var searchQuery: String { get set }
    var isLoading: Bool { get }
    var hasLoaded: Bool { get }
    var isLoadingArchive: Bool { get }
    var hasLoadedArchive: Bool { get }
    var archiveProblem: String? { get }
    var isLoadingDetail: Bool { get }
    var detailProblem: String? { get }
    var isSearchingRemote: Bool { get }
    var isWorking: Bool { get }
    var isSavingSettings: Bool { get }
    var loadProblem: DemoMemoryLoadProblem? { get }
    var inlineProblem: String? { get }
    var settingsProblem: String? { get }
    var formProblem: String? { get }
    var undoBanner: DemoMemoryUndoBanner? { get }
    var fetchedDetail: MemoryItem? { get }
    var activeForm: MemoryDraft? { get set }
    var hasUnsavedChanges: Bool { get }
    var hasSearchQuery: Bool { get }
    var hasNoSearchResults: Bool { get }
    var showsLimitNotice: Bool { get }
    var isEmpty: Bool { get }
    var needsSampleAccess: Bool { get }
    var canUndo: Bool { get }

    func updateSearchQuery(_ newQuery: String)
    func memory(id: String) -> MemoryItem?
    func orderedVisibleIds() -> [String]
    func load() async
    func refresh() async
    func loadSettings() async
    func loadArchive() async
    func loadMemory(id: String) async -> MemoryItem?
    func confirm(id: String) async -> Bool
    func archive(id: String) async -> Bool
    func undoArchive() async -> Bool
    func restore(id: String) async -> Bool
    func dismissUndoBanner()
    func delete(id: String) async -> Bool
    func beginNewMemory()
    func beginEdit(_ memory: MemoryItem)
    func discardForm()
    func saveForm() async -> MemoryItem?
    func setLearningEnabled(_ enabled: Bool) async
    func setAllowSensitive(_ allowed: Bool) async
    func setLearningModel(provider: String?, model: String?) async
    func exportFile() async -> ExportedFile?
    func setUndoFocused(_ focused: Bool)
    func useSampleAccess() async
}
