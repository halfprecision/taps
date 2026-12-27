import Foundation
import Testing
@testable import TapsCore

struct ExportFilenameTests {
    @Test func sanitizesStandardTitle() {
        #expect(
            ExportFilename.sanitized(title: "  Hello, World!  ", extension: "md")
                == "hello-world.md"
        )
        #expect(
            ExportFilename.sanitized(title: "My_Report (Final) v2", extension: "PDF")
                == "my-report-final-v2.pdf"
        )
        #expect(
            ExportFilename.sanitized(title: "a\u{0000}b\nc", extension: "md")
                == "a-b-c.md"
        )
    }

    @Test func foldsDiacriticsAndWidth() {
        #expect(
            ExportFilename.sanitized(title: "Café Résumé", extension: "md")
                == "cafe-resume.md"
        )
        #expect(
            ExportFilename.sanitized(title: "Ｆｕｌｌ Ｗｉｄｔｈ", extension: "md")
                == "full-width.md"
        )
    }

    @Test func removesTraversalAndSeparators() {
        let traversal = ExportFilename.sanitized(title: "../../etc/passwd", extension: "md")
        #expect(traversal == "etc-passwd.md")
        #expect(!traversal.contains("/"))
        #expect(!traversal.contains("\\"))
        #expect(!traversal.contains(".."))

        let separators = ExportFilename.sanitized(title: "foo/bar\\baz", extension: "md")
        #expect(separators == "foo-bar-baz.md")
        #expect(!separators.contains("/"))
        #expect(!separators.contains("\\"))
    }

    @Test func fallsBackForEmptyAndSymbolOnlyTitles() {
        #expect(ExportFilename.sanitized(title: "", extension: "md") == "untitled.md")
        #expect(ExportFilename.sanitized(title: "   \n\t ", extension: "md") == "untitled.md")
        #expect(ExportFilename.sanitized(title: "😀🎉", extension: "md") == "untitled.md")
        #expect(
            ExportFilename.sanitized(
                title: "!!! @@@ ###",
                extension: "md",
                fallback: "My Chat"
            ) == "my-chat.md"
        )
        #expect(
            ExportFilename.sanitized(title: "😀", extension: "md", fallback: "///")
                == "untitled.md"
        )
    }

    @Test func truncatesWithoutTrailingHyphen() {
        #expect(
            ExportFilename.sanitized(title: "abcd efgh", extension: "md", maxSlugLength: 5)
                == "abcd.md"
        )
        #expect(
            ExportFilename.sanitized(title: "abcde fghij", extension: "md", maxSlugLength: 5)
                == "abcde.md"
        )
        #expect(
            ExportFilename.sanitized(title: "Anything", extension: "md", maxSlugLength: 0)
                == "a.md"
        )
    }

    @Test func normalizesExtension() {
        #expect(ExportFilename.sanitized(title: "Report", extension: ".MD") == "report.md")
        #expect(ExportFilename.sanitized(title: "Report", extension: "  ..PDF ") == "report.pdf")
        #expect(ExportFilename.sanitized(title: "Report", extension: "") == "report")
        #expect(ExportFilename.sanitized(title: "Report", extension: "...") == "report")
        #expect(ExportFilename.sanitized(title: "Report", extension: "tar.gz") == "report.targz")
    }
}
