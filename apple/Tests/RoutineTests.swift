import Foundation
import Testing
@testable import TapsCore

struct RoutineTests {
    @Test func decodesAndEncodesRoutineWithCronScheduleAndLastRun() throws {
        let json = """
        {
          "id": "r1",
          "botId": "b1",
          "title": "Morning summary",
          "prompt": "Summarize my day",
          "schedule": {"type": "cron", "expression": "0 7 * * *"},
          "timeZone": "Europe/Oslo",
          "enabled": true,
          "nextRunAt": "2026-01-03T06:00:00Z",
          "lastRun": {
            "id": "run1",
            "routineId": "r1",
            "taskId": "t1",
            "trigger": "scheduled",
            "status": "completed",
            "scheduledFor": "2026-01-02T06:00:00Z",
            "skipReason": null,
            "summary": "All good",
            "errorMessage": null,
            "startedAt": "2026-01-02T06:00:01Z",
            "completedAt": "2026-01-02T06:00:31Z"
          },
          "createdAt": "2026-01-01T10:00:00Z",
          "updatedAt": "2026-01-02T06:00:31Z"
        }
        """
        let routine = try decodeModel(Routine.self, from: json)
        #expect(routine.id == "r1")
        #expect(routine.botId == "b1")
        #expect(routine.schedule == .cron(expression: "0 7 * * *"))
        #expect(routine.timeZone == "Europe/Oslo")
        #expect(routine.enabled)
        #expect(routine.nextRunAt == testDate(1767420000))
        #expect(routine.lastRun?.taskId == "t1")
        #expect(routine.lastRun?.status == .completed)
        #expect(routine.lastRun?.trigger == .scheduled)
        #expect(routine.lastRun?.skipReason == nil)
        #expect(routine.lastRun?.summary == "All good")
        #expect(routine.lastRun?.completedAt == testDate(1767333631))

        let data = try JSONCoding.makeEncoder().encode(routine)
        let decoded = try JSONCoding.makeDecoder().decode(Routine.self, from: data)
        #expect(decoded == routine)
    }

    @Test func decodesAndEncodesIntervalSchedule() throws {
        let schedule = RoutineSchedule.interval(everyMinutes: 120)
        let data = try JSONCoding.makeEncoder().encode(schedule)
        let object = try decodeJSONObject(data)
        #expect(object == [
            "type": .string("interval"),
            "everyMinutes": .number(120),
        ])
        let decoded = try decodeModel(RoutineSchedule.self, from: #"{"type":"interval","everyMinutes":120}"#)
        #expect(decoded == schedule)

        let cron = RoutineSchedule.cron(expression: "*/15 * * * *")
        let cronData = try JSONCoding.makeEncoder().encode(cron)
        let cronObject = try decodeJSONObject(cronData)
        #expect(cronObject == [
            "type": .string("cron"),
            "expression": .string("*/15 * * * *"),
        ])
        let decodedCron = try decodeModel(RoutineSchedule.self, from: #"{"type":"cron","expression":"*/15 * * * *"}"#)
        #expect(decodedCron == cron)
    }

    @Test func decodesSkippedRunWithReasonAndUnknownValues() throws {
        let json = """
        {
          "id": "run2",
          "routineId": "r1",
          "taskId": null,
          "trigger": "scheduled",
          "status": "skipped",
          "scheduledFor": "2026-01-02T06:00:00Z",
          "skipReason": "server_offline",
          "summary": null,
          "errorMessage": null,
          "startedAt": "2026-01-02T06:00:00Z",
          "completedAt": "2026-01-02T07:30:00Z"
        }
        """
        let run = try decodeModel(RoutineRun.self, from: json)
        #expect(run.status == .skipped)
        #expect(run.skipReason == .serverOffline)
        #expect(run.taskId == nil)
        #expect(run.scheduledFor == testDate(1767333600))
        #expect(run.completedAt == testDate(1767339000))
        let data = try JSONCoding.makeEncoder().encode(run)
        #expect(try JSONCoding.makeDecoder().decode(RoutineRun.self, from: data) == run)

        let unknown = try decodeModel(
            RoutineRun.self,
            from: """
            {
              "id": "run3", "routineId": "r1", "taskId": null,
              "trigger": "future", "status": "future_state",
              "scheduledFor": null, "skipReason": "future_reason",
              "summary": null, "errorMessage": null,
              "startedAt": "2026-01-02T06:00:00Z", "completedAt": null
            }
            """
        )
        #expect(unknown.status == .unknown)
        #expect(unknown.trigger == .unknown)
        #expect(unknown.skipReason == .unknown)
    }

    @Test func encodesRoutineCreateAndPatch() throws {
        let create = RoutineCreate(
            botId: "b1",
            title: "Morning",
            prompt: "Do it",
            schedule: .cron(expression: "0 7 * * *"),
            timeZone: "Europe/Oslo",
            enabled: false
        )
        let createData = try JSONCoding.makeEncoder().encode(create)
        let createObject = try decodeJSONObject(createData)
        #expect(createObject == [
            "botId": .string("b1"),
            "title": .string("Morning"),
            "prompt": .string("Do it"),
            "schedule": .object([
                "type": .string("cron"),
                "expression": .string("0 7 * * *"),
            ]),
            "timeZone": .string("Europe/Oslo"),
            "enabled": .bool(false),
        ])
        let createDefault = RoutineCreate(
            botId: "b1",
            title: "Morning",
            prompt: "Do it",
            schedule: .interval(everyMinutes: 30),
            timeZone: "UTC"
        )
        let createDefaultData = try JSONCoding.makeEncoder().encode(createDefault)
        let createDefaultObject = try decodeJSONObject(createDefaultData)
        #expect(createDefaultObject["enabled"] == nil)
        #expect(createDefaultObject["schedule"] == .object([
            "type": .string("interval"),
            "everyMinutes": .number(30),
        ]))

        let patch = RoutinePatch(
            title: "New title",
            schedule: .interval(everyMinutes: 60),
            enabled: true
        )
        let patchData = try JSONCoding.makeEncoder().encode(patch)
        let patchObject = try decodeJSONObject(patchData)
        #expect(patchObject == [
            "title": .string("New title"),
            "schedule": .object([
                "type": .string("interval"),
                "everyMinutes": .number(60),
            ]),
            "enabled": .bool(true),
        ])
        #expect(RoutinePatch().isEmpty)
        #expect(!patch.isEmpty)
    }

    @Test func taskListItemAndDeletedEventCarryRoutineFields() throws {
        let taskJSON = fixtureTaskJSON(id: "t1", routineId: "r1")
        let task = try decodeModel(TaskListItem.self, from: taskJSON)
        #expect(task.routineId == "r1")
        let legacy = try decodeModel(TaskListItem.self, from: fixtureTaskJSON(id: "t2"))
        #expect(legacy.routineId == nil)

        let deleted = try decodeModel(
            TaskStreamEvent.self,
            from: #"{"type":"task.deleted","taskId":"t1","botId":"b1","chatId":"c1"}"#
        )
        #expect(deleted == .deleted(taskId: "t1", botId: "b1", chatId: "c1"))
        #expect(deleted.task == nil)
        #expect(deleted.isTerminal)
        let deletedWithoutChat = try decodeModel(
            TaskStreamEvent.self,
            from: #"{"type":"task.deleted","taskId":"t1","botId":"b1","chatId":null}"#
        )
        #expect(deletedWithoutChat == .deleted(taskId: "t1", botId: "b1", chatId: nil))
    }
}
