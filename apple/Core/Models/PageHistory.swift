import Foundation

public struct PageRevisionGroup: Identifiable, Equatable, Sendable {
    public let day: Date
    public let title: String
    public let revisions: [PageRevisionListItem]

    public var id: Date {
        day
    }

    public init(day: Date, title: String, revisions: [PageRevisionListItem]) {
        self.day = day
        self.title = title
        self.revisions = revisions
    }
}

public enum PageHistory {
    public static func groups(
        revisions: [PageRevisionListItem],
        calendar: Calendar = .current,
        locale: Locale = .current,
        now: Date = Date()
    ) -> [PageRevisionGroup] {
        var result: [PageRevisionGroup] = []
        var currentDay: Date?
        var currentRevisions: [PageRevisionListItem] = []
        var currentTitle = ""

        func flush() {
            guard let currentDay, !currentRevisions.isEmpty else {
                return
            }
            result.append(
                PageRevisionGroup(
                    day: currentDay,
                    title: currentTitle,
                    revisions: currentRevisions
                )
            )
        }

        for revision in revisions {
            let day = calendar.startOfDay(for: revision.createdAt)
            if day != currentDay {
                flush()
                currentDay = day
                currentTitle = dayTitle(day, calendar: calendar, locale: locale, now: now)
                currentRevisions = []
            }
            currentRevisions.append(revision)
        }
        flush()
        return result
    }

    public static func timeText(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        PageEditedText.time(date: date, calendar: calendar, locale: locale)
    }

    public static func byline(author: PageAuthor, version: Int) -> String {
        let name: String
        switch author {
        case .assistant:
            name = "Taps"
        case .user:
            name = "You"
        case .unknown:
            name = "Someone"
        }
        let versionText = version == 1 ? "first version" : "version \(version)"
        return "\(name) · \(versionText)"
    }

    private static func dayTitle(
        _ day: Date,
        calendar: Calendar,
        locale: Locale,
        now: Date
    ) -> String {
        if calendar.isDate(day, inSameDayAs: now) {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter.string(from: day)
    }
}
