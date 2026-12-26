import Foundation
import Testing
@testable import TapsCore

struct ConnectionProblemTests {
    @Test func mapsEveryErrorToItsProblem() {
        #expect(ConnectionProblem(TapsClientError.invalidAddress) == .invalidAddress)
        #expect(ConnectionProblem(TapsClientError.unreachable(.notConnectedToInternet)) == .offline)
        #expect(ConnectionProblem(TapsClientError.unreachable(.dataNotAllowed)) == .offline)
        #expect(
            ConnectionProblem(TapsClientError.unreachable(.appTransportSecurityRequiresSecureConnection))
                == .needsSecureAddress
        )
        #expect(ConnectionProblem(TapsClientError.unreachable(.cannotConnectToHost)) == .cannotReach)
        #expect(ConnectionProblem(TapsClientError.unreachable(.timedOut)) == .cannotReach)
        #expect(ConnectionProblem(TapsClientError.connectionDropped) == .cannotReach)
        #expect(ConnectionProblem(TapsClientError.invalidResponse("bad")) == .notTaps)
        #expect(
            ConnectionProblem(TapsClientError.server(status: 404, code: "not_found", message: "Nope"))
                == .notTaps
        )
        #expect(
            ConnectionProblem(TapsClientError.server(status: 500, code: "internal_error", message: "Boom"))
                == .server("Boom")
        )
        #expect(ConnectionProblem(TapsClientError.server(status: 502, code: nil, message: nil)) == .server(nil))
        #expect(ConnectionProblem(TapsClientError.turnInProgress) == .server(nil))
        #expect(ConnectionProblem(FakeServiceError.failed) == .server(nil))
    }

    @Test func titlesAndAdviceUseTheGivenCopy() {
        let problems: [ConnectionProblem] = [
            .invalidAddress,
            .offline,
            .needsSecureAddress,
            .cannotReach,
            .notTaps,
        ]
        let titles = [
            "That address doesn't look right",
            "You're offline",
            "This address needs https",
            "Can't reach the server",
            "That isn't a Taps server",
        ]
        let advice = [
            "Use something like \(SetupModel.addressExample).",
            "Taps will be here when you're back.",
            "Plain http works for servers on your own network.",
            "Check that it is running and that this device is on the same network.",
            "Something answered, but not Taps. Check the address.",
        ]
        for (index, problem) in problems.enumerated() {
            #expect(problem.title == titles[index])
            #expect(problem.advice == advice[index])
        }
        #expect(ConnectionProblem.server("Boom").title == "The server had a problem")
        #expect(ConnectionProblem.server("Boom").advice == "Boom")
        #expect(ConnectionProblem.server(nil).advice == "Try again in a moment.")
        #expect(ConnectionProblem.server("  ").advice == "Try again in a moment.")
    }
}
