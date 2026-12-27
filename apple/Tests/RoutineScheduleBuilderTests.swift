import Foundation
import Testing
@testable import TapsCore

struct RoutineScheduleBuilderTests {
    private func isoDate(_ text: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(text)
    }

    private func failure(
        of result: Result<RoutineSchedule, RoutineScheduleValidationError>
    ) -> RoutineScheduleValidationError? {
        if case .failure(let error) = result {
            return error
        }
        return nil
    }

    @Test func titleDeriverUsesFirstLineSentenceAndWordBoundary() {
        #expect(RoutineTitleDeriver.title(from: "  Summarize my inbox\nand more") == "Summarize my inbox")
        #expect(RoutineTitleDeriver.title(from: "Check the weather. Then plan dinner.") == "Check the weather")
        #expect(RoutineTitleDeriver.title(from: "What is on my calendar today? Please list it.") == "What is on my calendar today")
        #expect(RoutineTitleDeriver.title(from: "   \n  ") == "New task")
        let words = String(repeating: "word ", count: 20)
        let title = RoutineTitleDeriver.title(from: words)
        #expect(title.hasSuffix("…"))
        #expect(title.count <= 60)
        #expect(title.dropLast().hasSuffix("word"))
        let exact = String(repeating: "a", count: 60)
        #expect(RoutineTitleDeriver.title(from: exact) == exact)
        let longWord = String(repeating: "x", count: 80)
        let cut = RoutineTitleDeriver.title(from: longWord)
        #expect(cut.count == 60)
        #expect(cut.hasSuffix("…"))
    }

    @Test func weekdayOrderAndLabels() {
        #expect(RoutineWeekday.allCases.map(\.shortLabel) == ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"])
        #expect(RoutineWeekday.allCases.map(\.rawValue) == [1, 2, 3, 4, 5, 6, 0])
        #expect(RoutineWeekday.sunday.fullName == "Sunday")
    }

    @Test func sentenceBuilderBuildsIntervalAndCronSchedules() throws {
        let minutes15 = RoutineScheduleDraft(frequency: .minutes15, timeZone: "UTC")
        #expect(try minutes15.buildSchedule().get() == .interval(everyMinutes: 15))
        #expect(minutes15.cronPreview == "*/15 * * * *")

        let minutes30 = RoutineScheduleDraft(frequency: .minutes30, timeZone: "UTC")
        #expect(try minutes30.buildSchedule().get() == .interval(everyMinutes: 30))
        #expect(minutes30.cronPreview == "*/30 * * * *")

        let hours = RoutineScheduleDraft(frequency: .hours(2), timeZone: "UTC")
        #expect(try hours.buildSchedule().get() == .interval(everyMinutes: 120))
        #expect(hours.cronPreview == "0 */2 * * *")

        let hourly = RoutineScheduleDraft(frequency: .hours(1), timeZone: "UTC")
        #expect(try hourly.buildSchedule().get() == .interval(everyMinutes: 60))
        #expect(hourly.cronPreview == "0 * * * *")

        let daily = RoutineScheduleDraft(frequency: .day, hour: 7, minute: 0, timeZone: "UTC")
        #expect(try daily.buildSchedule().get() == .cron(expression: "0 7 * * *"))

        let weekly = RoutineScheduleDraft(
            frequency: .week,
            weekdays: [.monday, .wednesday, .friday],
            hour: 2,
            minute: 30,
            timeZone: "UTC"
        )
        #expect(try weekly.buildSchedule().get() == .cron(expression: "30 2 * * 1,3,5"))

        let sunday = RoutineScheduleDraft(
            frequency: .week,
            weekdays: [.sunday],
            hour: 16,
            minute: 0,
            timeZone: "UTC"
        )
        #expect(try sunday.buildSchedule().get() == .cron(expression: "0 16 * * 0"))

        let monthly = RoutineScheduleDraft(
            frequency: .month,
            dayOfMonth: 15,
            hour: 9,
            minute: 0,
            timeZone: "UTC"
        )
        #expect(try monthly.buildSchedule().get() == .cron(expression: "0 9 15 * *"))
    }

    @Test func draftRoundTripsExistingSchedules() throws {
        let interval = RoutineSchedule.interval(everyMinutes: 15)
        let intervalDraft = RoutineScheduleDraft(schedule: interval, timeZone: "UTC")
        #expect(intervalDraft.frequency == .minutes15)
        #expect(try intervalDraft.buildSchedule().get() == interval)

        let hours = RoutineSchedule.interval(everyMinutes: 120)
        let hoursDraft = RoutineScheduleDraft(schedule: hours, timeZone: "UTC")
        #expect(hoursDraft.frequency == .hours(2))
        #expect(try hoursDraft.buildSchedule().get() == hours)

        let daily = RoutineSchedule.cron(expression: "30 2 * * *")
        let dailyDraft = RoutineScheduleDraft(schedule: daily, timeZone: "Europe/Oslo")
        #expect(dailyDraft.frequency == .day)
        #expect(dailyDraft.hour == 2)
        #expect(dailyDraft.minute == 30)
        #expect(dailyDraft.timeZone == "Europe/Oslo")
        #expect(try dailyDraft.buildSchedule().get() == daily)

        let weekly = RoutineSchedule.cron(expression: "15 8 * * 1,3,5")
        let weeklyDraft = RoutineScheduleDraft(schedule: weekly, timeZone: "UTC")
        #expect(weeklyDraft.frequency == .week)
        #expect(weeklyDraft.weekdays == Set([.monday, .wednesday, .friday]))
        #expect(try weeklyDraft.buildSchedule().get() == weekly)

        let sunday = RoutineSchedule.cron(expression: "0 16 * * 0")
        let sundayDraft = RoutineScheduleDraft(schedule: sunday, timeZone: "UTC")
        #expect(sundayDraft.frequency == .week)
        #expect(sundayDraft.weekdays == Set([.sunday]))
        #expect(try sundayDraft.buildSchedule().get() == sunday)

        let monthly = RoutineSchedule.cron(expression: "0 9 15 * *")
        let monthlyDraft = RoutineScheduleDraft(schedule: monthly, timeZone: "UTC")
        #expect(monthlyDraft.frequency == .month)
        #expect(monthlyDraft.dayOfMonth == 15)
        #expect(try monthlyDraft.buildSchedule().get() == monthly)

        let complex = RoutineSchedule.cron(expression: "0 9 1,15 * *")
        let complexDraft = RoutineScheduleDraft(schedule: complex, timeZone: "UTC")
        #expect(complexDraft.useCustomCron)
        #expect(complexDraft.customCron == "0 9 1,15 * *")
        #expect(complexDraft.cronPreview == "0 9 1,15 * *")
        #expect(try complexDraft.buildSchedule().get() == complex)
    }

    @Test func customCronModeNormalizesAndValidates() throws {
        var draft = RoutineScheduleDraft(timeZone: "UTC", useCustomCron: true, customCron: " 0   9  1,15  * * ")
        #expect(draft.cronPreview == "0 9 1,15 * *")
        #expect(try draft.buildSchedule().get() == .cron(expression: "0 9 1,15 * *"))

        draft.customCron = "*/5 * * * *"
        guard case .failure(let error) = draft.buildSchedule() else {
            Issue.record("Expected too-frequent cron to fail")
            return
        }
        #expect(error.message == "Schedule cannot run more often than every 15 minutes.")

        draft.customCron = "not a cron"
        guard case .failure = draft.buildSchedule() else {
            Issue.record("Expected invalid cron to fail")
            return
        }

        draft.customCron = ""
        guard case .failure = draft.buildSchedule() else {
            Issue.record("Expected empty cron to fail")
            return
        }
    }

    @Test func validationRejectsBadDrafts() {
        let emptyWeekdays = RoutineScheduleDraft(
            frequency: .week,
            weekdays: [],
            hour: 7,
            minute: 0,
            timeZone: "UTC"
        )
        #expect(failure(of: emptyWeekdays.buildSchedule()) == .some(.emptyWeekdays))

        let badZone = RoutineScheduleDraft(frequency: .day, timeZone: "Not/AZone")
        #expect(failure(of: badZone.buildSchedule()) == .some(.invalidTimeZone))

        let spacedZone = RoutineScheduleDraft(frequency: .day, timeZone: "Europe/ Oslo")
        #expect(failure(of: spacedZone.buildSchedule()) == .some(.invalidTimeZone))

        let signedZone = RoutineScheduleDraft(frequency: .day, timeZone: "+02:00")
        #expect(failure(of: signedZone.buildSchedule()) == .some(.invalidTimeZone))

        let badHour = RoutineScheduleDraft(frequency: .day, hour: 24, minute: 0, timeZone: "UTC")
        #expect(failure(of: badHour.buildSchedule()) == .some(.invalidTime))

        let badDay = RoutineScheduleDraft(
            frequency: .month,
            dayOfMonth: 32,
            hour: 9,
            minute: 0,
            timeZone: "UTC"
        )
        #expect(failure(of: badDay.buildSchedule()) == .some(.invalidDayOfMonth))

        let zeroHours = RoutineScheduleDraft(frequency: .hours(0), timeZone: "UTC")
        #expect(failure(of: zeroHours.buildSchedule()) == .some(.intervalTooShort))
    }

    @Test func upcomingRunsFollowCalendarDaysWeekdaysMonthsAndIntervals() throws {
        let daily = RoutineScheduleDraft(
            frequency: .day,
            hour: 7,
            minute: 0,
            timeZone: "UTC"
        )
        let dailyRuns = daily.upcomingRuns(
            count: 2,
            from: try isoDate("2026-01-01T08:00:00Z")
        )
        #expect(dailyRuns == [
            try isoDate("2026-01-02T07:00:00Z"),
            try isoDate("2026-01-03T07:00:00Z"),
        ])

        let weekly = RoutineScheduleDraft(
            frequency: .week,
            weekdays: [.monday, .wednesday, .friday],
            hour: 9,
            minute: 0,
            timeZone: "UTC"
        )
        let weeklyRuns = weekly.upcomingRuns(
            count: 4,
            from: try isoDate("2026-01-05T10:00:00Z")
        )
        #expect(weeklyRuns == [
            try isoDate("2026-01-07T09:00:00Z"),
            try isoDate("2026-01-09T09:00:00Z"),
            try isoDate("2026-01-12T09:00:00Z"),
            try isoDate("2026-01-14T09:00:00Z"),
        ])

        let monthly = RoutineScheduleDraft(
            frequency: .month,
            dayOfMonth: 31,
            hour: 9,
            minute: 0,
            timeZone: "UTC"
        )
        let monthlyRuns = monthly.upcomingRuns(
            count: 3,
            from: try isoDate("2026-01-31T10:00:00Z")
        )
        #expect(monthlyRuns == [
            try isoDate("2026-03-31T09:00:00Z"),
            try isoDate("2026-05-31T09:00:00Z"),
            try isoDate("2026-07-31T09:00:00Z"),
        ])

        let interval = RoutineScheduleDraft(frequency: .minutes15, timeZone: "UTC")
        let intervalRuns = interval.upcomingRuns(
            count: 3,
            from: try isoDate("2026-01-01T00:00:00Z")
        )
        #expect(intervalRuns == [
            try isoDate("2026-01-01T00:15:00Z"),
            try isoDate("2026-01-01T00:30:00Z"),
            try isoDate("2026-01-01T00:45:00Z"),
        ])
    }

    @Test func upcomingRunsHandleSpringForwardAndFallBackInOslo() throws {
        let springDraft = RoutineScheduleDraft(
            frequency: .day,
            hour: 2,
            minute: 30,
            timeZone: "Europe/Oslo"
        )
        let springRuns = springDraft.upcomingRuns(
            count: 2,
            from: try isoDate("2026-03-28T12:00:00Z")
        )
        #expect(springRuns == [
            try isoDate("2026-03-29T01:00:00Z"),
            try isoDate("2026-03-30T00:30:00Z"),
        ])

        let fallDraft = RoutineScheduleDraft(
            frequency: .day,
            hour: 2,
            minute: 30,
            timeZone: "Europe/Oslo"
        )
        let fallRuns = fallDraft.upcomingRuns(
            count: 2,
            from: try isoDate("2026-10-24T12:00:00Z")
        )
        #expect(fallRuns == [
            try isoDate("2026-10-25T00:30:00Z"),
            try isoDate("2026-10-26T01:30:00Z"),
        ])
    }

    @Test func upcomingSummaryGivesNextAndFollowingDates() throws {
        let draft = RoutineScheduleDraft(
            frequency: .day,
            hour: 2,
            minute: 30,
            timeZone: "UTC"
        )
        let summary = draft.upcomingSummary(from: try isoDate("2026-12-27T12:00:00Z"))
        #expect(summary.primary == "Next: Monday 28 December, 02:30")
        #expect(summary.secondary == "Then Tuesday 29 and Wednesday 30")

        var invalid = RoutineScheduleDraft(timeZone: "UTC")
        invalid.frequency = .week
        invalid.weekdays = []
        let emptySummary = invalid.upcomingSummary(from: try isoDate("2026-12-27T12:00:00Z"))
        #expect(emptySummary.primary == "No upcoming runs")
        #expect(emptySummary.secondary == nil)
    }

    @Test func summaryFormatterUsesPlainEnglishAndFallsBackToCron() throws {
        let paused = fixtureRoutine(enabled: false)
        #expect(RoutineScheduleFormatter.summary(for: paused) == "Paused")

        let interval = fixtureRoutine(
            schedule: .interval(everyMinutes: 120),
            timeZone: "UTC",
            nextRunAt: try isoDate("2026-12-27T11:00:00Z")
        )
        #expect(
            RoutineScheduleFormatter.summary(for: interval, now: try isoDate("2026-12-27T09:00:00Z"))
                == "Every 2 hours · next 11:00"
        )

        let daily = fixtureRoutine(schedule: .cron(expression: "0 7 * * *"))
        #expect(RoutineScheduleFormatter.summary(for: daily) == "Every day at 07:00")

        let weekdays = fixtureRoutine(schedule: .cron(expression: "30 2 * * 1-5"))
        #expect(RoutineScheduleFormatter.summary(for: weekdays) == "Weekdays at 02:30")

        let sundays = fixtureRoutine(schedule: .cron(expression: "0 16 * * 0"))
        #expect(RoutineScheduleFormatter.summary(for: sundays) == "Sundays at 16:00")

        let monthly = fixtureRoutine(schedule: .cron(expression: "0 9 15 * *"))
        #expect(RoutineScheduleFormatter.summary(for: monthly) == "Monthly on the 15th at 09:00")

        let complex = fixtureRoutine(schedule: .cron(expression: "0,30 9-17 * * 1-5"))
        #expect(RoutineScheduleFormatter.summary(for: complex) == "0,30 9-17 * * 1-5")
    }
}
