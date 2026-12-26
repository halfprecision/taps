import Foundation
import Testing
@testable import TapsCore

struct AnswerContentTests {
    @Test func parsesEveryBlockKind() {
        let text = """
        # Title

        First line
        second line

        - one
        * two
        • three

        1. first
        2. second

        ```swift
        let x = 1
        print(x)
        ```
        ## Heading two
        """
        let blocks = AnswerContent.blocks(from: text)
        #expect(blocks == [
            .heading("Title"),
            .paragraph("First line\nsecond line"),
            .bullets(["one", "two", "three"]),
            .numbered([
                NumberedItem(number: 1, text: "first"),
                NumberedItem(number: 2, text: "second"),
            ]),
            .code("let x = 1\nprint(x)"),
            .heading("Heading two"),
        ])
    }

    @Test func unclosedFenceRunsToTheEndAndLanguageIsDropped() {
        let blocks = AnswerContent.blocks(from: "# H\n\n```json\n{\"a\":1}\n# still code")
        #expect(blocks == [
            .heading("H"),
            .code("{\"a\":1}\n# still code"),
        ])
    }

    @Test func headingsAndParagraphsFollowTheLineRules() {
        let blocks = AnswerContent.blocks(from: "####### seven\n#no space\nplain\n\nnext")
        #expect(blocks == [
            .paragraph("####### seven\n#no space\nplain"),
            .paragraph("next"),
        ])
    }

    @Test func inlineMarkdownKeepsOnlySafeLinks() {
        let plain = AnswerContent.inline("Plain text, no links.")
        #expect(String(plain.characters) == "Plain text, no links.")
        #expect(plain.runs.allSatisfy { $0.link == nil })

        let safe = AnswerContent.inline("[site](https://example.test/path)")
        #expect(String(safe.characters) == "site")
        let safeLinks = safe.runs.compactMap { $0.link }
        #expect(safeLinks.contains { $0.scheme == "https" })

        let mail = AnswerContent.inline("[mail](mailto:someone@example.test)")
        #expect(String(mail.characters) == "mail")
        #expect(mail.runs.compactMap { $0.link }.contains { $0.scheme == "mailto" })

        let unsafe = AnswerContent.inline("[tap](javascript:void)")
        #expect(String(unsafe.characters) == "tap")
        #expect(unsafe.runs.allSatisfy { $0.link == nil })

        let relative = AnswerContent.inline("[here](/somewhere)")
        #expect(relative.runs.allSatisfy { $0.link == nil })
    }
}
