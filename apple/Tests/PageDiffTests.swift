import Foundation
import Testing
@testable import TapsCore

struct PageDiffTests {
    @Test func identicalTextIsOneSameChunk() {
        let chunks = PageDiff.chunks(from: "one\ntwo\nthree", to: "one\ntwo\nthree")
        #expect(chunks == [
            PageDiff.Chunk(id: 0, kind: .same, text: "one\ntwo\nthree"),
        ])
        #expect(PageDiff.chunks(from: "", to: "").isEmpty)
    }

    @Test func oneChangeHasReturnsThenGoes() {
        let chunks = PageDiff.chunks(
            from: "a\nnew\nc",
            to: "a\nold\nc"
        )
        #expect(chunks.map(\.kind) == [.same, .returns, .goes, .same])
        #expect(chunks.map(\.text) == ["a", "old", "new", "c"])
        #expect(chunks.map(\.id) == [0, 1, 2, 3])
    }

    @Test func insertionAndDeletionOnlyProduceOneKind() {
        let added = PageDiff.chunks(from: "a\nb", to: "a")
        #expect(added.map(\.kind) == [.same, .goes])
        #expect(added.map(\.text) == ["a", "b"])

        let removed = PageDiff.chunks(from: "a", to: "a\nb")
        #expect(removed.map(\.kind) == [.same, .returns])
        #expect(removed.map(\.text) == ["a", "b"])
    }

    @Test func multipleChangesKeepOrderAndTrimCommonEnds() {
        let chunks = PageDiff.chunks(
            from: "head\none\nsame\ntwo\ntail",
            to: "head\nuno\nsame\ndos\ntail"
        )
        #expect(chunks.map(\.kind) == [.same, .returns, .goes, .same, .returns, .goes, .same])
        #expect(chunks.map(\.text) == ["head", "uno", "one", "same", "dos", "two", "tail"])
    }

    @Test func hugeMiddleIsReplacedAsAWhole() {
        // The shared line in the middle must not split the change once it is over the limit.
        let oldLines = (0..<1500).map { "old \($0)" } + ["same"] + (1500..<3001).map { "old \($0)" }
        let newLines = (0..<1500).map { "new \($0)" } + ["same"] + (1500..<3001).map { "new \($0)" }
        let current = (["start"] + newLines + ["end"]).joined(separator: "\n")
        let old = (["start"] + oldLines + ["end"]).joined(separator: "\n")
        let chunks = PageDiff.chunks(from: current, to: old)
        #expect(chunks.count == 4)
        #expect(chunks[0] == PageDiff.Chunk(id: 0, kind: .same, text: "start"))
        #expect(chunks[1].kind == .returns)
        #expect(chunks[1].text.components(separatedBy: "\n").count == 3002)
        #expect(chunks[1].text.hasPrefix("old 0\nold 1\n"))
        #expect(chunks[1].text.contains("\nsame\n"))
        #expect(chunks[2].kind == .goes)
        #expect(chunks[2].text.components(separatedBy: "\n").count == 3002)
        #expect(chunks[2].text.hasPrefix("new 0\nnew 1\n"))
        #expect(chunks[2].text.contains("\nsame\n"))
        #expect(chunks[3] == PageDiff.Chunk(id: 3, kind: .same, text: "end"))
    }
}
