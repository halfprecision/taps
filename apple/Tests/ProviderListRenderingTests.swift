#if os(macOS)
import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import TapsCore

@MainActor
@Observable
private final class RowListModel {
    var items: [TestRow]

    init(_ items: [TestRow]) {
        self.items = items
    }
}

private struct TestRow: Identifiable, Equatable {
    let id: Int
    let title: String
}

@MainActor
private struct TestRowList: View {
    let model: RowListModel

    var body: some View {
        SeparatedRows(model.items) { item in
            Text(item.title)
        }
    }
}

@MainActor
private func host<Content: View>(
    _ view: Content
) -> (window: NSWindow, hosting: NSHostingView<Content>) {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 440, height: 900)
    let hosting = NSHostingView(rootView: view)
    hosting.frame = frame
    let window = NSWindow(
        contentRect: frame,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    window.layoutIfNeeded()
    hosting.layoutSubtreeIfNeeded()
    return (window, hosting)
}

@MainActor
private func render<Content: View>(_ hosting: NSHostingView<Content>, in window: NSWindow) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    window.layoutIfNeeded()
    hosting.layoutSubtreeIfNeeded()
    hosting.displayIfNeeded()
}

/// Views only update when the run loop turns, so give it a few short rounds.
@MainActor
private func settle<Content: View>(_ hosting: NSHostingView<Content>, in window: NSWindow) async {
    for _ in 0..<12 {
        render(hosting, in: window)
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
@Suite(.serialized)
struct ProviderListRenderingTests {
    private let preset = ProviderPreset(
        id: "anthropic",
        name: "Anthropic",
        kind: "chat-completions",
        baseUrl: "https://api.example.com/v1",
        needsKey: true
    )

    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://render.test:8787")
    }

    private func listing(
        providers: [Provider] = [],
        presets: [ProviderPreset] = []
    ) -> ProviderListing {
        ProviderListing(
            providers: providers,
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: presets,
            supportsSetup: true
        )
    }

    private func makeManager(
        _ service: FakeTapsService
    ) throws -> ProvidersModel {
        ProvidersModel(
            address: try makeAddress(),
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
    }

    @Test func chooseStepShrinksFromLookingToEmpty() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [preset]))
        service.setDetectedProviders([])
        let gate = AsyncGate()
        service.setDetectedProvidersGate(gate)
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        let view = ChooseStepView(
            model: model,
            manager: manager,
            purpose: .firstRun,
            onStart: {},
            onChoose: { _ in }
        )
        let (window, hosting) = host(view)
        await settle(hosting, in: window)

        let task = Task {
            await model.start()
        }
        await waitUntil { manager.isDetecting }
        await settle(hosting, in: window)
        #expect(model.activity == .looking)

        gate.open()
        await task.value
        await settle(hosting, in: window)

        #expect(model.activity == .idle)
        #expect(manager.detected.isEmpty)
        #expect(model.detectedChoices.isEmpty)
        #expect(hosting.fittingSize.height > 0)
    }

    @Test func chooseStepShrinksFromSeveralRowsToEmpty() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [preset]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        let view = ChooseStepView(
            model: model,
            manager: manager,
            purpose: .firstRun,
            onStart: {},
            onChoose: { _ in }
        )
        let (window, hosting) = host(view)
        await manager.load()
        service.enqueueDetectedProviders([
            DetectedProvider(
                id: "detected-one",
                kind: "claude-cli",
                name: "Claude",
                state: .ready
            ),
            DetectedProvider(
                id: "detected-two",
                kind: "codex-cli",
                name: "Codex",
                state: .unverified
            ),
        ])
        await manager.loadDetected()
        await settle(hosting, in: window)
        #expect(manager.detected.count == 2)

        let gate = AsyncGate()
        service.setDetectedProvidersGate(gate)
        service.enqueueDetectedProviders([])
        let task = Task {
            await model.start()
        }
        await waitUntil { manager.isDetecting }
        await settle(hosting, in: window)
        #expect(model.activity == .looking)

        gate.open()
        await task.value
        await settle(hosting, in: window)

        #expect(model.activity == .idle)
        #expect(manager.detected.isEmpty)
        #expect(model.detectedChoices.isEmpty)
        #expect(hosting.fittingSize.height > 0)
    }

    @Test func modelStepShrinksAndGrowsWithSearch() async throws {
        let models = (1...20).map { index in
            ProviderModelInfo(id: "model-\(index)", name: "Model \(index)")
        }
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [preset]))
        service.enqueueCheckReply(.passed(ProviderCheckResult(
            keyVerified: true,
            replied: false,
            models: models,
            suggestedModel: "model-1"
        )))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await manager.load()
        await model.choose(.preset(preset))
        model.keyText = "test-key"
        await model.continueFromKey()
        #expect(model.step == .model)
        #expect(model.models.count == 20)

        let view = ModelStepView(model: model, manager: manager)
        let (window, hosting) = host(view)
        await settle(hosting, in: window)
        #expect(hosting.fittingSize.height > 0)

        model.searchText = "Model 17"
        #expect(model.filteredModels.count == 1)
        await settle(hosting, in: window)
        #expect(hosting.fittingSize.height > 0)

        model.searchText = ""
        #expect(model.filteredModels.count == 20)
        await settle(hosting, in: window)
        #expect(hosting.fittingSize.height > 0)
    }

    @Test func separatedRowsFollowListChanges() async {
        let model = RowListModel((1...5).map { TestRow(id: $0, title: "Row \($0)") })
        let (window, hosting) = host(TestRowList(model: model))
        await settle(hosting, in: window)
        #expect(hosting.fittingSize.height > 0)

        model.items = [TestRow(id: 1, title: "Row 1")]
        await settle(hosting, in: window)
        #expect(hosting.fittingSize.height > 0)

        model.items = []
        await settle(hosting, in: window)

        model.items = (1...3).map { TestRow(id: $0, title: "Row \($0)") }
        await settle(hosting, in: window)
        #expect(hosting.fittingSize.height > 0)
    }
}
#endif
