import Foundation
import Observation

enum DemoConnectivityOption: String, CaseIterable, Equatable, Sendable, Identifiable {
    case online
    case offline
    case dropBeforeAcknowledgement
    case dropMidStream

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .online:
            return "Online"
        case .offline:
            return "Offline"
        case .dropBeforeAcknowledgement:
            return "Drop the next send before it is accepted"
        case .dropMidStream:
            return "Drop the next answer while it streams"
        }
    }
}

@MainActor
@Observable
final class DemoControls {
    static let note = "Demo only. Nothing leaves this device."
    static let resetMessage = "Your drafts and changes in this demo will be replaced."
    static let connectivityNote = "Connection changes affect only this demo."

    static let scriptedDisclosureLines: [String] = [
        "Answers are scripted sample text, streamed into the chat.",
        "Step text follows the scenario data.",
        "Questions, decisions and their results are scripted.",
        "Background tasks and routines run on a demo clock.",
        "Sample pictures and files are drawn in memory.",
        "Connection changes are simulated and can be changed here.",
        "Previews and exports stay in memory on this device.",
        "Memory uses this demo's own store and nothing leaves this device.",
        "Flick's look is stored only on this device.",
    ]

    let note = DemoControls.note
    let explanation = DemoControls.scriptedDisclosureLines.joined(separator: " ")
    let disclosureLines = DemoControls.scriptedDisclosureLines
    let connectivityNote = DemoControls.connectivityNote
    var scenarioChoices: [DemoScenario] {
        DemoScenario.allCases
    }

    private(set) var scenario: DemoScenario
    private(set) var connectivity: DemoConnectivityOption = .online
    private(set) var isConfirmingReset = false
    private(set) var pendingScenario: DemoScenario?
    private(set) var connectivityProblem: String?

    @ObservationIgnored private let service: DemoService
    @ObservationIgnored private let hasEditsClosure: @MainActor () -> Bool
    @ObservationIgnored private let resetClosure: @MainActor (DemoScenario) async -> Void

    init(
        scenario: DemoScenario,
        service: DemoService,
        hasEdits: @escaping @MainActor () -> Bool,
        reset: @escaping @MainActor (DemoScenario) async -> Void
    ) {
        self.scenario = scenario
        self.service = service
        self.hasEditsClosure = hasEdits
        self.resetClosure = reset
    }

    var hasEdits: Bool {
        hasEditsClosure()
    }

    func setConnectivity(_ option: DemoConnectivityOption) async {
        connectivity = option
        connectivityProblem = nil
        switch option {
        case .online:
            await service.setOnline(true)
            await service.dropNextSend(nil)
        case .offline:
            await service.setOnline(false)
        case .dropBeforeAcknowledgement:
            await service.setOnline(true)
            await service.dropNextSend(.beforeAcknowledgement)
        case .dropMidStream:
            await service.setOnline(true)
            await service.dropNextSend(.midStream)
        }
    }

    func selectScenario(_ newScenario: DemoScenario) async {
        if hasEdits {
            pendingScenario = newScenario
            isConfirmingReset = true
            return
        }
        await performReset(newScenario)
    }

    func startAgain() async {
        if hasEdits {
            pendingScenario = nil
            isConfirmingReset = true
            return
        }
        await performReset(scenario)
    }

    func confirmStartAgain() async {
        let target = pendingScenario ?? scenario
        pendingScenario = nil
        isConfirmingReset = false
        await performReset(target)
    }

    func cancelStartAgain() {
        pendingScenario = nil
        isConfirmingReset = false
    }

    private func performReset(_ target: DemoScenario) async {
        scenario = target
        pendingScenario = nil
        isConfirmingReset = false
        connectivity = .online
        connectivityProblem = nil
        await resetClosure(target)
    }

}
