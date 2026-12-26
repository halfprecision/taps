import Foundation
import Synchronization

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Behavior: Sendable {
        var status: Int
        var headers: [String: String]
        var chunks: [Data]
        var holdsOpen: Bool
        var onStop: (@Sendable () -> Void)?

        init(
            status: Int = 200,
            headers: [String: String] = [:],
            chunks: [Data] = [],
            holdsOpen: Bool = false,
            onStop: (@Sendable () -> Void)? = nil
        ) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.holdsOpen = holdsOpen
            self.onStop = onStop
        }
    }

    private final class Registry: Sendable {
        private let state = Mutex<[String: Behavior]>([:])
        private let loading = Mutex<[String: StubURLProtocol]>([:])

        func setLoading(_ stub: StubURLProtocol?, for host: String) {
            loading.withLock { $0[host] = stub }
        }

        func loadingStub(for host: String) -> StubURLProtocol? {
            loading.withLock { $0[host] }
        }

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
        registry.setLoading(nil, for: host)
    }

    /// Breaks a response that is being held open. The system drops unread bytes
    /// when an error arrives, so tests read what they expect first.
    static func fail(host: String, with code: URLError.Code) {
        guard let stub = registry.loadingStub(for: host) else {
            return
        }
        stub.client?.urlProtocol(stub, didFailWithError: URLError(code))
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
        Self.registry.setLoading(self, for: host)
        let response = makeHTTPResponse(
            url: url,
            status: behavior.status,
            headers: behavior.headers
        )
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in behavior.chunks {
            client?.urlProtocol(self, didLoad: chunk)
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
