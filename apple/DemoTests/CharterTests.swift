import Foundation
import Testing

#if !os(iOS)
@Suite("Charter scan")
struct CharterTests {
    struct Rule {
        let name: String
        let pattern: String
        let allowedPaths: Set<String>
    }

    struct Violation {
        let path: String
        let line: Int
        let rule: String
    }

    @Test func sourceTreeFollowsCharter() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let testsDir = testFile.deletingLastPathComponent()
        let appleDir = testsDir.deletingLastPathComponent()
        let fileManager = FileManager.default
        var violations: [Violation] = []
        let roots = ["Interface", "Demo"]
        var files: [(relative: String, url: URL)] = []
        var countsByRoot: [String: Int] = [:]
        for root in roots {
            let rootURL = appleDir.appendingPathComponent(root, isDirectory: true)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
                Issue.record("Missing source tree: \(root)")
                continue
            }
            guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: nil) else {
                Issue.record("Could not enumerate source tree: \(root)")
                continue
            }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let relative = url.path.replacingOccurrences(of: appleDir.path + "/", with: "")
                files.append((relative, url))
                countsByRoot[root, default: 0] += 1
            }
        }
        for root in roots {
            #expect((countsByRoot[root] ?? 0) > 0)
        }
        guard !files.isEmpty else {
            Issue.record("No Swift source files found.")
            return
        }
        files.sort { $0.relative < $1.relative }

        let rules: [Rule] = [
            Rule(
                name: "S1",
                pattern: #"Color\(\.sRGB|Color\(red:|0x[0-9A-Fa-f]{6}|\.(white|black|gray|blue|red|green|orange|purple)\b"#,
                allowedPaths: ["Interface/Foundation/InterfaceStyle.swift"]
            ),
            Rule(
                name: "S3",
                pattern: #"\.system\(size:|Font\.custom|\.tracking\(|\.kerning\(|minimumScaleFactor"#,
                allowedPaths: [
                    "Interface/Foundation/TypeStyle.swift",
                    "Interface/Controls/Icon.swift",
                ]
            ),
            Rule(
                name: "S4",
                pattern: #"cornerRadius:\s*[0-9]|cornerRadii"#,
                allowedPaths: ["Interface/Foundation/GeometryTokens.swift"]
            ),
            Rule(
                name: "S5",
                pattern: #"LinearGradient|RadialGradient|AngularGradient|MeshGradient"#,
                allowedPaths: [
                    "Interface/Controls/EdgeFade.swift",
                    "Interface/Flick/FlickView.swift",
                ]
            ),
            Rule(
                name: "S6",
                pattern: #"glassEffect|Material|\.blur\(|\.shadow\("#,
                allowedPaths: []
            ),
            Rule(
                name: "S7",
                pattern: #""sparkle|"wand|"brain"#,
                allowedPaths: []
            ),
            Rule(
                name: "S8",
                pattern: #"\.spring\(|\.easeInOut|\.linear\(|\.bouncy|\.snappy"#,
                allowedPaths: [
                    "Interface/Foundation/InteractionMotion.swift",
                    "Interface/Controls/WorkRing.swift",
                ]
            ),
            Rule(
                name: "S9",
                pattern: #"preferredColorScheme"#,
                allowedPaths: ["Demo/Entry/TapsDemoApp.swift"]
            ),
        ]

        let forbiddenWords = [
            "supercharge",
            "unlock",
            "seamless",
            "smart",
            "magic",
            "powerful",
            "AI-powered",
            "insights",
            "oops",
            "successfully",
        ]
        let wordRegexes: [(String, NSRegularExpression)] = forbiddenWords.compactMap { word -> (String, NSRegularExpression)? in
            let escaped = NSRegularExpression.escapedPattern(for: word)
            guard let regex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]) else {
                return nil
            }
            return (word, regex)
        }
        let stringLiteral = try NSRegularExpression(pattern: #""([^"\\]|\\.)*""#)
        let emojiScalars: Set<UInt32> = [0xFE0F, 0x200D]

        for file in files {
            let data: Data
            do {
                data = try Data(contentsOf: file.url)
            } catch {
                Issue.record("Unreadable file: \(file.relative)")
                continue
            }
            guard let content = String(data: data, encoding: .utf8) else {
                Issue.record("Unreadable file: \(file.relative)")
                continue
            }
            let fullRange = NSRange(content.startIndex..., in: content)
            for rule in rules {
                guard !rule.allowedPaths.contains(file.relative),
                      let regex = try? NSRegularExpression(pattern: rule.pattern) else {
                    continue
                }
                for match in regex.matches(in: content, range: fullRange) {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append(Violation(path: file.relative, line: line, rule: rule.name))
                }
            }
            for (_, regex) in wordRegexes {
                for match in regex.matches(in: content, range: fullRange) {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append(Violation(path: file.relative, line: line, rule: "R28"))
                }
            }
            for match in stringLiteral.matches(in: content, range: fullRange) {
                guard let range = Range(match.range, in: content) else {
                    continue
                }
                let literal = String(content[range])
                if containsEmoji(literal, extra: emojiScalars) {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append(Violation(path: file.relative, line: line, rule: "S7-emoji"))
                }
                if literal.contains("!") {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append(Violation(path: file.relative, line: line, rule: "R28-exclamation"))
                }
            }
        }
        for violation in violations {
            Issue.record("\(violation.path):\(violation.line) \(violation.rule)")
        }
        #expect(violations.isEmpty)
    }

    private func lineNumber(in content: String, at location: Int) -> Int {
        guard let index = content.utf16.index(
            content.utf16.startIndex,
            offsetBy: location,
            limitedBy: content.utf16.endIndex
        ) else {
            return 1
        }
        let prefix = content[..<index]
        return prefix.reduce(1) { count, character in
            character == "\n" ? count + 1 : count
        }
    }

    private func containsEmoji(_ text: String, extra: Set<UInt32>) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if extra.contains(value) {
                return true
            }
            if (0x1F000...0x1FAFF).contains(value) {
                return true
            }
            if (0x2600...0x27BF).contains(value) {
                return true
            }
            if (0x1F1E6...0x1F1FF).contains(value) {
                return true
            }
        }
        return false
    }
}
#endif
