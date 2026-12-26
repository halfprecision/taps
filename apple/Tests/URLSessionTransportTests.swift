import Foundation
import Testing
@testable import TapsCore

struct URLSessionTransportTests {
    @Test func streamDeliversStatusAndAllBytes() async throws {
        let host = uniqueStubHost()
        defer { StubURLProtocol.unregister(host: host) }
        StubURLProtocol.register(
            StubURLProtocol.Behavior(
                status: 201,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                chunks: [
                    Data("first line\nsec".utf8),
                    Data("ond line".utf8),
                ]
            ),
            host: host
        )
        let url = try #require(URL(string: "https://\(host)/stream"))
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        let transport = URLSessionTransport(configuration: stubConfiguration())
        let streaming = try await transport.stream(for: request)
        #expect(streaming.response.statusCode == 201)

        var received = Data()
        for try await chunk in streaming.chunks {
            received.append(chunk)
        }
        #expect(received == Data("first line\nsecond line".utf8))
    }

    @Test func dataDeliversStatusAndAllBytes() async throws {
        let host = uniqueStubHost()
        defer { StubURLProtocol.unregister(host: host) }
        let body = Data("all of the body".utf8)
        StubURLProtocol.register(
            StubURLProtocol.Behavior(
                status: 202,
                headers: ["Content-Type": "application/json"],
                chunks: [body]
            ),
            host: host
        )
        let url = try #require(URL(string: "https://\(host)/data"))
        let request = URLRequest(url: url)
        let transport = URLSessionTransport(configuration: stubConfiguration())
        let (data, response) = try await transport.data(for: request)
        #expect(response.statusCode == 202)
        #expect(data == body)
    }

    @Test func streamSurfacesMidStreamError() async throws {
        let host = uniqueStubHost()
        defer { StubURLProtocol.unregister(host: host) }
        StubURLProtocol.register(
            StubURLProtocol.Behavior(
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data("partial\n".utf8)],
                holdsOpen: true
            ),
            host: host
        )
        let url = try #require(URL(string: "https://\(host)/stream"))
        let transport = URLSessionTransport(configuration: stubConfiguration())
        let streaming = try await transport.stream(for: URLRequest(url: url))

        var iterator = streaming.chunks.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == Data("partial\n".utf8))

        StubURLProtocol.fail(host: host, with: .networkConnectionLost)
        do {
            _ = try await iterator.next()
            Issue.record("Expected stream error")
        } catch let error as URLError {
            #expect(error.code == .networkConnectionLost)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func cancelStopsLoadingAnOpenResponse() async throws {
        let host = uniqueStubHost()
        defer { StubURLProtocol.unregister(host: host) }
        let (stopStream, stopContinuation) = AsyncStream<Void>.makeStream()
        StubURLProtocol.register(
            StubURLProtocol.Behavior(
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data("open\n".utf8)],
                holdsOpen: true,
                onStop: { _ = stopContinuation.yield() }
            ),
            host: host
        )
        let url = try #require(URL(string: "https://\(host)/stream"))
        let transport = URLSessionTransport(configuration: stubConfiguration())
        let streaming = try await transport.stream(for: URLRequest(url: url))

        var iterator = streaming.chunks.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == Data("open\n".utf8))

        streaming.cancel()
        var stopped = false
        for await _ in stopStream {
            stopped = true
            break
        }
        #expect(stopped)
    }
}
