import Foundation
import Testing
@testable import TapsCore

struct TranscriptTests {
    @Test func appliesEveryEventForATurn() {
        var transcript = Transcript()
        let user = fixtureMessage(
            id: "m1",
            seq: 1,
            role: .user,
            status: .complete,
            blocks: [.text("Hi")]
        )
        let streaming = fixtureAssistantMessage(id: "m2", seq: 2, status: .streaming)

        transcript.apply(.turnStarted(turnId: "t1", chatId: "c1", message: user))
        #expect(transcript.messages.count == 1)
        #expect(transcript.messages[0].turn == MessageTurn(id: "t1", status: .running, error: nil))

        transcript.apply(.messageStarted(turnId: "t1", message: streaming))
        #expect(transcript.messages.count == 2)

        transcript.apply(.blockStarted(turnId: "t1", messageId: "m2", index: 0, block: .text("")))
        transcript.apply(.blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "Hel"))
        transcript.apply(.blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "lo"))
        #expect(transcript.messages[1].blocks == [.text("Hello")])

        transcript.apply(.blockCompleted(turnId: "t1", messageId: "m2", index: 0, block: .text("Hello")))
        #expect(transcript.messages[1].blocks == [.text("Hello")])

        let completed = fixtureMessage(
            id: "m2",
            seq: 2,
            role: .assistant,
            status: .complete,
            blocks: [.text("Hello")],
            completedAt: 120
        )
        transcript.apply(.messageCompleted(turnId: "t1", message: completed))
        #expect(transcript.messages[1].status == .complete)
        #expect(transcript.messages[1].blocks == [.text("Hello")])

        transcript.apply(.turnCompleted(turnId: "t1"))
        #expect(
            transcript.messages[0].turn == MessageTurn(id: "t1", status: .completed, error: nil)
        )
    }

    @Test func messageFailedAndTurnFailedKeepTheError() {
        var transcript = Transcript()
        let streaming = fixtureAssistantMessage(id: "m2", seq: 2, status: .streaming)
        transcript.apply(.messageStarted(turnId: "t1", message: streaming))
        let failure = TurnFailure(code: "provider_error", message: "Boom.")
        let failedMessage = fixtureAssistantMessage(
            id: "m2",
            seq: 2,
            status: .failed,
            text: "Partial"
        )
        transcript.apply(.messageFailed(turnId: "t1", message: failedMessage, error: failure))
        #expect(transcript.messages[0].status == .failed)
        #expect(transcript.messages[0].blocks == [.text("Partial")])
        #expect(transcript.messages[0].turn?.status == .failed)
        #expect(transcript.messages[0].turn?.error == failure)

        var second = Transcript()
        let user = fixtureUserMessage(text: "Hi", turnStatus: .running)
        second.apply(.turnStarted(turnId: "t1", chatId: "c1", message: user))
        second.apply(.turnFailed(turnId: "t1", error: failure))
        #expect(second.messages[0].turn?.status == .failed)
        #expect(second.messages[0].turn?.error == failure)
    }

    @Test func ignoresUnknownIdsAndUnknownEvents() {
        var transcript = Transcript()
        let user = fixtureUserMessage(text: "Hi", turnStatus: .running)
        let streaming = fixtureAssistantMessage(id: "m2", seq: 2, status: .streaming)
        transcript.apply(.turnStarted(turnId: "t1", chatId: "c1", message: user))
        transcript.apply(.messageStarted(turnId: "t1", message: streaming))
        let before = transcript
        transcript.apply(.blockStarted(turnId: "t1", messageId: "gone", index: 0, block: .text("x")))
        transcript.apply(.blockDelta(turnId: "t1", messageId: "gone", index: 0, text: "x"))
        transcript.apply(.blockCompleted(turnId: "t1", messageId: "gone", index: 0, block: .text("x")))
        transcript.apply(.messageCompleted(turnId: "t1", message: fixtureAssistantMessage(id: "gone")))
        transcript.apply(.turnCompleted(turnId: "other"))
        transcript.apply(.turnFailed(turnId: "other", error: TurnFailure(code: "x", message: "y")))
        transcript.apply(.unknown(type: "future"))
        #expect(transcript.messages == before.messages)
        #expect(transcript.nextBefore == before.nextBefore)
    }

    @Test func blockGapsAreIgnored() {
        var transcript = Transcript()
        let streaming = fixtureAssistantMessage(id: "m2", seq: 1, status: .streaming)
        transcript.apply(.messageStarted(turnId: "t1", message: streaming))
        transcript.apply(.blockStarted(turnId: "t1", messageId: "m2", index: 1, block: .text("gap")))
        #expect(transcript.messages[0].blocks.isEmpty)
        transcript.apply(.blockStarted(turnId: "t1", messageId: "m2", index: 0, block: .text("")))
        transcript.apply(.blockStarted(turnId: "t1", messageId: "m2", index: 2, block: .text("gap")))
        transcript.apply(.blockDelta(turnId: "t1", messageId: "m2", index: 1, text: "nope"))
        transcript.apply(.blockCompleted(turnId: "t1", messageId: "m2", index: 2, block: .text("nope")))
        #expect(transcript.messages[0].blocks == [.text("")])
        transcript.apply(.blockCompleted(turnId: "t1", messageId: "m2", index: 0, block: .text("done")))
        #expect(transcript.messages[0].blocks == [.text("done")])
    }

    @Test func mergeOlderPagesThenReloadWithOverlapKeepsOlderMessages() {
        var transcript = Transcript()
        transcript.merge(fixturePage([
            fixtureMessage(id: "m4", seq: 4, blocks: [.text("four")]),
            fixtureMessage(id: "m5", seq: 5, blocks: [.text("five")]),
        ], nextBefore: 4))
        #expect(transcript.messages.map(\.seq) == [4, 5])
        #expect(transcript.nextBefore == 4)

        transcript.merge(fixturePage([
            fixtureMessage(id: "m1", seq: 1, blocks: [.text("one")]),
            fixtureMessage(id: "m2", seq: 2, blocks: [.text("two")]),
            fixtureMessage(id: "m3", seq: 3, blocks: [.text("three")]),
        ], nextBefore: nil))
        #expect(transcript.messages.map(\.seq) == [1, 2, 3, 4, 5])
        #expect(transcript.nextBefore == nil)

        transcript.merge(fixturePage([
            fixtureMessage(id: "m4", seq: 4, blocks: [.text("four again")]),
            fixtureMessage(id: "m5", seq: 5, blocks: [.text("five")]),
            fixtureMessage(id: "m6", seq: 6, blocks: [.text("six")]),
        ], nextBefore: 4))
        #expect(transcript.messages.map(\.seq) == [1, 2, 3, 4, 5, 6])
        #expect(transcript.messages.first(where: { $0.id == "m4" })?.blocks == [.text("four again")])
        #expect(transcript.nextBefore == nil)
    }

    @Test func reloadWithOverlapKeepsNextBefore() {
        var transcript = Transcript()
        transcript.merge(fixturePage([
            fixtureMessage(id: "m4", seq: 4, blocks: [.text("four")]),
            fixtureMessage(id: "m5", seq: 5, blocks: [.text("five")]),
        ], nextBefore: 4))
        transcript.merge(fixturePage([
            fixtureMessage(id: "m5", seq: 5, blocks: [.text("five changed")]),
            fixtureMessage(id: "m6", seq: 6, blocks: [.text("six")]),
        ], nextBefore: 5))
        #expect(transcript.messages.map(\.id) == ["m4", "m5", "m6"])
        #expect(transcript.messages[1].blocks == [.text("five changed")])
        #expect(transcript.nextBefore == 4)
    }

    @Test func reloadWithoutOverlapReplacesEverything() {
        var transcript = Transcript()
        transcript.merge(fixturePage([
            fixtureMessage(id: "m1", seq: 1),
            fixtureMessage(id: "m2", seq: 2),
            fixtureMessage(id: "m3", seq: 3),
        ], nextBefore: 1))
        transcript.merge(fixturePage([
            fixtureMessage(id: "m10", seq: 10),
            fixtureMessage(id: "m11", seq: 11),
        ], nextBefore: 10))
        #expect(transcript.messages.map(\.id) == ["m10", "m11"])
        #expect(transcript.nextBefore == 10)
    }

    @Test func mergeSortsAndKeepsOneCopyPerId() {
        var transcript = Transcript()
        transcript.merge(fixturePage([
            fixtureMessage(id: "m2", seq: 2, blocks: [.text("old")]),
            fixtureMessage(id: "m1", seq: 1),
            fixtureMessage(id: "m2", seq: 2, blocks: [.text("new")]),
        ], nextBefore: nil))
        #expect(transcript.messages.map(\.id) == ["m1", "m2"])
        #expect(transcript.messages[1].blocks == [.text("new")])
    }

    @Test func negativeBlockIndexesAreIgnored() {
        var transcript = Transcript()
        let streaming = fixtureAssistantMessage(id: "m2", seq: 1, status: .streaming)
        transcript.apply(.messageStarted(turnId: "t1", message: streaming))
        let before = transcript
        transcript.apply(.blockStarted(turnId: "t1", messageId: "m2", index: -1, block: .text("bad")))
        transcript.apply(.blockCompleted(turnId: "t1", messageId: "m2", index: -1, block: .text("bad")))
        transcript.apply(.blockDelta(turnId: "t1", messageId: "m2", index: -1, text: "bad"))
        #expect(transcript == before)
    }
}
