import Foundation
import Testing
@testable import TapsCore

struct MarkdownMarksTests {
    @Test func headingMarkAndContentAreSeparate() {
        let h1 = MarkdownMarks.spans(in: "# Title")
        #expect(h1 == [
            MarkdownSpan(range: NSRange(location: 0, length: 2), kind: .mark),
            MarkdownSpan(range: NSRange(location: 2, length: 5), kind: .heading(1)),
        ])
        let h3 = MarkdownMarks.spans(in: "### Deep")
        #expect(h3 == [
            MarkdownSpan(range: NSRange(location: 0, length: 4), kind: .mark),
            MarkdownSpan(range: NSRange(location: 4, length: 4), kind: .heading(3)),
        ])
        #expect(MarkdownMarks.spans(in: "####### Too many").isEmpty)
    }

    @Test func inlineMarksAndStyles() {
        let spans = MarkdownMarks.spans(in: "plain **bold** _it_ `code`")
        #expect(spans == [
            MarkdownSpan(range: NSRange(location: 6, length: 2), kind: .mark),
            MarkdownSpan(range: NSRange(location: 8, length: 4), kind: .bold),
            MarkdownSpan(range: NSRange(location: 12, length: 2), kind: .mark),
            MarkdownSpan(range: NSRange(location: 15, length: 1), kind: .mark),
            MarkdownSpan(range: NSRange(location: 16, length: 2), kind: .italic),
            MarkdownSpan(range: NSRange(location: 18, length: 1), kind: .mark),
            MarkdownSpan(range: NSRange(location: 20, length: 1), kind: .mark),
            MarkdownSpan(range: NSRange(location: 21, length: 4), kind: .code),
            MarkdownSpan(range: NSRange(location: 25, length: 1), kind: .mark),
        ])
    }

    @Test func inlineParsingHandlesUTF16Offsets() {
        let spans = MarkdownMarks.spans(in: "😀 **hi**")
        #expect(spans == [
            MarkdownSpan(range: NSRange(location: 3, length: 2), kind: .mark),
            MarkdownSpan(range: NSRange(location: 5, length: 2), kind: .bold),
            MarkdownSpan(range: NSRange(location: 7, length: 2), kind: .mark),
        ])
    }

    @Test func fencesStopInlineParsingInside() {
        let spans = MarkdownMarks.spans(in: "```swift\nlet x = **y**\n```")
        #expect(spans == [
            MarkdownSpan(range: NSRange(location: 0, length: 8), kind: .mark),
            MarkdownSpan(range: NSRange(location: 9, length: 13), kind: .codeBlock),
            MarkdownSpan(range: NSRange(location: 23, length: 3), kind: .mark),
        ])
        let unclosed = MarkdownMarks.spans(in: "```\nabc")
        #expect(unclosed == [
            MarkdownSpan(range: NSRange(location: 0, length: 3), kind: .mark),
            MarkdownSpan(range: NSRange(location: 4, length: 3), kind: .codeBlock),
        ])
    }

    @Test func listsChecklistsAndQuotesHaveMarks() {
        #expect(MarkdownMarks.spans(in: "- item") == [
            MarkdownSpan(range: NSRange(location: 0, length: 2), kind: .mark),
        ])
        #expect(MarkdownMarks.spans(in: "* [x] done") == [
            MarkdownSpan(range: NSRange(location: 0, length: 6), kind: .mark),
        ])
        #expect(MarkdownMarks.spans(in: "1. first") == [
            MarkdownSpan(range: NSRange(location: 0, length: 3), kind: .mark),
        ])
        #expect(MarkdownMarks.spans(in: "> note") == [
            MarkdownSpan(range: NSRange(location: 0, length: 2), kind: .mark),
            MarkdownSpan(range: NSRange(location: 2, length: 4), kind: .quote),
        ])
    }

    @Test func linksMarkTextUrlAndBrackets() {
        let spans = MarkdownMarks.spans(in: "See [Taps](https://example.com) now")
        #expect(spans == [
            MarkdownSpan(range: NSRange(location: 4, length: 1), kind: .mark),
            MarkdownSpan(range: NSRange(location: 5, length: 4), kind: .link),
            MarkdownSpan(range: NSRange(location: 9, length: 22), kind: .mark),
        ])
    }

    @Test func plainStarsAndUnderscoresAreNotMarks() {
        #expect(MarkdownMarks.spans(in: "file_name_here").isEmpty)
        #expect(MarkdownMarks.spans(in: "2 * 3 * 4").isEmpty)
        #expect(MarkdownMarks.spans(in: "  - nested") == [
            MarkdownSpan(range: NSRange(location: 0, length: 4), kind: .mark),
        ])
    }

    @Test func listOnAnEmptyLinePutsTheCaretAfterTheMark() {
        let bullet = MarkdownEdit.bulletList(text: "", selection: NSRange(location: 0, length: 0))
        #expect(bullet.text == "- ")
        #expect(bullet.selection == NSRange(location: 2, length: 0))
        let check = MarkdownEdit.checklist(text: "a\n", selection: NSRange(location: 2, length: 0))
        #expect(check.text == "a\n- [ ] ")
        #expect(check.selection == NSRange(location: 8, length: 0))
    }

    @Test func unfinishedMarksDoNotCrashAndStayInBounds() {
        let text = "**open *and `tick [unfinished"
        let spans = MarkdownMarks.spans(in: text)
        let length = (text as NSString).length
        for span in spans {
            #expect(span.range.location >= 0)
            #expect(span.range.length > 0)
            #expect(span.range.location + span.range.length <= length)
        }
        #expect(MarkdownMarks.spans(in: "").isEmpty)
    }

    @Test func headingEditCyclesNoneDoubleTripleNone() {
        let first = MarkdownEdit.heading(text: "Hello", selection: NSRange(location: 5, length: 0))
        #expect(first.text == "## Hello")
        #expect(first.replacement == "## ")
        #expect(first.replacedRange == NSRange(location: 0, length: 0))
        #expect(first.selection == NSRange(location: 8, length: 0))

        let second = MarkdownEdit.heading(
            text: first.text,
            selection: first.selection
        )
        #expect(second.text == "### Hello")
        #expect(second.replacement == "### ")
        #expect(second.replacedRange == NSRange(location: 0, length: 3))
        #expect(second.selection == NSRange(location: 9, length: 0))

        let third = MarkdownEdit.heading(
            text: second.text,
            selection: second.selection
        )
        #expect(third.text == "Hello")
        #expect(third.replacement == "")
        #expect(third.replacedRange == NSRange(location: 0, length: 4))
        #expect(third.selection == NSRange(location: 5, length: 0))
    }

    @Test func boldWrapsAndUnwraps() {
        let wrap = MarkdownEdit.bold(
            text: "hello world",
            selection: NSRange(location: 6, length: 5)
        )
        #expect(wrap.text == "hello **world**")
        #expect(wrap.replacedRange == NSRange(location: 6, length: 5))
        #expect(wrap.replacement == "**world**")
        #expect(wrap.selection == NSRange(location: 8, length: 5))

        let unwrap = MarkdownEdit.bold(
            text: wrap.text,
            selection: wrap.selection
        )
        #expect(unwrap.text == "hello world")
        #expect(unwrap.replacedRange == NSRange(location: 6, length: 9))
        #expect(unwrap.replacement == "world")
        #expect(unwrap.selection == NSRange(location: 6, length: 5))

        let inside = MarkdownEdit.bold(
            text: "**bold**",
            selection: NSRange(location: 0, length: 8)
        )
        #expect(inside.text == "bold")
        #expect(inside.selection == NSRange(location: 0, length: 4))

        let empty = MarkdownEdit.bold(
            text: "hi",
            selection: NSRange(location: 1, length: 0)
        )
        #expect(empty.text == "h****i")
        #expect(empty.selection == NSRange(location: 3, length: 0))
    }

    @Test func bulletListTogglesSelectedLines() {
        let add = MarkdownEdit.bulletList(
            text: "one\ntwo",
            selection: NSRange(location: 0, length: 7)
        )
        #expect(add.text == "- one\n- two")
        #expect(add.replacedRange == NSRange(location: 0, length: 7))
        #expect(add.replacement == "- one\n- two")
        #expect(add.selection == NSRange(location: 0, length: 11))

        let remove = MarkdownEdit.bulletList(
            text: add.text,
            selection: NSRange(location: 0, length: 11)
        )
        #expect(remove.text == "one\ntwo")
        #expect(remove.replacement == "one\ntwo")
        #expect(remove.selection == NSRange(location: 0, length: 7))

        let single = MarkdownEdit.bulletList(
            text: "one",
            selection: NSRange(location: 2, length: 0)
        )
        #expect(single.text == "- one")
        #expect(single.selection == NSRange(location: 4, length: 0))

        let mixed = MarkdownEdit.bulletList(
            text: "- one\ntwo",
            selection: NSRange(location: 0, length: 9)
        )
        #expect(mixed.text == "- one\n- two")
    }

    @Test func checklistTogglesAndConvertsBullets() {
        let add = MarkdownEdit.checklist(
            text: "one\ntwo",
            selection: NSRange(location: 0, length: 7)
        )
        #expect(add.text == "- [ ] one\n- [ ] two")
        #expect(add.replacement == "- [ ] one\n- [ ] two")

        let remove = MarkdownEdit.checklist(
            text: add.text,
            selection: NSRange(location: 0, length: (add.text as NSString).length)
        )
        #expect(remove.text == "one\ntwo")

        let fromBullet = MarkdownEdit.checklist(
            text: "- one",
            selection: NSRange(location: 3, length: 0)
        )
        #expect(fromBullet.text == "- [ ] one")
        #expect(fromBullet.selection == NSRange(location: 7, length: 0))
    }

    @Test func linkWrapsSelectionAndSelectsURL() {
        let selected = MarkdownEdit.link(
            text: "hello",
            selection: NSRange(location: 0, length: 5)
        )
        #expect(selected.text == "[hello](url)")
        #expect(selected.replacedRange == NSRange(location: 0, length: 5))
        #expect(selected.replacement == "[hello](url)")
        #expect(selected.selection == NSRange(location: 8, length: 3))
        #expect(
            (selected.text as NSString).substring(with: selected.selection) == "url"
        )

        let empty = MarkdownEdit.link(
            text: "hi",
            selection: NSRange(location: 1, length: 0)
        )
        #expect(empty.text == "h[text](url)i")
        #expect(empty.selection == NSRange(location: 8, length: 3))
        #expect((empty.text as NSString).substring(with: empty.selection) == "url")
    }
}
