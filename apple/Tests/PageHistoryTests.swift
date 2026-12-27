import Foundation
import Testing
@testable import TapsCore

struct PageHistoryTests {
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func seconds(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> TimeInterval {
        let components = DateComponents(
            calendar: utcCalendar(),
            timeZone: TimeZone(identifier: "UTC"),
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return components.date?.timeIntervalSince1970 ?? 0
    }

    @Test func groupsByDayWithTodayYesterdayAndLongDate() {
        let now = Date(timeIntervalSince1970: seconds(2026, 12, 27, 12, 0))
        let revisions = [
            fixturePageRevisionItem(version: 5, created: seconds(2026, 12, 27, 9, 12)),
            fixturePageRevisionItem(version: 4, created: seconds(2026, 12, 27, 8, 0)),
            fixturePageRevisionItem(version: 3, created: seconds(2026, 12, 26, 23, 59)),
            fixturePageRevisionItem(version: 2, created: seconds(2026, 12, 20, 14, 5)),
        ]
        let groups = PageHistory.groups(
            revisions: revisions,
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB"),
            now: now
        )
        #expect(groups.map(\.title) == ["Today", "Yesterday", "20 December 2026"])
        #expect(groups.map { $0.revisions.map(\.version) } == [[5, 4], [3], [2]])
        #expect(groups.count == 3)
        #expect(Set(groups.map(\.id)).count == 3)
    }

    @Test func emptyRevisionsMakeNoGroups() {
        #expect(
            PageHistory.groups(
                revisions: [],
                calendar: utcCalendar(),
                locale: Locale(identifier: "en_GB"),
                now: Date()
            ).isEmpty
        )
    }

    @Test func timeAndBylineText() {
        let time = PageHistory.timeText(
            for: Date(timeIntervalSince1970: seconds(2026, 12, 27, 9, 12)),
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_GB")
        )
        #expect(time == "09:12")
        #expect(PageHistory.byline(author: .assistant, version: 6) == "Taps · version 6")
        #expect(PageHistory.byline(author: .assistant, version: 1) == "Taps · first version")
        #expect(PageHistory.byline(author: .user, version: 2) == "You · version 2")
    }
}
