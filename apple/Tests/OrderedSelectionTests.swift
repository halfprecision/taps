import Testing
@testable import TapsCore

struct OrderedSelectionTests {
    @Test func toggleAddsAndRemovesInOrder() {
        var selection = OrderedSelection(limit: 10)
        let result1 = selection.toggle(id: "a")
        #expect(result1)
        let result2 = selection.toggle(id: "b")
        #expect(result2)
        let result3 = selection.toggle(id: "c")
        #expect(result3)
        #expect(selection.ids == ["a", "b", "c"])
        #expect(selection.number(of: "a") == 1)
        #expect(selection.number(of: "b") == 2)
        #expect(selection.number(of: "c") == 3)
        #expect(selection.number(of: "missing") == nil)

        let result4 = selection.toggle(id: "b")
        #expect(!result4)
        #expect(selection.ids == ["a", "c"])
        #expect(selection.number(of: "c") == 2)
    }

    @Test func limitStopsFurtherSelections() {
        var selection = OrderedSelection(limit: 2)
        let result1 = selection.toggle(id: "a")
        #expect(result1)
        let result2 = selection.toggle(id: "b")
        #expect(result2)
        let result3 = selection.toggle(id: "c")
        #expect(!result3)
        #expect(selection.ids == ["a", "b"])

        let result4 = selection.toggle(id: "a")
        #expect(!result4)
        let result5 = selection.toggle(id: "c")
        #expect(result5)
        #expect(selection.ids == ["b", "c"])
    }

    @Test func zeroLimitSelectsNothing() {
        var selection = OrderedSelection(limit: 0)
        let result1 = selection.toggle(id: "a")
        #expect(!result1)
        #expect(selection.ids.isEmpty)
    }
}
