import Testing
@testable import TapsCore

@MainActor
struct SetupModelTests {
    @Test func addressStepCanContinueOnlyWithText() {
        let model = SetupModel()
        #expect(model.step == .address)
        #expect(model.addressText == "http://localhost:8787")
        #expect(model.canContinue)
        model.addressText = "   \n "
        #expect(!model.canContinue)
        model.addressText = "http://localhost:8787"
        #expect(model.canContinue)
    }

    @Test func assistantStepPrefersFirstProviderAndNeedsModel() {
        let providers = [Provider(id: "local"), Provider(id: "remote")]
        let model = SetupModel(step: .assistant, providers: providers)
        #expect(model.selectedProvider == "local")
        #expect(!model.canContinue)
        model.modelText = "  "
        #expect(!model.canContinue)
        model.modelText = "m1"
        #expect(model.canContinue)
        model.modelText = String(repeating: "x", count: 201)
        #expect(!model.canContinue)
        model.modelText = "m1"
        model.selectedProvider = nil
        #expect(!model.canContinue)
        model.selectedProvider = "remote"
        #expect(model.canContinue)
    }

    @Test func editingClearsTheProblem() async {
        let model = SetupModel(onConnect: { _ in .cannotReach })
        await model.submit()
        #expect(model.problem == .cannotReach)
        #expect(!model.isWorking)
        model.addressText = "http://other.test:8787"
        #expect(model.problem == nil)

        let assistant = SetupModel(
            step: .assistant,
            providers: [Provider(id: "local"), Provider(id: "remote")],
            onFinish: { _, _ in .notTaps }
        )
        assistant.modelText = "m1"
        await assistant.submit()
        #expect(assistant.problem == .notTaps)
        assistant.modelText = "m2"
        #expect(assistant.problem == nil)
        await assistant.submit()
        #expect(assistant.problem == .notTaps)
        assistant.selectedProvider = "remote"
        #expect(assistant.problem == nil)
    }

    @Test func submitAndBackUseTheRightStep() async {
        var connected: [String] = []
        var finished: [(String, String)] = []
        let model = SetupModel(
            onConnect: { text in
                connected.append(text)
                return nil
            },
            onFinish: { provider, modelText in
                finished.append((provider, modelText))
                return nil
            }
        )
        await model.submit()
        #expect(connected == ["http://localhost:8787"])
        #expect(finished.isEmpty)

        model.back()
        #expect(model.step == .address)

        let assistant = SetupModel(
            step: .assistant,
            providers: [Provider(id: "local")],
            onConnect: { text in
                connected.append(text)
                return nil
            },
            onFinish: { provider, modelText in
                finished.append((provider, modelText))
                return nil
            }
        )
        assistant.modelText = "m1"
        await assistant.submit()
        #expect(finished.count == 1)
        #expect(finished.first?.0 == "local")
        #expect(finished.first?.1 == "m1")
        assistant.back()
        #expect(assistant.step == .address)
        #expect(connected == ["http://localhost:8787"])
    }

    @Test func noProvidersCannotContinueButCanRetry() async {
        let gate = AsyncGate()
        var connectCalls = 0
        var results: [ConnectionProblem?] = [.cannotReach, nil]
        let model = SetupModel(
            step: .assistant,
            providers: [],
            onConnect: { _ in
                connectCalls += 1
                await gate.wait()
                if results.isEmpty {
                    return nil
                }
                return results.removeFirst()
            }
        )
        #expect(model.selectedProvider == nil)
        #expect(!model.canContinue)
        await model.submit()
        #expect(connectCalls == 0)
        #expect(!model.isWorking)

        let retryTask = Task {
            await model.retry()
        }
        await waitUntil { model.isWorking }
        #expect(model.isWorking)
        gate.open()
        await retryTask.value
        #expect(connectCalls == 1)
        #expect(model.problem == .cannotReach)
        #expect(!model.isWorking)
        await model.retry()
        #expect(connectCalls == 2)
        #expect(model.problem == nil)
    }
}
