import Foundation
import Testing
@testable import TapsCore

struct PageEditedTextTests {
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        let components = DateComponents(
            calendar: utcCalendar(),
            timeZone: TimeZone(identifier: "UTC"),
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return components.date ?? Date(timeIntervalSince1970: 0)
    }

    @Test func todayShowsTimeForTaps() {
        let now = date(2026, 12, 27, 12, 0)
        let edited = date(2026, 12, 27, 9, 12)
        let text = PageEditedText.text(
            author: .assistant,
            date: edited,
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB"),
            now: now
        )
        #expect(text == "Changed by Taps today, 09:12")
    }

    @Test func earlierDayShowsDayAndMonthForYou() {
        let now = date(2026, 12, 27, 12, 0)
        let edited = date(2026, 12, 20, 14, 5)
        let text = PageEditedText.text(
            author: .user,
            date: edited,
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB"),
            now: now
        )
        #expect(text == "Changed by you on 20 December")
    }

    @Test func otherYearIncludesYearAndUnknownAuthorHasFallback() {
        let now = date(2026, 12, 27, 12, 0)
        let edited = date(2025, 12, 20, 14, 5)
        let text = PageEditedText.text(
            author: .user,
            date: edited,
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB"),
            now: now
        )
        #expect(text == "Changed by you on 20 December 2025")
        let unknown = PageEditedText.text(
            author: .unknown("future"),
            date: edited,
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB"),
            now: now
        )
        #expect(unknown == "Changed by someone on 20 December 2025")
    }

    @Test func noRevisionYetUsesEditedDate() {
        let text = PageEditedText.text(
            author: nil,
            date: date(2026, 12, 20, 14, 5),
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB"),
            now: date(2026, 12, 27, 12, 0)
        )
        #expect(text.hasPrefix("Edited "))
        #expect(text.contains("2026"))
    }
}
