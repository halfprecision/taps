import Foundation

public enum PageEditedText {
    public static func text(
        author: PageAuthor?,
        date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current,
        now: Date = Date()
    ) -> String {
        guard let author else {
            return "Edited " + abbreviated(date: date, calendar: calendar, locale: locale)
        }
        let who: String
        switch author {
        case .assistant:
            who = "Taps"
        case .user:
            who = "you"
        case .unknown:
            who = "someone"
        }
        if calendar.isDate(date, inSameDayAs: now) {
            return "Changed by \(who) today, \(time(date: date, calendar: calendar, locale: locale))"
        }
        let day = dayAndMonth(
            date: date,
            calendar: calendar,
            locale: locale,
            now: now
        )
        return "Changed by \(who) on \(day)"
    }

    public static func time(
        date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func abbreviated(
        date: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private static func dayAndMonth(
        date: Date,
        calendar: Calendar,
        locale: Locale,
        now: Date
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMMM" : "dMMMMy")
        return formatter.string(from: date)
    }
}
