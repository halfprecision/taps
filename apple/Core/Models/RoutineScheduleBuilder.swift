import Foundation

// MARK: - Title derivation

public enum RoutineTitleDeriver {
    /// The first line, cut at the first sentence or a word boundary, becomes a title.
    public static func title(from prompt: String) -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "New task"
        }
        let firstLine = trimmed
            .split(whereSeparator: { $0.isNewline })
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? trimmed
        let sentence = firstSentence(of: firstLine)
        let collapsed = sentence
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else {
            return "New task"
        }
        return truncated(collapsed, maxLength: 60)
    }

    private static func firstSentence(of line: String) -> String {
        var result = ""
        let characters = Array(line)
        for (index, character) in characters.enumerated() {
            if character == "." || character == "!" || character == "?" {
                let nextIsBoundary: Bool
                if index + 1 < characters.count {
                    nextIsBoundary = characters[index + 1].isWhitespace
                } else {
                    nextIsBoundary = true
                }
                if nextIsBoundary {
                    return result
                }
            }
            result.append(character)
        }
        return line
    }

    private static func truncated(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else {
            return text
        }
        let limit = maxLength - 1
        var cut = String(text.prefix(limit))
        let next = text.dropFirst(limit).first
        if let next, !next.isWhitespace {
            if let space = cut.lastIndex(where: { $0.isWhitespace }) {
                let before = String(cut[..<space])
                if !before.isEmpty {
                    cut = before
                }
            }
        }
        cut = cut.trimmingCharacters(in: .whitespacesAndNewlines)
        if cut.isEmpty {
            cut = String(text.prefix(limit))
        }
        return cut + "…"
    }
}

// MARK: - Weekday and frequency

public enum RoutineWeekday: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case monday = 1
    case tuesday = 2
    case wednesday = 3
    case thursday = 4
    case friday = 5
    case saturday = 6
    case sunday = 0

    public var id: Int {
        rawValue
    }

    public var shortLabel: String {
        switch self {
        case .monday: return "Mo"
        case .tuesday: return "Tu"
        case .wednesday: return "We"
        case .thursday: return "Th"
        case .friday: return "Fr"
        case .saturday: return "Sa"
        case .sunday: return "Su"
        }
    }

    public var fullName: String {
        switch self {
        case .monday: return "Monday"
        case .tuesday: return "Tuesday"
        case .wednesday: return "Wednesday"
        case .thursday: return "Thursday"
        case .friday: return "Friday"
        case .saturday: return "Saturday"
        case .sunday: return "Sunday"
        }
    }

    public static func from(cronValue: Int) -> RoutineWeekday? {
        switch cronValue {
        case 0: return .sunday
        case 1: return .monday
        case 2: return .tuesday
        case 3: return .wednesday
        case 4: return .thursday
        case 5: return .friday
        case 6: return .saturday
        default: return nil
        }
    }
}

public enum RoutineFrequency: Equatable, Hashable, Sendable, Identifiable {
    case minutes15
    case minutes30
    case hours(Int)
    case day
    case week
    case month

    public static let presets: [RoutineFrequency] = [
        .minutes15,
        .minutes30,
        .hours(1),
        .hours(2),
        .hours(3),
        .hours(4),
        .hours(6),
        .hours(12),
        .day,
        .week,
        .month,
    ]

    public static let hourPresets: [Int] = [1, 2, 3, 4, 6, 12]

    public var id: String {
        switch self {
        case .minutes15: return "minutes15"
        case .minutes30: return "minutes30"
        case .hours(let count): return "hours-\(count)"
        case .day: return "day"
        case .week: return "week"
        case .month: return "month"
        }
    }

    /// The words that follow "Every".
    public var phrase: String {
        switch self {
        case .minutes15: return "15 minutes"
        case .minutes30: return "30 minutes"
        case .hours(1): return "hour"
        case .hours(let count): return "\(count) hours"
        case .day: return "day"
        case .week: return "week"
        case .month: return "month"
        }
    }

    public var usesClockTime: Bool {
        switch self {
        case .minutes15, .minutes30, .hours:
            return false
        case .day, .week, .month:
            return true
        }
    }
}

// MARK: - Validation

public enum RoutineScheduleValidationError: Error, Equatable, Sendable, LocalizedError {
    case intervalTooShort
    case intervalTooLong
    case invalidTime
    case emptyWeekdays
    case invalidDayOfMonth
    case invalidTimeZone
    case invalidCron(String)

    public var message: String {
        switch self {
        case .intervalTooShort:
            return "Schedule cannot run more often than every 15 minutes."
        case .intervalTooLong:
            return "Schedule cannot be longer than every 30 days."
        case .invalidTime:
            return "Enter a valid time."
        case .emptyWeekdays:
            return "Choose at least one day."
        case .invalidDayOfMonth:
            return "Choose a day from 1 to 31."
        case .invalidTimeZone:
            return "Enter a valid time zone, such as Europe/Oslo."
        case .invalidCron(let reason):
            return reason
        }
    }

    public var errorDescription: String? {
        message
    }
}

// MARK: - Cron parser and evaluator

struct RoutineParsedCron: Equatable, Sendable {
    let expression: String
    let minutes: [Int]
    let hours: [Int]
    let daysOfMonth: [Int]
    let months: [Int]
    let daysOfWeek: [Int]
    let dayOfMonthWildcard: Bool
    let dayOfWeekWildcard: Bool
}

private struct CronFieldSpec {
    let name: String
    let minValue: Int
    let maxValue: Int
    let names: [String: Int]?
    let weekday: Bool
}

enum RoutineCronParser {
    static let minimumGapMinutes = 15
    static let maximumSearchDays = 8 * 366

    private static let monthNames: [String: Int] = [
        "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6,
        "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12,
    ]

    private static let weekdayNames: [String: Int] = [
        "SUN": 0, "MON": 1, "TUE": 2, "WED": 3, "THU": 4, "FRI": 5, "SAT": 6,
    ]

    private static let minuteField = CronFieldSpec(
        name: "minute", minValue: 0, maxValue: 59, names: nil, weekday: false
    )
    private static let hourField = CronFieldSpec(
        name: "hour", minValue: 0, maxValue: 23, names: nil, weekday: false
    )
    private static let dayField = CronFieldSpec(
        name: "day of month", minValue: 1, maxValue: 31, names: nil, weekday: false
    )
    private static let monthField = CronFieldSpec(
        name: "month", minValue: 1, maxValue: 12, names: monthNames, weekday: false
    )
    private static let weekdayField = CronFieldSpec(
        name: "day of week", minValue: 0, maxValue: 7, names: weekdayNames, weekday: true
    )

    static func normalize(_ expression: String) -> String {
        expression
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func parse(_ expression: String) -> Result<RoutineParsedCron, RoutineScheduleValidationError> {
        let normalized = normalize(expression)
        guard !normalized.isEmpty else {
            return .failure(.invalidCron("The cron expression is empty."))
        }
        let fields = normalized.split(separator: " ").map(String.init)
        guard fields.count == 5 else {
            return .failure(.invalidCron("The cron expression must have 5 fields."))
        }
        let minutes: [Int]
        let hours: [Int]
        let daysOfMonth: [Int]
        let months: [Int]
        let daysOfWeek: [Int]
        switch parseField(fields[0], spec: minuteField) {
        case .success(let value): minutes = value
        case .failure(let error): return .failure(error)
        }
        switch parseField(fields[1], spec: hourField) {
        case .success(let value): hours = value
        case .failure(let error): return .failure(error)
        }
        switch parseField(fields[2], spec: dayField) {
        case .success(let value): daysOfMonth = value
        case .failure(let error): return .failure(error)
        }
        switch parseField(fields[3], spec: monthField) {
        case .success(let value): months = value
        case .failure(let error): return .failure(error)
        }
        switch parseField(fields[4], spec: weekdayField) {
        case .success(let value): daysOfWeek = value
        case .failure(let error): return .failure(error)
        }
        let cron = RoutineParsedCron(
            expression: normalized,
            minutes: minutes,
            hours: hours,
            daysOfMonth: daysOfMonth,
            months: months,
            daysOfWeek: daysOfWeek,
            dayOfMonthWildcard: fields[2] == "*",
            dayOfWeekWildcard: fields[4] == "*"
        )
        if exceedsMinimumGap(cron) {
            return .failure(.invalidCron("Schedule cannot run more often than every 15 minutes."))
        }
        return .success(cron)
    }

    private static func parseField(
        _ raw: String,
        spec: CronFieldSpec
    ) -> Result<[Int], RoutineScheduleValidationError> {
        if raw.isEmpty {
            return .failure(.invalidCron("The \(spec.name) field is empty."))
        }
        var values: Set<Int> = []
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        for part in parts {
            if part.isEmpty {
                return .failure(.invalidCron("The \(spec.name) field has an empty list item."))
            }
            let slashParts = part.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if slashParts.count > 2 {
                return .failure(.invalidCron("The \(spec.name) field has invalid syntax."))
            }
            let base = slashParts[0]
            var step = 1
            if slashParts.count == 2 {
                let stepText = slashParts[1]
                guard isDigits(stepText), let parsedStep = Int(stepText) else {
                    return .failure(.invalidCron("The \(spec.name) field has an invalid step."))
                }
                guard parsedStep >= 1 else {
                    return .failure(.invalidCron("The \(spec.name) field step must be at least 1."))
                }
                step = parsedStep
            }
            let start: Int
            let end: Int
            if base == "*" {
                start = spec.minValue
                end = spec.maxValue
            } else if base.contains("-") {
                let range = base.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard range.count == 2, !range[0].isEmpty, !range[1].isEmpty else {
                    return .failure(.invalidCron("The \(spec.name) field has an invalid range."))
                }
                guard let first = parseValue(range[0], spec: spec),
                      let last = parseValue(range[1], spec: spec) else {
                    return .failure(.invalidCron("The \(spec.name) field is out of range."))
                }
                guard first <= last else {
                    return .failure(.invalidCron("The \(spec.name) field range starts after it ends."))
                }
                start = first
                end = last
            } else {
                if slashParts.count == 2 {
                    return .failure(.invalidCron("The \(spec.name) field has invalid syntax."))
                }
                guard let single = parseValue(base, spec: spec) else {
                    return .failure(.invalidCron("The \(spec.name) field is out of range."))
                }
                start = single
                end = single
            }
            var value = start
            while value <= end {
                values.insert(spec.weekday && value == 7 ? 0 : value)
                value += step
            }
        }
        return .success(values.sorted())
    }

    private static func parseValue(_ token: String, spec: CronFieldSpec) -> Int? {
        if isDigits(token) {
            guard let value = Int(token),
                  value >= spec.minValue,
                  value <= spec.maxValue else {
                return nil
            }
            return value
        }
        guard let names = spec.names else {
            return nil
        }
        let named = names[token.uppercased()]
        guard let named, named >= spec.minValue, named <= spec.maxValue else {
            return nil
        }
        return named
    }

    private static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func matchesDay(_ cron: RoutineParsedCron, year: Int, month: Int, day: Int) -> Bool {
        guard cron.months.contains(month) else {
            return false
        }
        let days = CivilDate.daysFromCivil(year, month, day)
        let weekday = CivilDate.weekday(days: days)
        let dayOfMonthMatches = cron.daysOfMonth.contains(day)
        let dayOfWeekMatches = cron.daysOfWeek.contains(weekday)
        if !cron.dayOfMonthWildcard && !cron.dayOfWeekWildcard {
            return dayOfMonthMatches || dayOfWeekMatches
        }
        return dayOfMonthMatches && dayOfWeekMatches
    }

    private static func allowsConsecutiveCalendarDays(_ cron: RoutineParsedCron) -> Bool {
        if cron.dayOfMonthWildcard && cron.dayOfWeekWildcard {
            return true
        }
        let start = CivilDate.daysFromCivil(2024, 1, 1)
        var previousMatched = false
        for offset in 0..<maximumSearchDays {
            let parts = CivilDate.civilFromDays(start + offset)
            let matched = matchesDay(cron, year: parts.year, month: parts.month, day: parts.day)
            if matched && previousMatched {
                return true
            }
            previousMatched = matched
        }
        return false
    }

    private static func exceedsMinimumGap(_ cron: RoutineParsedCron) -> Bool {
        for index in 1..<cron.minutes.count {
            if cron.minutes[index] - cron.minutes[index - 1] < minimumGapMinutes {
                return true
            }
        }
        guard let first = cron.minutes.first, let last = cron.minutes.last else {
            return false
        }
        let hourSet = Set(cron.hours)
        var adjacentHours = false
        for hour in 0..<23 {
            if hourSet.contains(hour) && hourSet.contains(hour + 1) {
                adjacentHours = true
                break
            }
        }
        if !adjacentHours {
            let wrapsDay = hourSet.contains(23) && hourSet.contains(0)
                && allowsConsecutiveCalendarDays(cron)
            if !wrapsDay {
                return false
            }
        }
        let wrapGap = 60 - last + first
        return wrapGap < minimumGapMinutes
    }
}

private enum CivilDate {
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = month + (month > 2 ? -3 : 9)
        let doy = (153 * m + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return (y + (m <= 2 ? 1 : 0), m, d)
    }

    /// 0 is Sunday, 1 is Monday, ... 6 is Saturday.
    static func weekday(days: Int) -> Int {
        let value = (days + 4) % 7
        return value < 0 ? value + 7 : value
    }
}

private struct LocalWallParts {
    let year: Int
    let month: Int
    let day: Int
    let hour: Int
    let minute: Int
    let second: Int

    var wallKey: Int64 {
        Int64(CivilDate.daysFromCivil(year, month, day)) * 86_400_000
            + Int64(hour) * 3_600_000
            + Int64(minute) * 60_000
            + Int64(second) * 1000
    }
}

private struct RoutineCronEvaluator {
    private let calendar: Calendar

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    private func localParts(atMs utcMs: Int64) -> LocalWallParts {
        let date = Date(timeIntervalSince1970: Double(utcMs) / 1000.0)
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        var hour = components.hour ?? 0
        if hour == 24 {
            hour = 0
        }
        return LocalWallParts(
            year: components.year ?? 1970,
            month: components.month ?? 1,
            day: components.day ?? 1,
            hour: hour,
            minute: components.minute ?? 0,
            second: components.second ?? 0
        )
    }

    private func offsetAt(utcMs: Int64) -> Int64 {
        localParts(atMs: utcMs).wallKey - utcMs
    }

    func resolveWallTimeToUtcMs(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int
    ) -> Int64 {
        let targetWall = Int64(CivilDate.daysFromCivil(year, month, day)) * 86_400_000
            + Int64(hour) * 3_600_000
            + Int64(minute) * 60_000
        let sampleHours: [Int64] = [-36, -24, -12, -2, -1, 0, 1, 2, 12, 24, 36]
        var offsets: Set<Int64> = []
        for delta in sampleHours {
            offsets.insert(offsetAt(utcMs: targetWall + delta * 3_600_000))
        }
        var candidates: Set<Int64> = []
        for offset in offsets {
            let candidate = targetWall - offset
            let parts = localParts(atMs: candidate)
            if parts.year == year,
               parts.month == month,
               parts.day == day,
               parts.hour == hour,
               parts.minute == minute {
                candidates.insert(candidate)
            }
        }
        if let earliest = candidates.min() {
            return earliest
        }
        // The wall time falls inside a spring-forward gap: find the first valid
        // instant at or after the jump, to the exact minute.
        let minuteMs: Int64 = 60_000
        var low = floorDiv(targetWall - 48 * 3_600_000, minuteMs)
        var high = ceilDiv(targetWall + 48 * 3_600_000, minuteMs)
        while low < high {
            let middle = (low + high) / 2
            let wall = localParts(atMs: middle * minuteMs).wallKey
            if wall >= targetWall {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low * minuteMs
    }

    func nextCronRun(afterMs: Int64, cron: RoutineParsedCron) -> Int64? {
        let startParts = localParts(atMs: afterMs)
        let startDay = CivilDate.daysFromCivil(startParts.year, startParts.month, startParts.day)
        for offset in 0...RoutineCronParser.maximumSearchDays {
            let date = CivilDate.civilFromDays(startDay + offset)
            if !RoutineCronParser.matchesDay(
                cron,
                year: date.year,
                month: date.month,
                day: date.day
            ) {
                continue
            }
            for hour in cron.hours {
                for minute in cron.minutes {
                    let resolved = resolveWallTimeToUtcMs(
                        year: date.year,
                        month: date.month,
                        day: date.day,
                        hour: hour,
                        minute: minute
                    )
                    if resolved > afterMs {
                        return resolved
                    }
                }
            }
        }
        return nil
    }

    func localParts(for date: Date) -> LocalWallParts {
        localParts(atMs: Int64((date.timeIntervalSince1970 * 1000.0).rounded()))
    }

    private func floorDiv(_ value: Int64, _ divisor: Int64) -> Int64 {
        let quotient = value / divisor
        let remainder = value % divisor
        if remainder != 0 && ((remainder < 0) != (divisor < 0)) {
            return quotient - 1
        }
        return quotient
    }

    private func ceilDiv(_ value: Int64, _ divisor: Int64) -> Int64 {
        let quotient = value / divisor
        let remainder = value % divisor
        if remainder != 0 && ((remainder < 0) == (divisor < 0)) {
            return quotient + 1
        }
        return quotient
    }
}

// MARK: - Draft

public struct RoutineScheduleDraft: Equatable, Sendable {
    public var frequency: RoutineFrequency
    public var weekdays: Set<RoutineWeekday>
    public var dayOfMonth: Int
    public var hour: Int
    public var minute: Int
    public var timeZone: String
    public var useCustomCron: Bool
    public var customCron: String

    public init(
        frequency: RoutineFrequency = .day,
        weekdays: Set<RoutineWeekday> = [.monday],
        dayOfMonth: Int = 1,
        hour: Int = 9,
        minute: Int = 0,
        timeZone: String = TimeZone.current.identifier,
        useCustomCron: Bool = false,
        customCron: String = ""
    ) {
        self.frequency = frequency
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
        self.hour = hour
        self.minute = minute
        self.timeZone = timeZone
        self.useCustomCron = useCustomCron
        self.customCron = customCron
    }

    public init(schedule: RoutineSchedule, timeZone: String) {
        self.init(timeZone: timeZone)
        switch schedule {
        case .interval(let everyMinutes):
            roundTripInterval(everyMinutes)
        case .cron(let expression):
            roundTripCron(expression)
        }
    }

    public var cronPreview: String {
        if useCustomCron {
            let normalized = RoutineCronParser.normalize(customCron)
            return normalized.isEmpty ? customCron : normalized
        }
        return sentenceCronExpression
    }

    private var sentenceCronExpression: String {
        switch frequency {
        case .minutes15:
            return "*/15 * * * *"
        case .minutes30:
            return "*/30 * * * *"
        case .hours(let count):
            if count <= 1 {
                return "0 * * * *"
            }
            return "0 */\(count) * * *"
        case .day:
            return "\(minute) \(hour) * * *"
        case .week:
            let days = RoutineWeekday.allCases
                .filter { weekdays.contains($0) }
                .map { String($0.rawValue) }
                .joined(separator: ",")
            return "\(minute) \(hour) * * \(days)"
        case .month:
            return "\(minute) \(hour) \(dayOfMonth) * *"
        }
    }

    public func buildSchedule() -> Result<RoutineSchedule, RoutineScheduleValidationError> {
        let trimmedZone = timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidTimeZone(trimmedZone), let zone = TimeZone(identifier: trimmedZone) else {
            return .failure(.invalidTimeZone)
        }
        if useCustomCron {
            let normalized = RoutineCronParser.normalize(customCron)
            guard !normalized.isEmpty else {
                return .failure(.invalidCron("The cron expression is empty."))
            }
            guard normalized.count <= 100 else {
                return .failure(.invalidCron("The cron expression must be 100 characters or fewer."))
            }
            return validatedCron(normalized, zone: zone)
        }
        switch frequency {
        case .minutes15:
            return .success(.interval(everyMinutes: 15))
        case .minutes30:
            return .success(.interval(everyMinutes: 30))
        case .hours(let count):
            let minutes = count * 60
            guard minutes >= 15 else {
                return .failure(.intervalTooShort)
            }
            guard minutes <= 43_200 else {
                return .failure(.intervalTooLong)
            }
            return .success(.interval(everyMinutes: minutes))
        case .day:
            guard (0...23).contains(hour), (0...59).contains(minute) else {
                return .failure(.invalidTime)
            }
            return validatedCron(sentenceCronExpression, zone: zone)
        case .week:
            guard (0...23).contains(hour), (0...59).contains(minute) else {
                return .failure(.invalidTime)
            }
            guard !weekdays.isEmpty else {
                return .failure(.emptyWeekdays)
            }
            return validatedCron(sentenceCronExpression, zone: zone)
        case .month:
            guard (0...23).contains(hour), (0...59).contains(minute) else {
                return .failure(.invalidTime)
            }
            guard (1...31).contains(dayOfMonth) else {
                return .failure(.invalidDayOfMonth)
            }
            return validatedCron(sentenceCronExpression, zone: zone)
        }
    }

    private func validatedCron(
        _ expression: String,
        zone: TimeZone
    ) -> Result<RoutineSchedule, RoutineScheduleValidationError> {
        switch RoutineCronParser.parse(expression) {
        case .failure(let error):
            return .failure(error)
        case .success(let parsed):
            let evaluator = RoutineCronEvaluator(timeZone: zone)
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded(.down))
            guard evaluator.nextCronRun(afterMs: nowMs, cron: parsed) != nil else {
                return .failure(.invalidCron("The schedule has no upcoming runs."))
            }
            return .success(.cron(expression: parsed.expression))
        }
    }

    public func upcomingRuns(count: Int, from date: Date) -> [Date] {
        guard count > 0 else {
            return []
        }
        guard case .success(let schedule) = buildSchedule() else {
            return []
        }
        let trimmedZone = timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let zone = TimeZone(identifier: trimmedZone) else {
            return []
        }
        switch schedule {
        case .interval(let everyMinutes):
            let step = Double(everyMinutes) * 60.0
            var result: [Date] = []
            result.reserveCapacity(count)
            for index in 1...count {
                result.append(date.addingTimeInterval(step * Double(index)))
            }
            return result
        case .cron(let expression):
            guard case .success(let parsed) = RoutineCronParser.parse(expression) else {
                return []
            }
            let evaluator = RoutineCronEvaluator(timeZone: zone)
            var afterMs = Int64((date.timeIntervalSince1970 * 1000.0).rounded(.down))
            var result: [Date] = []
            result.reserveCapacity(count)
            for _ in 0..<count {
                guard let nextMs = evaluator.nextCronRun(afterMs: afterMs, cron: parsed) else {
                    break
                }
                result.append(Date(timeIntervalSince1970: Double(nextMs) / 1000.0))
                afterMs = nextMs
            }
            return result
        }
    }

    public func upcomingSummary(from date: Date) -> (primary: String, secondary: String?) {
        let trimmedZone = timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
        let zone = TimeZone(identifier: trimmedZone) ?? .current
        let runs = upcomingRuns(count: 3, from: date)
        guard let first = runs.first else {
            return (primary: "No upcoming runs", secondary: nil)
        }
        let evaluator = RoutineCronEvaluator(timeZone: zone)
        let firstParts = evaluator.localParts(for: first)
        let primary = "Next: \(Self.longDateText(firstParts))"
        let rest = Array(runs.dropFirst().prefix(2))
        guard !rest.isEmpty else {
            return (primary: primary, secondary: nil)
        }
        let descriptors = rest.map { run -> String in
            let parts = evaluator.localParts(for: run)
            let days = CivilDate.daysFromCivil(parts.year, parts.month, parts.day)
            let dayName = Self.weekdayName(CivilDate.weekday(days: days))
            var text = "\(dayName) \(parts.day)"
            if parts.month != firstParts.month || parts.year != firstParts.year {
                text += " \(Self.monthName(parts.month))"
            }
            if parts.year == firstParts.year,
               parts.month == firstParts.month,
               parts.day == firstParts.day {
                text += " at \(Self.clockText(hour: parts.hour, minute: parts.minute))"
            }
            return text
        }
        return (primary: primary, secondary: "Then " + descriptors.joined(separator: " and "))
    }

    static func isValidTimeZone(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100 else {
            return false
        }
        guard !value.contains(where: { $0.isWhitespace }) else {
            return false
        }
        guard !value.hasPrefix("+"), !value.hasPrefix("-") else {
            return false
        }
        return TimeZone(identifier: value) != nil
    }

    private mutating func roundTripInterval(_ everyMinutes: Int) {
        switch everyMinutes {
        case 15:
            frequency = .minutes15
        case 30:
            frequency = .minutes30
        case 60:
            frequency = .hours(1)
        case 120, 180, 240, 360, 720:
            frequency = .hours(everyMinutes / 60)
        default:
            if everyMinutes % 60 == 0 {
                let hours = everyMinutes / 60
                if RoutineFrequency.hourPresets.contains(hours) {
                    frequency = .hours(hours)
                } else {
                    frequency = .hours(max(1, min(12, hours)))
                    useCustomCron = true
                    customCron = everyMinutes == 1440 ? "0 0 * * *" : "0 */\(max(1, min(23, hours))) * * *"
                }
            } else if everyMinutes < 60 {
                useCustomCron = true
                customCron = "*/\(max(15, everyMinutes)) * * * *"
            } else {
                let hours = max(1, min(23, everyMinutes / 60))
                frequency = .hours(max(1, min(12, hours)))
                useCustomCron = true
                customCron = "0 */\(hours) * * *"
            }
        }
    }

    private mutating func roundTripCron(_ expression: String) {
        switch RoutineCronParser.parse(expression) {
        case .failure:
            useCustomCron = true
            customCron = expression
        case .success(let parsed):
            if applyRecognizedCron(parsed) {
                useCustomCron = false
            } else {
                useCustomCron = true
                customCron = parsed.expression
            }
        }
    }

    private mutating func applyRecognizedCron(_ cron: RoutineParsedCron) -> Bool {
        let allMinutes = Array(0...59)
        let allHours = Array(0...23)
        let allDays = Array(1...31)
        let allMonths = Array(1...12)
        let allWeekdays = Array(0...6)
        let allTimesOfDay = cron.months == allMonths
            && cron.daysOfMonth == allDays && cron.dayOfMonthWildcard
            && cron.daysOfWeek == allWeekdays && cron.dayOfWeekWildcard

        if allTimesOfDay && cron.hours == allHours {
            if cron.minutes == [0, 15, 30, 45] && cron.minutes != allMinutes {
                frequency = .minutes15
                return true
            }
            if cron.minutes == [0, 30] {
                frequency = .minutes30
                return true
            }
        }

        if let singleMinute = cron.minutes.first,
           cron.minutes.count == 1,
           allTimesOfDay {
            if cron.hours == allHours {
                if singleMinute == 0 {
                    frequency = .hours(1)
                    minute = 0
                    return true
                }
                return false
            }
            if singleMinute == 0,
               cron.hours.count >= 2,
               cron.hours.first == 0 {
                let step = cron.hours[1] - cron.hours[0]
                if step >= 1,
                   cron.hours == Array(stride(from: 0, through: 23, by: step)),
                   RoutineFrequency.hourPresets.contains(step) {
                    frequency = .hours(step)
                    minute = 0
                    return true
                }
            }
        }

        guard cron.minutes.count == 1,
              cron.hours.count == 1,
              let singleMinute = cron.minutes.first,
              let singleHour = cron.hours.first,
              cron.months == allMonths else {
            return false
        }
        minute = singleMinute
        hour = singleHour
        if cron.dayOfMonthWildcard && cron.dayOfWeekWildcard {
            frequency = .day
            return true
        }
        if cron.dayOfMonthWildcard,
           !cron.dayOfWeekWildcard,
           !cron.daysOfWeek.isEmpty {
            let mapped = cron.daysOfWeek.compactMap { RoutineWeekday.from(cronValue: $0) }
            guard mapped.count == cron.daysOfWeek.count, !mapped.isEmpty else {
                return false
            }
            weekdays = Set(mapped)
            frequency = .week
            return true
        }
        if !cron.dayOfMonthWildcard,
           cron.dayOfWeekWildcard,
           cron.daysOfMonth.count == 1,
           let day = cron.daysOfMonth.first {
            dayOfMonth = day
            frequency = .month
            return true
        }
        return false
    }

    static func clockText(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    static func weekdayName(_ weekday: Int) -> String {
        let names = [
            "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday",
        ]
        guard weekday >= 0, weekday < names.count else {
            return ""
        }
        return names[weekday]
    }

    static func monthName(_ month: Int) -> String {
        let names = [
            "", "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December",
        ]
        guard month > 0, month < names.count else {
            return ""
        }
        return names[month]
    }

    static func monthAbbreviation(_ month: Int) -> String {
        let names = [
            "", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
            "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
        ]
        guard month > 0, month < names.count else {
            return ""
        }
        return names[month]
    }

    private static func longDateText(_ parts: LocalWallParts) -> String {
        let weekday = weekdayName(CivilDate.weekday(
            days: CivilDate.daysFromCivil(parts.year, parts.month, parts.day)
        ))
        return "\(weekday) \(parts.day) \(monthName(parts.month)), \(clockText(hour: parts.hour, minute: parts.minute))"
    }
}

// MARK: - Plain-English summary

public enum RoutineScheduleFormatter {
    public static func summary(for routine: Routine, now: Date = Date()) -> String {
        guard routine.enabled else {
            return "Paused"
        }
        switch routine.schedule {
        case .interval(let everyMinutes):
            let base = intervalDescription(everyMinutes)
            guard let next = routine.nextRunAt else {
                return base
            }
            return "\(base) · next \(nextDescription(next, from: now, timeZone: routine.timeZone))"
        case .cron(let expression):
            switch RoutineCronParser.parse(expression) {
            case .failure:
                return expression
            case .success(let parsed):
                if let description = describeCron(parsed) {
                    return description
                }
                return parsed.expression
            }
        }
    }

    private static func intervalDescription(_ everyMinutes: Int) -> String {
        if everyMinutes == 15 {
            return "Every 15 minutes"
        }
        if everyMinutes == 30 {
            return "Every 30 minutes"
        }
        if everyMinutes == 60 {
            return "Every hour"
        }
        if everyMinutes % 60 == 0 {
            let hours = everyMinutes / 60
            return hours == 1 ? "Every hour" : "Every \(hours) hours"
        }
        return "Every \(everyMinutes) minutes"
    }

    private static func nextDescription(_ date: Date, from now: Date, timeZone: String) -> String {
        let zone = TimeZone(identifier: timeZone) ?? .current
        let evaluator = RoutineCronEvaluator(timeZone: zone)
        let nowParts = evaluator.localParts(for: now)
        let nextParts = evaluator.localParts(for: date)
        let time = RoutineScheduleDraft.clockText(hour: nextParts.hour, minute: nextParts.minute)
        let nowDay = CivilDate.daysFromCivil(nowParts.year, nowParts.month, nowParts.day)
        let nextDay = CivilDate.daysFromCivil(nextParts.year, nextParts.month, nextParts.day)
        if nowDay == nextDay {
            return time
        }
        if nextDay == nowDay + 1 {
            return "tomorrow \(time)"
        }
        let weekday = RoutineScheduleDraft.weekdayName(CivilDate.weekday(days: nextDay))
        if nextDay > nowDay && nextDay < nowDay + 7 {
            return "\(weekday) \(time)"
        }
        return "\(nextParts.day) \(RoutineScheduleDraft.monthAbbreviation(nextParts.month)) \(time)"
    }

    private static func describeCron(_ cron: RoutineParsedCron) -> String? {
        let allHours = Array(0...23)
        let allDays = Array(1...31)
        let allMonths = Array(1...12)
        let allWeekdays = Array(0...6)
        let allTimesOfDay = cron.months == allMonths
            && cron.daysOfMonth == allDays && cron.dayOfMonthWildcard
            && cron.daysOfWeek == allWeekdays && cron.dayOfWeekWildcard

        if allTimesOfDay && cron.hours == allHours {
            if cron.minutes == [0, 15, 30, 45] {
                return "Every 15 minutes"
            }
            if cron.minutes == [0, 30] {
                return "Every 30 minutes"
            }
            if cron.minutes.count == 1, let minute = cron.minutes.first {
                if minute == 0 {
                    return "Every hour"
                }
                return "Every hour at :\(String(format: "%02d", minute))"
            }
        }

        if allTimesOfDay,
           cron.minutes.count == 1,
           cron.minutes.first == 0,
           cron.hours.count >= 2,
           cron.hours.first == 0 {
            let step = cron.hours[1] - cron.hours[0]
            if step >= 1, cron.hours == Array(stride(from: 0, through: 23, by: step)) {
                return "Every \(step) hours"
            }
        }

        guard cron.minutes.count == 1,
              cron.hours.count == 1,
              let minute = cron.minutes.first,
              let hour = cron.hours.first,
              cron.months == allMonths else {
            return nil
        }
        let time = RoutineScheduleDraft.clockText(hour: hour, minute: minute)
        if cron.dayOfMonthWildcard && cron.dayOfWeekWildcard {
            return "Every day at \(time)"
        }
        if cron.dayOfMonthWildcard, !cron.dayOfWeekWildcard {
            let days = Set(cron.daysOfWeek)
            if days == Set([1, 2, 3, 4, 5]) {
                return "Weekdays at \(time)"
            }
            if days == Set([0, 6]) {
                return "Weekends at \(time)"
            }
            let ordered = [0, 1, 2, 3, 4, 5, 6].filter { days.contains($0) }
            if ordered.count == 1, let only = ordered.first {
                return "\(pluralWeekday(only)) at \(time)"
            }
            if !ordered.isEmpty {
                let names = ordered.map { pluralWeekday($0) }
                if names.count == 2 {
                    return "\(names[0]) and \(names[1]) at \(time)"
                }
                let head = names.dropLast().joined(separator: ", ")
                if let last = names.last {
                    return "\(head) and \(last) at \(time)"
                }
            }
            return nil
        }
        if !cron.dayOfMonthWildcard,
           cron.dayOfWeekWildcard,
           cron.daysOfMonth.count == 1,
           let day = cron.daysOfMonth.first {
            return "Monthly on the \(ordinal(day)) at \(time)"
        }
        return nil
    }

    private static func pluralWeekday(_ weekday: Int) -> String {
        "\(RoutineScheduleDraft.weekdayName(weekday))s"
    }

    private static func ordinal(_ day: Int) -> String {
        let tens = day / 10
        let ones = day % 10
        if tens == 1 {
            return "\(day)th"
        }
        switch ones {
        case 1: return "\(day)st"
        case 2: return "\(day)nd"
        case 3: return "\(day)rd"
        default: return "\(day)th"
        }
    }
}
