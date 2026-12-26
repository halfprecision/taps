import Foundation
import Synchronization

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Behavior: Sendable {
        var status: Int
        var headers: [String: String]
        var chunks: [Data]
        var failure: URLError.Code?
        var holdsOpen: Bool
        var onStop: (@Sendable () -> Void)?

        init(
            status: Int = 200,
            headers: [String: String] = [:],
            chunks: [Data] = [],
            failure: URLError.Code? = nil,
            holdsOpen: Bool = false,
            onStop: (@Sendable () -> Void)? = nil
        ) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.failure = failure
            self.holdsOpen = holdsOpen
            self.onStop = onStop
        }
    }

    private final class Registry: Sendable {
        private let state = Mutex<[String: Behavior]>([:])

        func set(_ behavior: Behavior, for host: String) {
            state.withLock { $0[host] = behavior }
        }

        func remove(host: String) {
            state.withLock { $0[host] = nil }
        }

        func behavior(for host: String) -> Behavior? {
            state.withLock { $0[host] }
        }
    }

    private static let registry = Registry()

    static func register(_ behavior: Behavior, host: String) {
        registry.set(behavior, for: host)
    }

    static func unregister(host: String) {
        registry.remove(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let host = url.host,
              let behavior = Self.registry.behavior(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = makeHTTPResponse(
            url: url,
            status: behavior.status,
            headers: behavior.headers
        )
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in behavior.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        if let failure = behavior.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        if !behavior.holdsOpen {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        guard let host = request.url?.host,
              let behavior = Self.registry.behavior(for: host) else {
            return
        }
        behavior.onStop?()
    }
}

func uniqueStubHost() -> String {
    "stub-\(UUID().uuidString.lowercased()).invalid"
}

func stubConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return configuration
}
