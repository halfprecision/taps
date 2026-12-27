import Foundation
import Testing
@testable import TapsCore

@MainActor
struct RoutinesModelTests {
    private func makeModel(service: FakeTapsService, botId: String = "b1") -> RoutinesModel {
        RoutinesModel(botId: botId, service: service)
    }

    @Test func loadFetchesFiltersAndKeepsListOnFailure() async {
        let service = FakeTapsService()
        let later = fixtureRoutine(
            id: "r2",
            botId: "b1",
            title: "Later",
            enabled: true,
            nextRunAt: testDate(3000),
            created: 100
        )
        let sooner = fixtureRoutine(
            id: "r1",
            botId: "b1",
            title: "Sooner",
            enabled: true,
            nextRunAt: testDate(2000),
            created: 200
        )
        let paused = fixtureRoutine(
            id: "r3",
            botId: "b1",
            title: "Paused",
            enabled: false,
            nextRunAt: nil,
            created: 300
        )
        let otherBot = fixtureRoutine(id: "r4", botId: "b2", title: "Other")
        service.routineStore.setRoutines([paused, later, sooner, otherBot])
        let model = makeModel(service: service)

        await model.load()
        #expect(model.hasLoaded)
        #expect(!model.isLoading)
        #expect(model.problem == nil)
        #expect(model.routines.map(\.id) == ["r1", "r2", "r3"])
        #expect(
            service.routineStore.calls
                == [.list(botId: "b1", limit: 200)]
        )

        service.routineStore.setListError(.unreachable(.cannotConnectToHost))
        await model.load()
        #expect(model.problem == .cannotReach)
        #expect(model.routines.map(\.id) == ["r1", "r2", "r3"])
        #expect(model.hasLoaded)
    }

    @Test func loadDetailFetchesRoutineAndRunsAndReportsMissing() async {
        let service = FakeTapsService()
        let routine = fixtureRoutine(id: "r1")
        let completed = fixtureRoutineRun(id: "run1", routineId: "r1", status: .completed)
        let failed = fixtureRoutineRun(
            id: "run2",
            routineId: "r1",
            status: .failed,
            errorMessage: "Boom",
            started: 1100
        )
        let skipped = fixtureRoutineRun(
            id: "run3",
            routineId: "r1",
            taskId: nil,
            status: .skipped,
            skipReason: .stillRunning,
            started: 1200
        )
        service.routineStore.setRoutines([routine])
        service.routineStore.setRuns([skipped, failed, completed], for: "r1")
        let model = makeModel(service: service)

        await model.loadDetail(id: "r1")
        #expect(model.openRoutine == routine)
        #expect(model.runs.map(\.id) == ["run3", "run2", "run1"])
        #expect(!model.runsLoading)
        #expect(model.runsProblem == nil)
        #expect(service.routineStore.calls.contains(.get(id: "r1")))
        #expect(service.routineStore.calls.contains(.listRuns(id: "r1", limit: 50)))

        service.routineStore.setGetError(.server(status: 404, code: "not_found", message: "Not found."))
        await model.loadDetail(id: "missing")
        #expect(model.openRoutine == nil)
        #expect(model.runs.isEmpty)
        #expect(model.runsProblem == "That routine no longer exists.")

        let other = fixtureRoutine(id: "r2", title: "Other")
        service.routineStore.setGetError(nil)
        service.routineStore.setRoutines([other])
        service.routineStore.setRunsError(.server(status: 500, code: "internal", message: "Runs failed."))
        await model.loadDetail(id: "r2")
        #expect(model.openRoutine == other)
        #expect(model.runsProblem == "Runs failed.")
    }

    @Test func createValidatesAndStoresTheCreatedRoutine() async {
        let service = FakeTapsService()
        let model = makeModel(service: service)

        let blankTitle = await model.create(
            title: "   ",
            prompt: "Summarize",
            schedule: .cron(expression: "0 7 * * *"),
            timeZone: "UTC"
        )
        #expect(blankTitle == nil)
        #expect(model.actionProblem == "Give the routine a title.")
        #expect(service.routineStore.calls.isEmpty)

        let blankPrompt = await model.create(
            title: "Morning",
            prompt: " \n ",
            schedule: .cron(expression: "0 7 * * *"),
            timeZone: "UTC"
        )
        #expect(blankPrompt == nil)
        #expect(model.actionProblem == "Say what the routine should do.")
        #expect(service.routineStore.calls.isEmpty)

        let created = await model.create(
            title: "  Morning  ",
            prompt: "  Summarize my day  ",
            schedule: .cron(expression: "0 7 * * *"),
            timeZone: "Europe/Oslo",
            enabled: false
        )
        #expect(created?.id == "r1")
        #expect(created?.title == "Morning")
        #expect(created?.prompt == "Summarize my day")
        #expect(created?.enabled == false)
        #expect(created?.nextRunAt == nil)
        #expect(model.actionProblem == nil)
        #expect(!model.isWorking)
        #expect(model.routines.map(\.id) == ["r1"])
        #expect(service.routineStore.calls == [
            .create(RoutineCreate(
                botId: "b1",
                title: "Morning",
                prompt: "Summarize my day",
                schedule: .cron(expression: "0 7 * * *"),
                timeZone: "Europe/Oslo",
                enabled: false
            )),
        ])

        service.routineStore.setCreateError(.server(
            status: 409,
            code: "too_many_routines",
            message: "A bot can have at most 100 routines."
        ))
        let tooMany = await model.create(
            title: "Another",
            prompt: "Do it",
            schedule: .interval(everyMinutes: 30),
            timeZone: "UTC"
        )
        #expect(tooMany == nil)
        #expect(model.actionProblem == "A bot can have at most 100 routines.")
    }

    @Test func updateChangesTheRoutineAndHandlesNotFound() async {
        let service = FakeTapsService()
        let routine = fixtureRoutine(id: "r1")
        service.routineStore.setRoutines([routine])
        let model = makeModel(service: service)
        await model.load()

        let updated = await model.update(
            id: "r1",
            RoutinePatch(title: "Updated", prompt: "New prompt")
        )
        #expect(updated?.title == "Updated")
        #expect(updated?.prompt == "New prompt")
        #expect(model.routines.first?.title == "Updated")
        #expect(service.routineStore.calls.contains(.update(
            id: "r1",
            patch: RoutinePatch(title: "Updated", prompt: "New prompt")
        )))

        service.routineStore.setUpdateError(.server(
            status: 404,
            code: "not_found",
            message: "Not found."
        ))
        let missing = await model.update(id: "r1", RoutinePatch(title: "Gone"))
        #expect(missing == nil)
        #expect(model.actionProblem == "That routine no longer exists.")
        #expect(model.routines.isEmpty)
    }

    @Test func setEnabledOptimisticallyUpdatesAndRollsBackOnError() async {
        let service = FakeTapsService()
        let routine = fixtureRoutine(
            id: "r1",
            enabled: true,
            nextRunAt: testDate(2000)
        )
        service.routineStore.setRoutines([routine])
        let model = makeModel(service: service)
        await model.load()

        let paused = await model.setEnabled(id: "r1", enabled: false)
        #expect(paused)
        #expect(model.actionProblem == nil)
        #expect(model.routines.first?.enabled == false)
        #expect(model.routines.first?.nextRunAt == nil)
        #expect(service.routineStore.calls.contains(.update(
            id: "r1",
            patch: RoutinePatch(enabled: false)
        )))

        let visible = model.routines.first
        service.routineStore.setUpdateError(.unreachable(.cannotConnectToHost))
        let failed = await model.setEnabled(id: "r1", enabled: true)
        #expect(!failed)
        #expect(model.routines.first?.enabled == false)
        #expect(model.routines.first == visible)
        let connection = ConnectionProblem(.unreachable(.cannotConnectToHost))
        #expect(model.actionProblem == "\(connection.title). \(connection.advice)")

        model.clearActionProblem()
        #expect(model.actionProblem == nil)

        service.routineStore.setUpdateError(nil)
        let noChange = await model.setEnabled(id: "r1", enabled: false)
        #expect(noChange)
        let missing = await model.setEnabled(id: "missing", enabled: true)
        #expect(!missing)
    }

    @Test func deleteRemovesRoutineAndReportsErrors() async {
        let service = FakeTapsService()
        service.routineStore.setRoutines([
            fixtureRoutine(id: "r1"),
            fixtureRoutine(id: "r2", title: "Second"),
        ])
        let model = makeModel(service: service)
        await model.load()
        await model.loadDetail(id: "r1")

        let deleted = await model.delete(id: "r1")
        #expect(deleted)
        #expect(model.routines.map(\.id) == ["r2"])
        #expect(model.openRoutine == nil)
        #expect(service.routineStore.calls.contains(.delete(id: "r1")))

        service.routineStore.setDeleteError(.server(
            status: 404,
            code: "not_found",
            message: "Not found."
        ))
        let missing = await model.delete(id: "r2")
        #expect(!missing)
        #expect(model.actionProblem == "That routine no longer exists.")
        #expect(model.routines.isEmpty)
    }

    @Test func runNowReturnsTheTaskAndReportsErrors() async {
        let service = FakeTapsService()
        service.routineStore.setRoutines([fixtureRoutine(id: "r1")])
        let model = makeModel(service: service)
        await model.load()

        let task = await model.runNow(id: "r1")
        #expect(task?.item.routineId == "r1")
        #expect(task?.item.title == "Morning summary")
        #expect(task?.prompt == "Summarize my day")
        #expect(task?.item.status == .queued)
        #expect(service.routineStore.calls.contains(.runNow(id: "r1")))
        #expect(model.actionProblem == nil)

        service.routineStore.setRunNowError(.server(
            status: 503,
            code: "shutting_down",
            message: "The server is shutting down."
        ))
        let failed = await model.runNow(id: "r1")
        #expect(failed == nil)
        #expect(model.actionProblem == "The server is shutting down.")

        service.routineStore.setRunNowError(.server(
            status: 404,
            code: "not_found",
            message: "Not found."
        ))
        let missing = await model.runNow(id: "r1")
        #expect(missing == nil)
        #expect(model.actionProblem == "That routine no longer exists.")
        #expect(model.routines.isEmpty)
    }

    @Test func consecutiveFailuresCountsLeadingFailedRuns() async {
        let service = FakeTapsService()
        let failed = fixtureRoutineRun(
            id: "run3",
            routineId: "r1",
            status: .failed,
            errorMessage: "Timeout",
            started: 1300
        )
        let routine = fixtureRoutine(id: "r1", lastRun: failed)
        service.routineStore.setRoutines([routine])
        service.routineStore.setRuns([
            failed,
            fixtureRoutineRun(
                id: "run2",
                routineId: "r1",
                status: .failed,
                errorMessage: "Boom",
                started: 1200
            ),
            fixtureRoutineRun(id: "run1", routineId: "r1", status: .completed, started: 1100),
        ], for: "r1")
        let model = makeModel(service: service)
        await model.load()
        #expect(model.consecutiveFailures(for: routine) == 1)

        await model.loadDetail(id: "r1")
        #expect(model.consecutiveFailures(for: model.openRoutine ?? routine) == 2)

        let healthy = fixtureRoutine(
            id: "r2",
            lastRun: fixtureRoutineRun(id: "ok", status: .completed)
        )
        #expect(model.consecutiveFailures(for: healthy) == 0)
        let neverRun = fixtureRoutine(id: "r3", lastRun: nil)
        #expect(model.consecutiveFailures(for: neverRun) == 0)
    }
}
