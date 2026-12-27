import Foundation
import Testing
@testable import TapsCore

private let actionApprovalJSON = """
{"id":"a1","botId":"b1","chatId":"c1","taskId":null,"kind":"action","title":"Lower the heating?","detail":"16° until Friday","facts":[{"label":"Living room","value":"21° → 16°"},{"label":"Bedroom","value":"19° → 16°"},{"label":"Living room","value":"21° → 16°"}],"factsCut":false,"connectorId":"home-assistant","connectorName":"Home Assistant","toolName":"set_temp","actionLabel":"Set to 16°","risk":"normal","options":[],"recommendedOptionId":null,"selectedOptionId":null,"status":"pending","execution":"none","createdAt":"2026-01-02T03:04:05.678Z","expiresAt":"2026-01-03T03:04:05.678Z","answeredAt":null}
"""

struct ApprovalTests {
    private func parsedDate(_ text: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }

    @Test func decodesApprovalWithStableFactIDsAndDates() throws {
        let approval = try decodeModel(Approval.self, from: actionApprovalJSON)
        let created = try parsedDate("2026-01-02T03:04:05.678Z")
        let expires = try parsedDate("2026-01-03T03:04:05.678Z")
        #expect(approval.id == "a1")
        #expect(approval.botId == "b1")
        #expect(approval.chatId == "c1")
        #expect(approval.taskId == nil)
        #expect(approval.kind == .action)
        #expect(approval.risk == .normal)
        #expect(approval.status == .pending)
        #expect(approval.execution == .none)
        #expect(approval.title == "Lower the heating?")
        #expect(approval.detail == "16° until Friday")
        #expect(approval.facts.map(\.id) == [0, 1, 2])
        #expect(approval.facts[0] == ApprovalFact(label: "Living room", value: "21° → 16°"))
        #expect(approval.facts[2].label == "Living room")
        #expect(approval.factsCut == false)
        #expect(approval.connectorId == "home-assistant")
        #expect(approval.connectorName == "Home Assistant")
        #expect(approval.toolName == "set_temp")
        #expect(approval.actionLabel == "Set to 16°")
        #expect(approval.options.isEmpty)
        #expect(approval.recommendedOptionId == nil)
        #expect(approval.selectedOptionId == nil)
        #expect(approval.createdAt == created)
        #expect(approval.expiresAt == expires)
        #expect(approval.answeredAt == nil)
    }

    @Test func decodesUnknownEnumValuesAndMissingOptionalFields() throws {
        let unknownJSON = """
        {"id":"a1","botId":"b1","kind":"future_kind","title":"Mystery","risk":"sometimes","status":"paused","execution":"later","createdAt":"2026-01-02T03:04:05Z","expiresAt":"2026-01-03T03:04:05Z"}
        """
        let unknown = try decodeModel(Approval.self, from: unknownJSON)
        #expect(unknown.kind == .unknown)
        #expect(unknown.risk == .unknown)
        #expect(unknown.status == .unknown)
        #expect(unknown.execution == .unknown)
        #expect(unknown.chatId == nil)
        #expect(unknown.taskId == nil)
        #expect(unknown.detail.isEmpty)
        #expect(unknown.facts.isEmpty)
        #expect(unknown.factsCut == false)
        #expect(unknown.options.isEmpty)
        #expect(unknown.connectorId == nil)
        #expect(unknown.connectorName == nil)
        #expect(unknown.toolName == nil)
        #expect(unknown.recommendedOptionId == nil)
        #expect(unknown.selectedOptionId == nil)
        #expect(unknown.answeredAt == nil)
        #expect(!unknown.allowsOneTap)
        #expect(unknown.compactLabel == "Review")
        #expect(unknown.declineLabel == "Don't do it")
        #expect(unknown.warning == nil)
        #expect(unknown.imageName == nil)
    }

    @Test func actionHelpersFollowRiskFactsAndActionLabel() {
        let oneTap = fixtureApproval(
            kind: .action,
            title: "Update the light?",
            detail: "Living room",
            facts: [
                ApprovalFact(id: 0, label: "Brightness", value: "50 → 80"),
                ApprovalFact(id: 1, label: "Colour", value: "Warm"),
            ],
            connectorId: "home-assistant",
            connectorName: "Home Assistant",
            actionLabel: "Update",
            risk: .normal,
            status: .pending
        )
        #expect(oneTap.allowsOneTap)
        #expect(oneTap.compactLabel == "Update")
        #expect(oneTap.declineLabel == "Don't do it")
        #expect(oneTap.confirmLabel(selected: nil) == "Update")
        #expect(oneTap.serviceLine == "Taps wants to do this in Home Assistant.")
        #expect(oneTap.warning == nil)
        #expect(oneTap.imageName == "Connectors/home-assistant")

        let byName = fixtureApproval(connectorId: "custom-id", connectorName: "GitHub")
        #expect(byName.imageName == "Connectors/github")

        let permanent = fixtureApproval(
            facts: [
                ApprovalFact(label: "", value: "fix/login-timeout"),
                ApprovalFact(label: "", value: "test/new-parser"),
                ApprovalFact(label: "", value: "old-readme"),
            ],
            actionLabel: "Delete 3",
            risk: .permanent
        )
        #expect(!permanent.allowsOneTap)
        #expect(permanent.compactLabel == "Review")
        #expect(permanent.declineLabel == "Keep them")
        #expect(permanent.warning == "This can't be undone from Taps.")
        #expect(permanent.serviceLine == "Taps wants to do this in GitHub.")

        let single = fixtureApproval(
            facts: [ApprovalFact(label: "Path", value: "/x")],
            actionLabel: "Remove file",
            risk: .permanent
        )
        #expect(single.declineLabel == "Keep it")

        let permanentUpdate = fixtureApproval(actionLabel: "Update", risk: .permanent)
        #expect(permanentUpdate.declineLabel == "Don't do it")

        let cut = fixtureApproval(factsCut: true, actionLabel: "Update", risk: .normal)
        #expect(!cut.allowsOneTap)
        #expect(cut.compactLabel == "Review")

        let answered = fixtureApproval(status: .approved)
        #expect(!answered.allowsOneTap)
        #expect(answered.compactLabel == "Review")
    }

    @Test func choiceHelpersAndConfirmLabel() {
        let options = [
            ApprovalOption(id: "1", label: "Brightwell, €9,450", detail: ""),
            ApprovalOption(id: "2", label: "Northside, €8,900", detail: "Cheapest, but louder at night."),
            ApprovalOption(id: "3", label: "Alder & Sons", detail: "Can start in January."),
        ]
        let choice = fixtureApproval(
            kind: .choice,
            title: "Which quote should I accept?",
            detail: "All three fit the house.",
            facts: [],
            connectorId: nil,
            connectorName: nil,
            toolName: nil,
            actionLabel: "Accept",
            risk: .normal,
            options: options,
            recommendedOptionId: "1"
        )
        #expect(!choice.allowsOneTap)
        #expect(choice.compactLabel == "Choose")
        #expect(choice.declineLabel == "None of these")
        #expect(choice.confirmLabel(selected: options[0]) == "Accept Brightwell")
        #expect(choice.confirmLabel(selected: options[1]) == "Accept Northside")
        #expect(choice.confirmLabel(selected: nil) == "Accept")
        #expect(choice.serviceLine.isEmpty)
        #expect(choice.warning == nil)
    }

    @Test func encodesApprovalAnswers() throws {
        let approve = try decodeJSONObject(JSONEncoder().encode(ApprovalAnswer.approve(optionId: "2")))
        #expect(approve == ["decision": .string("approve"), "optionId": .string("2")])
        let plainApprove = try decodeJSONObject(JSONEncoder().encode(ApprovalAnswer.approve(optionId: nil)))
        #expect(plainApprove == ["decision": .string("approve")])
        let deny = try decodeJSONObject(JSONEncoder().encode(ApprovalAnswer.deny))
        #expect(deny == ["decision": .string("deny")])
    }

    @Test func decodesApprovalRecordBlocksWithOptionalFieldsAndOlderRows() throws {
        let approved = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"approval","approvalId":"a1","title":"Delete file","state":"approved","answeredAt":"2026-01-02T03:04:06Z","choice":"Brightwell"}"#
        )
        #expect(approved == .approval(
            approvalId: "a1",
            title: "Delete file",
            state: .approved,
            answeredAt: testDate(1_767_323_046),
            outcome: nil,
            choice: "Brightwell"
        ))
        let expired = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"approval","approvalId":"a2","title":"Old","state":"denied","outcome":"expired"}"#
        )
        #expect(expired == .approval(
            approvalId: "a2",
            title: "Old",
            state: .denied,
            answeredAt: nil,
            outcome: "expired",
            choice: nil
        ))
        let older = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"approval","approvalId":"a3","title":"Old row","state":"approved"}"#
        )
        #expect(older == .approval(
            approvalId: "a3",
            title: "Old row",
            state: .approved,
            answeredAt: nil,
            outcome: nil,
            choice: nil
        ))
    }

    @Test func decodesApprovalTaskStreamEventsAndKeepsStreamOpen() async throws {
        let approval = try decodeModel(Approval.self, from: actionApprovalJSON)
        let created = try decodeModel(
            TaskStreamEvent.self,
            from: "{\"type\":\"approval.created\",\"approval\":\(actionApprovalJSON)}"
        )
        #expect(created == .approvalCreated(approval))
        #expect(!created.isTerminal)
        #expect(created.task == nil)

        let updatedJSON = actionApprovalJSON.replacingOccurrences(of: "\"status\":\"pending\"", with: "\"status\":\"approved\"")
        let updated = try decodeModel(
            TaskStreamEvent.self,
            from: "{\"type\":\"approval.updated\",\"approval\":\(updatedJSON)}"
        )
        if case .approvalUpdated(let value) = updated {
            #expect(value.status == .approved)
        } else {
            Issue.record("Expected approvalUpdated")
        }
        #expect(!updated.isTerminal)
        #expect(updated.task == nil)

        let createdSSE = fixtureSSE(
            id: 1,
            type: "approval.created",
            fields: "\"approval\":\(actionApprovalJSON)"
        )
        let updatedSSE = fixtureSSE(
            id: 2,
            type: "approval.updated",
            fields: "\"approval\":\(updatedJSON)"
        )
        let stream = TaskEventStream(
            makeStreamingResponse(url: testURL(), chunks: [createdSSE, updatedSSE]),
            endsAtFinalEvent: false
        )
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == .approvalCreated(approval))
        let second = try await iterator.next()
        if case .approvalUpdated(let value) = second {
            #expect(value.status == .approved)
        } else {
            Issue.record("Expected approvalUpdated from stream")
        }
    }

    @Test func connectorApprovalModeAndToolAccessDecodeAndEncode() throws {
        let json = """
        {"id":"github","name":"GitHub","transport":"streamable-http","enabled":true,"approval":"always","source":"managed","status":"connected","tools":[{"name":"issues","description":"Read issues","offeredAs":"mcp__github__issues","access":"read"}],"url":"https://example.com/mcp","headers":[]}
        """
        let connector = try decodeModel(Connector.self, from: json)
        #expect(connector.approval == .always)
        #expect(connector.tools.first?.access == "read")

        let missing = try decodeModel(Connector.self, from: #"{"id":"a","name":"A","transport":"streamable-http","enabled":true,"source":"config","status":"connected"}"#)
        #expect(missing.approval == .changes)
        #expect(missing.tools.isEmpty)

        let future = try decodeModel(Connector.self, from: #"{"id":"a","name":"A","transport":"streamable-http","enabled":true,"approval":"sometimes","source":"config","status":"connected"}"#)
        #expect(future.approval == .unknown("sometimes"))
        #expect(future.approval.text == "sometimes")
        #expect(ConnectorApprovalMode.changes.text == "changes")
        #expect(ConnectorApprovalMode.always.text == "always")
        #expect(ConnectorApprovalMode.never.text == "never")

        let create = ConnectorCreate(
            name: "GitHub",
            approval: .always,
            connection: .http(url: "https://example.com/mcp", headers: [:])
        )
        let createBody = try decodeJSONObject(JSONEncoder().encode(create))
        #expect(createBody["approval"] == .string("always"))

        let patch = ConnectorPatch(approval: .never)
        #expect(!patch.isEmpty)
        let patchBody = try decodeJSONObject(JSONEncoder().encode(patch))
        #expect(patchBody == ["approval": .string("never")])
    }

    @Test func clientListsAndAnswersApprovals() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let updatedJSON = actionApprovalJSON.replacingOccurrences(of: "\"status\":\"pending\"", with: "\"status\":\"approved\"")
        let transport = ScriptedTransport(data: { request in
            if request.url.path == "/v1/approvals" {
                return (
                    Data("{\"approvals\":[\(actionApprovalJSON)]}".utf8),
                    makeHTTPResponse(url: request.url)
                )
            }
            if request.url.path == "/v1/approvals/a1/answer" {
                return (
                    Data("{\"approval\":\(updatedJSON)}".utf8),
                    makeHTTPResponse(url: request.url)
                )
            }
            return (Data("{}".utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let approvals = try await client.listApprovals(botId: "b1", status: .pending, limit: 50)
        #expect(approvals.count == 1)
        #expect(approvals.first?.id == "a1")
        let approved = try await client.answerApproval(id: "a1", .approve(optionId: "2"))
        #expect(approved.status == .approved)
        _ = try await client.answerApproval(id: "a1", .deny)

        let requests = transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/approvals")
        let query = try #require(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query == [
            URLQueryItem(name: "botId", value: "b1"),
            URLQueryItem(name: "status", value: "pending"),
            URLQueryItem(name: "limit", value: "50"),
        ])
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].body.isEmpty)

        #expect(requests[1].method == "POST")
        #expect(requests[1].url.path == "/v1/approvals/a1/answer")
        #expect(requests[1].headers["Content-Type"] == "application/json")
        #expect(try decodeJSONObject(requests[1].body) == [
            "decision": .string("approve"),
            "optionId": .string("2"),
        ])
        #expect(try decodeJSONObject(requests[2].body) == ["decision": .string("deny")])
    }
}
