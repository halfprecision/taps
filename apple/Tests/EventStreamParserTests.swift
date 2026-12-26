import Foundation
import Testing
@testable import TapsCore

struct EventStreamParserTests {
    private let sampleStream = """
    : ping

    id: 1
    event: turn.started
    data: {"type":"turn.started"}

    id: 2
    event: block.delta
    data: {"type":"block.delta","text":"Hello"}

    id: 3
    data: line one
    data: line two

    : keep-alive

    id: 4
    event: turn.completed
    data: {"type":"turn.completed"}


    """

    private let sampleEvents: [ServerSentEvent] = [
        ServerSentEvent(id: "1", event: "turn.started", data: #"{"type":"turn.started"}"#),
        ServerSentEvent(id: "2", event: "block.delta", data: #"{"type":"block.delta","text":"Hello"}"#),
        ServerSentEvent(id: "3", event: "message", data: "line one\nline two"),
        ServerSentEvent(id: "4", event: "turn.completed", data: #"{"type":"turn.completed"}"#),
    ]

    private func parseChunks(_ chunks: [Data]) -> [ServerSentEvent] {
        var parser = EventStreamParser()
        var events: [ServerSentEvent] = []
        for chunk in chunks {
            events.append(contentsOf: parser.append(chunk))
        }
        return events
    }

    @Test func parsesWholeStream() {
        let events = parseChunks([Data(sampleStream.utf8)])
        #expect(events == sampleEvents)
    }

    @Test func everyByteSplitAndByteAtATimeMatch() {
        let data = Data(sampleStream.utf8)
        let baseline = parseChunks([data])
        #expect(baseline == sampleEvents)

        for offset in 0...data.count {
            let prefix = Data(data.prefix(offset))
            let suffix = Data(data.dropFirst(offset))
            #expect(parseChunks([prefix, suffix]) == baseline)
        }

        var oneByteChunks: [Data] = []
        for byte in data {
            oneByteChunks.append(Data([byte]))
        }
        #expect(parseChunks(oneByteChunks) == baseline)
    }

    @Test func decodesMultibyteCharactersAcrossChunks() {
        let text = "Grüße 👋🏽"
        let data = Data("data: \(text)\n\n".utf8)
        var chunks: [Data] = []
        for byte in data {
            chunks.append(Data([byte]))
        }
        let events = parseChunks(chunks)
        #expect(events == [ServerSentEvent(id: nil, event: "message", data: text)])
        #expect(parseChunks([data]) == events)
    }

    @Test func handlesCRLFCRAndSplitCRLF() {
        let stream = "data: a\r\n\r\ndata: b\r\rdata: c\n\n"
        let events = parseChunks([Data(stream.utf8)])
        #expect(events.map(\.data) == ["a", "b", "c"])

        let split = parseChunks([
            Data("data: x\r".utf8),
            Data("\n\r".utf8),
            Data("\n".utf8),
        ])
        #expect(split == [ServerSentEvent(id: nil, event: "message", data: "x")])
    }

    @Test func ignoresCommentsAndStripsLeadingBOM() {
        var payload = Data([0xEF, 0xBB, 0xBF])
        payload.append(Data(": ping\n\ndata: hi\n\n".utf8))
        let events = parseChunks([payload])
        #expect(events == [ServerSentEvent(id: nil, event: "message", data: "hi")])

        let splitBOM = parseChunks([
            Data([0xEF]),
            Data([0xBB]),
            Data([0xBF]) + Data("data: split\n\n".utf8),
        ])
        #expect(splitBOM == [ServerSentEvent(id: nil, event: "message", data: "split")])
    }

    @Test func handlesDataFieldsAndFieldParsing() {
        let stream = """
        data:  two leading spaces
        data:none
        data
        event: custom
        id: 7

        event: ignored

        data: next


        """
        let events = parseChunks([Data(stream.utf8)])
        #expect(events == [
            ServerSentEvent(
                id: "7",
                event: "custom",
                data: " two leading spaces\nnone\n"
            ),
            ServerSentEvent(id: "7", event: "message", data: "next"),
        ])
    }

    @Test func resetsEventNameWithoutDataAndKeepsLastID() {
        let stream = """
        id: 7
        event: one
        data: a

        event: custom

        data: b


        """
        let events = parseChunks([Data(stream.utf8)])
        #expect(events == [
            ServerSentEvent(id: "7", event: "one", data: "a"),
            ServerSentEvent(id: "7", event: "message", data: "b"),
        ])
    }

    @Test func splitsFieldsBeforeCombiningCharacters() {
        let events = parseChunks([Data("data:\u{301}a\n\ndata: \u{301}b\n\n".utf8)])
        #expect(events.map(\.data) == ["\u{301}a", "\u{301}b"])
    }

    @Test func dropsUnfinishedFinalEvent() {
        #expect(parseChunks([Data("data: x".utf8)]).isEmpty)
        #expect(parseChunks([Data("data: x\n".utf8)]).isEmpty)
        #expect(parseChunks([Data("id: 1\nevent: e\ndata: x\n".utf8)]).isEmpty)
    }
}
