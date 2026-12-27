import Foundation

public enum MemoryStatus: String, Codable, Equatable, Hashable, Sendable {
    case active
    case archived
}

public enum MemoryConfidence: String, Codable, Equatable, Hashable, Sendable {
    case confirmed
    case inferred
}

public enum MemoryOrigin: String, Codable, Equatable, Hashable, Sendable {
    case user
    case tool
    case auto
    case imported = "import"

    public var displayLabel: String {
        switch self {
        case .auto:
            return "Taps, by itself"
        case .tool:
            return "Taps, when you asked"
        case .user:
            return "You"
        case .imported:
            return "Imported"
        }
    }
}

public enum MemoryArchiveReason: String, Codable, Equatable, Hashable, Sendable {
    case manual
    case expired
    case duplicate
    case superseded
    case obsolete
    case contradicted
    case stale

    public var isHiddenInArchive: Bool {
        self == .superseded || self == .duplicate
    }

    public var displayLabel: String {
        switch self {
        case .manual:
            return "Archived"
        case .expired:
            return "Expired"
        case .obsolete:
            return "Outdated"
        case .contradicted:
            return "Contradicted"
        case .stale:
            return "Stale"
        case .duplicate:
            return "Duplicate"
        case .superseded:
            return "Replaced"
        }
    }
}

public struct MemoryProvenance: Decodable, Equatable, Hashable, Sendable {
    public let origin: MemoryOrigin
    public let sourceChatId: String?
    public let sourceMessageId: String?
    public let sourceQuote: String?

    public init(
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

public enum MemoryGroup: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case rules
    case profile
    case world
    case workstreams
    case notes
    case finishedProjects
    case other

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .rules:
            return "Rules"
        case .profile:
            return "About you"
        case .world:
            return "People, places & things"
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

    public static func from(path: String) -> MemoryGroup {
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

    public static let editableCases: [MemoryGroup] = [
        .profile,
        .rules,
        .world,
        .workstreams,
        .notes,
    ]
}

public enum MemoryPath: Sendable {
    public static func slug(from name: String) -> String {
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

    public static func path(for group: MemoryGroup, name: String) -> String {
        let slug = slug(from: name)
        switch group {
        case .rules:
            return "rules"
        case .profile:
            return "profile"
        case .notes:
            return "notes"
        case .world:
            return slug.isEmpty ? "world" : "world/\(slug)"
        case .workstreams:
            return slug.isEmpty ? "workstreams" : "workstreams/\(slug)"
        case .finishedProjects:
            return slug.isEmpty ? "archive" : "archive/\(slug)"
        case .other:
            return "notes"
        }
    }

    public static func defaultTitle(from body: String) -> String {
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

public enum MemoryExpiresAt: Sendable {
    public static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    public static var utcTimeZone: TimeZone {
        TimeZone(secondsFromGMT: 0) ?? TimeZone(identifier: "UTC") ?? .current
    }

    public static func formatDisplay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = utcCalendar
        formatter.timeZone = utcTimeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    public static func formatUntil(_ date: Date) -> String {
        "Until \(formatDisplay(date))"
    }

    public static func dateString(from date: Date) -> String {
        let components = utcCalendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func utcDate(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return utcCalendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }
}

public struct MemoryRecord: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let botId: String?
    public let path: String
    public let title: String
    public let body: String
    public let status: MemoryStatus
    public let confidence: MemoryConfidence
    public let provenance: MemoryProvenance
    public let expiresAt: Date?
    public let archivedAt: Date?
    public let archiveReason: MemoryArchiveReason?
    public let supersededBy: String?
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        botId: String?,
        path: String,
        title: String,
        body: String,
        status: MemoryStatus = .active,
        confidence: MemoryConfidence = .confirmed,
        provenance: MemoryProvenance = MemoryProvenance(),
        expiresAt: Date? = nil,
        archivedAt: Date? = nil,
        archiveReason: MemoryArchiveReason? = nil,
        supersededBy: String? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.botId = botId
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

    public var isShared: Bool {
        botId == nil
    }

    public var group: MemoryGroup {
        MemoryGroup.from(path: path)
    }

    public var isVisibleInArchive: Bool {
        !(archiveReason?.isHiddenInArchive ?? false)
    }

    public var formattedExpiresAt: String? {
        expiresAt.map(MemoryExpiresAt.formatDisplay)
    }

    public var formattedUntil: String? {
        expiresAt.map(MemoryExpiresAt.formatUntil)
    }

    public func withConfidence(_ confidence: MemoryConfidence) -> MemoryRecord {
        MemoryRecord(
            id: id,
            botId: botId,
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
}

public struct MemorySection: Equatable, Sendable, Identifiable {
    public let group: MemoryGroup
    public let items: [MemoryRecord]

    public var id: MemoryGroup {
        group
    }

    public init(group: MemoryGroup, items: [MemoryRecord]) {
        self.group = group
        self.items = items
    }
}

public struct MemorySettings: Decodable, Equatable, Sendable {
    public var scopeKey: String
    public var botId: String?
    public var learningPaused: Bool
    public var allowSensitive: Bool
    public var memoryProvider: String?
    public var memoryModel: String?
    public var learningWatermark: Date?
    public var generation: Int
    public var forgetGeneration: Int
    public var updatedAt: Date?

    public init(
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

    public static func empty(botId: String?) -> MemorySettings {
        MemorySettings(scopeKey: botId ?? "global", botId: botId)
    }
}

public struct MemoryCreate: Encodable, Equatable, Sendable {
    public var botId: String?
    public var path: String
    public var title: String
    public var body: String
    public var expiresAt: String?

    public init(
        botId: String?,
        path: String,
        title: String,
        body: String,
        expiresAt: String? = nil
    ) {
        self.botId = botId
        self.path = path
        self.title = title
        self.body = body
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case botId
        case path
        case title
        case body
        case expiresAt
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let botId {
            try container.encode(botId, forKey: .botId)
        } else {
            try container.encodeNil(forKey: .botId)
        }
        try container.encode(path, forKey: .path)
        try container.encode(title, forKey: .title)
        try container.encode(body, forKey: .body)
        if let expiresAt {
            try container.encode(expiresAt, forKey: .expiresAt)
        }
    }
}

public struct MemoryPatch: Encodable, Equatable, Sendable {
    public enum ExpiryChange: Equatable, Sendable {
        case keep
        case set(String)
        case remove
    }

    public var path: String?
    public var title: String?
    public var body: String?
    public var expiresAt: ExpiryChange

    public init(
        path: String? = nil,
        title: String? = nil,
        body: String? = nil,
        expiresAt: ExpiryChange = .keep
    ) {
        self.path = path
        self.title = title
        self.body = body
        self.expiresAt = expiresAt
    }

    public var isEmpty: Bool {
        path == nil && title == nil && body == nil && expiresAt == .keep
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case title
        case body
        case expiresAt
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let path {
            try container.encode(path, forKey: .path)
        }
        if let title {
            try container.encode(title, forKey: .title)
        }
        if let body {
            try container.encode(body, forKey: .body)
        }
        switch expiresAt {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .expiresAt)
        case .remove:
            try container.encodeNil(forKey: .expiresAt)
        }
    }
}

public struct MemorySettingsPatch: Encodable, Equatable, Sendable {
    public enum BoolChange: Equatable, Sendable {
        case keep
        case set(Bool)
        case clear
    }

    public enum ModelChange: Equatable, Sendable {
        case keep
        case set(provider: String, model: String)
        case clear
    }

    public var learningPaused: BoolChange
    public var allowSensitive: BoolChange
    public var model: ModelChange

    public init(
        learningPaused: BoolChange = .keep,
        allowSensitive: BoolChange = .keep,
        model: ModelChange = .keep
    ) {
        self.learningPaused = learningPaused
        self.allowSensitive = allowSensitive
        self.model = model
    }

    public var isEmpty: Bool {
        learningPaused == .keep && allowSensitive == .keep && model == .keep
    }

    private enum CodingKeys: String, CodingKey {
        case learningPaused
        case allowSensitive
        case memoryProvider
        case memoryModel
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch learningPaused {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .learningPaused)
        case .clear:
            try container.encodeNil(forKey: .learningPaused)
        }
        switch allowSensitive {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .allowSensitive)
        case .clear:
            try container.encodeNil(forKey: .allowSensitive)
        }
        switch model {
        case .keep:
            break
        case .set(let provider, let model):
            try container.encode(provider, forKey: .memoryProvider)
            try container.encode(model, forKey: .memoryModel)
        case .clear:
            try container.encodeNil(forKey: .memoryProvider)
            try container.encodeNil(forKey: .memoryModel)
        }
    }
}

public struct MemoryFormDraft: Equatable, Sendable {
    public var body: String
    public var title: String
    public var group: MemoryGroup
    public var hasEndDate: Bool
    public var endDate: Date
    public var original: MemoryRecord?

    public init() {
        self.body = ""
        self.title = ""
        self.group = .profile
        self.hasEndDate = false
        self.endDate = Self.defaultEndDate()
        self.original = nil
    }

    public init(editing memory: MemoryRecord) {
        self.body = memory.body
        self.title = memory.title
        self.group = memory.group
        self.hasEndDate = memory.expiresAt != nil
        self.endDate = memory.expiresAt ?? Self.defaultEndDate()
        self.original = memory
    }

    public var isEditing: Bool {
        original != nil
    }

    public var hasChanges: Bool {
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
           MemoryExpiresAt.dateString(from: endDate)
               != MemoryExpiresAt.dateString(from: originalEndDate) {
            return true
        }
        return false
    }

    public var canSave: Bool {
        !trimmedBody.isEmpty && (!isEditing || hasChanges)
    }

    public func makeCreate(botId: String) -> MemoryCreate {
        let finalTitle = resolvedTitle
        return MemoryCreate(
            botId: botId,
            path: MemoryPath.path(for: group, name: finalTitle),
            title: finalTitle,
            body: trimmedBody,
            expiresAt: hasEndDate ? MemoryExpiresAt.dateString(from: endDate) : nil
        )
    }

    public func makePatch() -> MemoryPatch {
        guard let original else {
            return MemoryPatch(
                path: MemoryPath.path(for: group, name: resolvedTitle),
                title: resolvedTitle,
                body: trimmedBody,
                expiresAt: hasEndDate
                    ? .set(MemoryExpiresAt.dateString(from: endDate))
                    : .remove
            )
        }
        var patch = MemoryPatch()
        if group != original.group {
            patch.path = MemoryPath.path(for: group, name: resolvedTitle)
        }
        if resolvedTitle != original.title {
            patch.title = resolvedTitle
        }
        if trimmedBody != original.body {
            patch.body = trimmedBody
        }
        let originalHasEndDate = original.expiresAt != nil
        if hasEndDate != originalHasEndDate {
            patch.expiresAt = hasEndDate
                ? .set(MemoryExpiresAt.dateString(from: endDate))
                : .remove
        } else if hasEndDate,
                  let originalEndDate = original.expiresAt,
                  MemoryExpiresAt.dateString(from: endDate)
                      != MemoryExpiresAt.dateString(from: originalEndDate) {
            patch.expiresAt = .set(MemoryExpiresAt.dateString(from: endDate))
        } else {
            patch.expiresAt = .keep
        }
        return patch
    }

    private var trimmedBody: String {
        body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedTitle: String {
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        let fallback = MemoryPath.defaultTitle(from: trimmedBody)
        return fallback.isEmpty ? "Memory" : fallback
    }

    private static func defaultEndDate() -> Date {
        let future = Date().addingTimeInterval(30 * 24 * 60 * 60)
        let components = MemoryExpiresAt.utcCalendar.dateComponents([.year, .month, .day], from: future)
        return MemoryExpiresAt.utcDate(
            year: components.year ?? 2027,
            month: components.month ?? 1,
            day: components.day ?? 1
        )
    }
}
