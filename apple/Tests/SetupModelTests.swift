import Foundation
import Testing
@testable import TapsCore

@MainActor
struct SetupModelTests {
    private var expectedDefaultAddress: String {
        #if os(macOS)
        return "http://localhost:8787"
        #else
        return ""
        #endif
    }

    private var expectedAddressExample: String {
        #if os(macOS)
        return "http://localhost:8787"
        #else
        return "http://my-server:8787"
        #endif
    }

    @Test func defaultAddressAndExampleFollowThePlatform() {
        #expect(SetupModel.defaultAddress == expectedDefaultAddress)
        #expect(SetupModel.addressExample == expectedAddressExample)
        let model = SetupModel()
        #expect(model.addressText == SetupModel.defaultAddress)
    }

    @Test func addressStepCanContinueOnlyWithText() {
        let model = SetupModel()
        #expect(model.step == .address)
        #expect(!model.showsWelcome)
        model.addressText = "   \n "
        #expect(!model.canContinue)
        model.addressText = "http://example.test:8787"
        #expect(model.canContinue)
    }

    @Test func welcomeStartsFromTheInitValueAndBeginHidesIt() {
        let model = SetupModel(showsWelcome: true)
        #expect(model.showsWelcome)
        model.begin()
        #expect(!model.showsWelcome)
        #expect(model.step == .address)
        #expect(model.addressText == SetupModel.defaultAddress)
    }

    @Test func editingAddressClearsTheProblem() async {
        let model = SetupModel(onConnect: { _ in .cannotReach })
        model.addressText = "http://example.test:8787"
        await model.submit()
        #expect(model.problem == .cannotReach)
        #expect(!model.isWorking)
        model.addressText = "http://other.test:8787"
        #expect(model.problem == nil)
    }

    @Test func submitAndBackUseTheRightStep() async {
        var connected: [String] = []
        let model = SetupModel(
            addressText: "http://example.test:8787",
            onConnect: { text in
                connected.append(text)
                return nil
            }
        )
        await model.submit()
        #expect(connected == ["http://example.test:8787"])
        #expect(model.step == .address)

        model.back()
        #expect(model.showsWelcome)
        #expect(model.step == .address)

        let assistant = SetupModel(step: .assistant, addressText: "http://example.test:8787")
        #expect(!assistant.canContinue)
        await assistant.submit()
        #expect(connected.count == 1)
        assistant.back()
        #expect(assistant.step == .address)
    }

    @Test func retryCallsConnectWithWorkingState() async {
        let gate = AsyncGate()
        var calls = 0
        var results: [ConnectionProblem?] = [.cannotReach, nil]
        let model = SetupModel(
            addressText: "http://example.test:8787",
            onConnect: { _ in
                calls += 1
                await gate.wait()
                if results.isEmpty {
                    return nil
                }
                return results.removeFirst()
            }
        )
        let first = Task {
            await model.retry()
        }
        await waitUntil { calls == 1 && model.isWorking }
        #expect(model.isWorking)
        gate.open()
        await first.value
        #expect(calls == 1)
        #expect(model.problem == .cannotReach)
        #expect(!model.isWorking)
        await model.retry()
        #expect(calls == 2)
        #expect(model.problem == nil)
    }

    @Test func finishCallsOnFinishWithWorkingState() async {
        let gate = AsyncGate()
        var calls: [(String, String)] = []
        var results: [ConnectionProblem?] = [.notTaps, nil]
        let model = SetupModel(
            step: .assistant,
            onFinish: { provider, modelText in
                calls.append((provider, modelText))
                await gate.wait()
                if results.isEmpty {
                    return nil
                }
                return results.removeFirst()
            }
        )
        let first = Task {
            await model.finish(provider: "local", model: "m1")
        }
        await waitUntil { calls.count == 1 && model.isWorking }
        #expect(model.isWorking)
        gate.open()
        let firstResult = await first.value
        #expect(firstResult == .notTaps)
        #expect(model.problem == .notTaps)
        #expect(!model.isWorking)
        let secondResult = await model.finish(provider: "local", model: "m2")
        #expect(secondResult == nil)
        #expect(model.problem == nil)
        #expect(calls.count == 2)
        #expect(calls.first?.0 == "local")
        #expect(calls.first?.1 == "m1")
        #expect(calls.last?.1 == "m2")
    }
}
