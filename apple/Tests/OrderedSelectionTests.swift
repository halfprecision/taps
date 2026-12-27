import Testing
@testable import TapsCore

struct OrderedSelectionTests {
    @Test func toggleAddsAndRemovesInOrder() {
        var selection = OrderedSelection(limit: 10)
        #expect(selection.toggle(id: "a"))
        #expect(selection.toggle(id: "b"))
        #expect(selection.toggle(id: "c"))
        #expect(selection.ids == ["a", "b", "c"])
        #expect(selection.number(of: "a") == 1)
        #expect(selection.number(of: "b") == 2)
        #expect(selection.number(of: "c") == 3)
        #expect(selection.number(of: "missing") == nil)

        #expect(!selection.toggle(id: "b"))
        #expect(selection.ids == ["a", "c"])
        #expect(selection.number(of: "c") == 2)
    }

    @Test func limitStopsFurtherSelections() {
        var selection = OrderedSelection(limit: 2)
        #expect(selection.toggle(id: "a"))
        #expect(selection.toggle(id: "b"))
        #expect(!selection.toggle(id: "c"))
        #expect(selection.ids == ["a", "b"])

        #expect(!selection.toggle(id: "a"))
        #expect(selection.toggle(id: "c"))
        #expect(selection.ids == ["b", "c"])
    }

    @Test func zeroLimitSelectsNothing() {
        var selection = OrderedSelection(limit: 0)
        #expect(!selection.toggle(id: "a"))
        #expect(selection.ids.isEmpty)
    }
}
