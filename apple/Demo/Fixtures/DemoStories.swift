import Foundation
import TapsCore

enum DemoScenario: String, CaseIterable, Identifiable, Equatable, Sendable {
    case standard
    case empty
    case slow
    case offline
    case conflict
    case expired
    case unknownResult = "unknown-result"
    case memoryLocked = "memory-locked"
    case longText = "long-text"

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .standard:
            return "Standard"
        case .empty:
            return "Empty"
        case .slow:
            return "Slow"
        case .offline:
            return "Offline"
        case .conflict:
            return "Conflict"
        case .expired:
            return "Expired"
        case .unknownResult:
            return "Unknown result"
        case .memoryLocked:
            return "Memory locked"
        case .longText:
            return "Long text"
        }
    }

    var summary: String {
        switch self {
        case .standard:
            return "The sample workspace with the full trip."
        case .empty:
            return "No chats, tasks, pages, memories or routines."
        case .slow:
            return "A delayed first token and a delayed first load."
        case .offline:
            return "Cached content with no connection until it returns."
        case .conflict:
            return "A page edit and a decision that change elsewhere."
        case .expired:
            return "A question that expires after it opens."
        case .unknownResult:
            return "An approved action whose result is unknown."
        case .memoryLocked:
            return "Memory stays locked until sample access is used."
        case .longText:
            return "Long titles, right-to-left text and many memories."
        }
    }
}

enum DemoPromptMatch: Equatable, Sendable {
    case backup
    case compareStorage
    case chooseRetention
    case reviewReport
    case fallback
}

enum DemoEventSource: Equatable, Sendable {
    case script
    case scenario
    case fixture
}

struct DemoLinkedTaskPlan: Equatable, Sendable {
    let title: String
    let prompt: String
    let progress: String
    let result: String
    let createDelay: TimeInterval
    let startDelay: TimeInterval
    let progressDelay: TimeInterval
    let completeDelay: TimeInterval
}

enum DemoQuestionKind: Equatable, Sendable {
    case action
    case choice
}

struct DemoQuestionPlan: Equatable, Sendable {
    let kind: DemoQuestionKind
    let title: String
    let detail: String
    let facts: [ApprovalFact]
    let fullFacts: [ApprovalFact]
    let factsCut: Bool
    let actionLabel: String
    let risk: ApprovalRisk
    let options: [ApprovalOption]
    let recommendedOptionId: String?
    let connectorId: String?
    let connectorName: String?
    let toolName: String?
    let delay: TimeInterval
    let expiryInterval: TimeInterval
}

enum DemoEventKind: Equatable, Sendable {
    case stepText(String)
    case token(String)
    case finish
    case linkedTask(DemoLinkedTaskPlan)
    case question(DemoQuestionPlan)
}

struct DemoTimedEvent: Equatable, Sendable {
    let at: TimeInterval
    let source: DemoEventSource
    let kind: DemoEventKind
}

struct DemoScript: Equatable, Sendable {
    let match: DemoPromptMatch
    let events: [DemoTimedEvent]
}

enum DemoStories {
    static let fallbackText = "Here is a sample answer for this request. Nothing leaves this device."
    static let backupText = "All four volumes finished at 02:14. The photo volume grew by 38 GB."
    static let compareText = "I'm comparing the storage boxes now. The task keeps going if you leave this chat."
    static let retentionText = "The retention choice is waiting in a question for you."
    static let reportText = "The storage report is ready for you to review."
    static let compareResult = "Three boxes checked.\nTwo have space for the next backup. The photo volume needs 38 GB more."
    static let retentionRecommendedID = "o-balanced"

    static let chooseRetentionPrompt = "choose retention"
    static let reviewReportPrompt = "review report"

    static func match(_ prompt: String) -> DemoPromptMatch {
        let needle = folded(prompt)
        if needle.contains("compare") && needle.contains("storage") {
            return .compareStorage
        }
        if needle.contains("review") && needle.contains("report") {
            return .reviewReport
        }
        if needle.contains("retention") {
            return .chooseRetention
        }
        if needle.contains("backup") {
            return .backup
        }
        return .fallback
    }

    static func script(
        for prompt: String,
        scenario: DemoScenario
    ) -> DemoScript {
        let matched = match(prompt)
        switch matched {
        case .compareStorage:
            return compareScript(prompt: prompt, scenario: scenario)
        case .reviewReport:
            return textScript(
                match: matched,
                text: reportText,
                step: nil,
                stepDelay: 0,
                firstToken: firstTokenDelay(scenario, default: 0.075),
                scenario: scenario,
                question: reportQuestion(
                    prompt: prompt,
                    delay: 0.2,
                    scenario: scenario
                )
            )
        case .chooseRetention:
            return textScript(
                match: matched,
                text: retentionText,
                step: nil,
                stepDelay: 0,
                firstToken: firstTokenDelay(scenario, default: 0.075),
                scenario: scenario,
                question: retentionQuestion(
                    prompt: prompt,
                    delay: 0.2,
                    scenario: scenario
                )
            )
        case .backup:
            let slow = scenario == .slow
            return textScript(
                match: matched,
                text: backupText,
                step: slow ? nil : "Reading the backup log",
                stepDelay: 1.4,
                firstToken: slow ? 8.0 : 3.0,
                scenario: scenario,
                question: nil
            )
        case .fallback:
            return textScript(
                match: matched,
                text: fallbackText,
                step: nil,
                stepDelay: 0,
                firstToken: firstTokenDelay(scenario, default: 0.075),
                scenario: scenario,
                question: nil
            )
        }
    }

    private static func firstTokenDelay(
        _ scenario: DemoScenario,
        default value: TimeInterval
    ) -> TimeInterval {
        scenario == .slow ? 8.0 : value
    }

    private static func compareScript(
        prompt: String,
        scenario: DemoScenario
    ) -> DemoScript {
        let task = DemoLinkedTaskPlan(
            title: scenario == .longText
                ? "Speicherplatz für die nächste Sicherung vergleichen"
                : "Compare three storage boxes",
            prompt: prompt,
            progress: "Checking available capacity",
            result: compareResult,
            createDelay: 0.2,
            startDelay: 0.5,
            progressDelay: 1.5,
            completeDelay: 4.0
        )
        let first = firstTokenDelay(scenario, default: 0.3)
        var events = tokenEvents(
            text: compareText,
            first: first,
            interval: 0.075,
            source: .script
        )
        events.append(
            DemoTimedEvent(
                at: task.createDelay,
                source: .script,
                kind: .linkedTask(task)
            )
        )
        let finishAt = max((events.map(\.at).max() ?? first) + 0.075, 0.8)
        events.append(DemoTimedEvent(at: finishAt, source: .script, kind: .finish))
        return DemoScript(match: .compareStorage, events: sorted(events))
    }

    private static func textScript(
        match: DemoPromptMatch,
        text: String,
        step: String?,
        stepDelay: TimeInterval,
        firstToken: TimeInterval,
        scenario: DemoScenario,
        question: DemoQuestionPlan?
    ) -> DemoScript {
        var events: [DemoTimedEvent] = []
        if let step {
            events.append(
                DemoTimedEvent(
                    at: stepDelay,
                    source: .scenario,
                    kind: .stepText(step)
                )
            )
        }
        events.append(contentsOf: tokenEvents(
            text: text,
            first: firstToken,
            interval: 0.075,
            source: .script
        ))
        if let question {
            events.append(
                DemoTimedEvent(
                    at: question.delay,
                    source: .script,
                    kind: .question(question)
                )
            )
        }
        let finishAt = (events.map(\.at).max() ?? firstToken) + 0.075
        events.append(DemoTimedEvent(at: finishAt, source: .script, kind: .finish))
        return DemoScript(match: match, events: sorted(events))
    }

    private static func tokenEvents(
        text: String,
        first: TimeInterval,
        interval: TimeInterval,
        source: DemoEventSource
    ) -> [DemoTimedEvent] {
        var events: [DemoTimedEvent] = []
        var time = first
        for chunk in chunks(of: text) {
            events.append(
                DemoTimedEvent(at: time, source: source, kind: .token(chunk))
            )
            time += interval
        }
        return events
    }

    static func chunks(of text: String) -> [String] {
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        var result: [String] = []
        var index = 0
        let groupSize = 2
        while index < words.count {
            var piece = ""
            var taken = 0
            while taken < groupSize && index < words.count {
                let word = String(words[index])
                if taken > 0 {
                    piece += " "
                }
                piece += word
                index += 1
                taken += 1
            }
            if index < words.count {
                piece += " "
            }
            if !piece.isEmpty {
                result.append(piece)
            }
        }
        return result
    }

    private static func sorted(_ events: [DemoTimedEvent]) -> [DemoTimedEvent] {
        events.enumerated().sorted { lhs, rhs in
            if lhs.element.at != rhs.element.at {
                return lhs.element.at < rhs.element.at
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func retentionQuestion(
        prompt: String,
        delay: TimeInterval,
        scenario: DemoScenario
    ) -> DemoQuestionPlan {
        var options = [
            ApprovalOption(
                id: "o-week",
                label: "Keep 7 days",
                detail: "Older copies are removed each week."
            ),
            ApprovalOption(
                id: retentionRecommendedID,
                label: "Keep 14 days",
                detail: "Matches the current backup rule."
            ),
            ApprovalOption(
                id: "o-month",
                label: "Keep 30 days",
                detail: "Keeps more history for a month."
            ),
        ]
        if scenario == .longText {
            options = [
                ApprovalOption(
                    id: "o-two",
                    label: "Keep 2 days",
                    detail: "Removes older copies after two days."
                ),
                ApprovalOption(
                    id: "o-week",
                    label: "Keep 7 days",
                    detail: "Older copies are removed each week."
                ),
                ApprovalOption(
                    id: retentionRecommendedID,
                    label: "Keep 14 days",
                    detail: "Matches the current backup rule."
                ),
                ApprovalOption(
                    id: "o-month",
                    label: "Keep 30 days",
                    detail: "Keeps more history for a month."
                ),
                ApprovalOption(
                    id: "o-quarter",
                    label: "Keep 90 days",
                    detail: "Keeps a quarter of daily copies."
                ),
                ApprovalOption(
                    id: "o-year",
                    label: "Keep 1 year",
                    detail: "Keeps a year of weekly copies."
                ),
            ]
        }
        let detail = scenario == .longText
            ? "Wähle eine Aufbewahrungsfrist für die täglichen Sicherungen. Ältere Kopien werden danach entfernt."
            : "Choose how long daily copies are kept."
        return DemoQuestionPlan(
            kind: .choice,
            title: scenario == .longText
                ? "Aufbewahrungsfrist für die Sicherungen wählen"
                : "Which retention should I keep?",
            detail: detail,
            facts: [
                ApprovalFact(
                    label: "Prompt",
                    value: prompt
                ),
            ],
            fullFacts: [
                ApprovalFact(label: "Prompt", value: prompt),
            ],
            factsCut: false,
            actionLabel: "Choose",
            risk: .normal,
            options: options,
            recommendedOptionId: retentionRecommendedID,
            connectorId: nil,
            connectorName: nil,
            toolName: nil,
            delay: delay,
            expiryInterval: 24 * 60 * 60
        )
    }

    private static func reportQuestion(
        prompt: String,
        delay: TimeInterval,
        scenario: DemoScenario
    ) -> DemoQuestionPlan {
        let long = scenario == .longText
        let recipient = "ops@example.invalid"
        let subject = long
            ? "Wöchentlicher Speicherbericht für die Sicherungen und den Speicherplatz"
            : "Nightly backup report"
        let bodyText = long
            ? "All four volumes finished at 02:14. The photo volume grew by 38 GB, which is six times the usual weekly growth. Please check the spare capacity before the next backup window."
            : "All four volumes finished at 02:14. The photo volume grew by 38 GB."
        let yaml = long
            ? "Storage report\n\nÜberblick: Alle vier Datenträger sind vollständig. Der Fotobestand ist in dieser Woche um 38 GB gewachsen. Bitte den freien Platz vor dem nächsten Sicherungsfenster prüfen.\n\nتفاصيل النسخ الاحتياطي: تمت مقارنة الصناديق الثلاثة وحُفظت النسخ اليومية لمدة أربعة عشر يوماً.\n\n\(bodyText)"
            : bodyText
        let facts = [
            ApprovalFact(label: "To", value: recipient),
            ApprovalFact(label: "Subject", value: String(subject.prefix(18)) + "…"),
            ApprovalFact(label: "Body", value: String(bodyText.prefix(24)) + "…"),
        ]
        let fullFacts = [
            ApprovalFact(label: "To", value: recipient),
            ApprovalFact(label: "Subject", value: subject),
            ApprovalFact(label: "Body", value: yaml),
        ]
        return DemoQuestionPlan(
            kind: .action,
            title: long ? "Bericht an das Team-Postfach senden?" : "Send report?",
            detail: long
                ? "Den Bericht an das Team-Postfach senden. Der Inhalt kann nicht zurückgeholt werden."
                : "Send the storage report to the team mailbox.",
            facts: facts,
            fullFacts: fullFacts,
            factsCut: true,
            actionLabel: "Send",
            risk: .permanent,
            options: [],
            recommendedOptionId: nil,
            connectorId: "team-mail",
            connectorName: "Team mail",
            toolName: "send_report",
            delay: delay,
            expiryInterval: 24 * 60 * 60
        )
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
