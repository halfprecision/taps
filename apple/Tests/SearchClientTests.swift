import Foundation
import Testing
@testable import TapsCore

struct SearchClientTests {
    @Test func searchRequestPathQueryEncodingAndAdminToken() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let responseJSON = #"{"query":"hello","results":[]}"#
        let transport = ScriptedTransport(data: { request in
            (Data(responseJSON.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)

        let response = try await client.search(
            query: "a+b c",
            types: [.chat, .message, .page, .task, .memory],
            limit: 20,
            adminToken: "token-value"
        )
        #expect(response == SearchResponse(query: "hello", results: []))

        _ = try await client.search(query: "plain")

        let requests = transport.requests
        #expect(requests.count == 2)

        let first = requests[0]
        #expect(first.method == "GET")
        #expect(first.url.path == "/v1/search")
        #expect(first.headers["X-Taps-Admin-Token"] == "token-value")
        #expect(first.headers["Accept"] == "application/json")
        let components = try #require(URLComponents(url: first.url, resolvingAgainstBaseURL: false))
        let encodedQuery = try #require(components.percentEncodedQuery)
        #expect(encodedQuery.contains("%2B"))
        #expect(!encodedQuery.contains("+"))
        let items = try #require(components.queryItems)
        #expect(items.count == 3)
        #expect(items[0].name == "q")
        #expect(items[0].value == "a+b c")
        #expect(items[1].name == "types")
        #expect(items[1].value == "chats,messages,pages,tasks,memories")
        #expect(items[2].name == "limit")
        #expect(items[2].value == "20")

        let second = requests[1]
        #expect(second.method == "GET")
        #expect(second.url.path == "/v1/search")
        #expect(second.headers["X-Taps-Admin-Token"] == nil)
        let secondItems = try #require(
            URLComponents(url: second.url, resolvingAgainstBaseURL: false)?.queryItems
        )
        #expect(secondItems.count == 1)
        #expect(secondItems[0].name == "q")
        #expect(secondItems[0].value == "plain")
    }

    @Test func searchDecodesAllFiveResultTypesWithTargetIDsAndDates() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let responseJSON = """
        {"query":"needle","results":[
          {"type":"chat","id":"c1","title":"Chat","snippet":"chat snippet","updatedAt":"2026-01-02T03:04:05.123Z","chatId":"c1","messageId":null,"pageId":null,"taskId":null,"memoryId":null},
          {"type":"message","id":"m1","title":"Chat","snippet":"message snippet","updatedAt":"2026-01-02T03:04:06Z","chatId":"c1","messageId":"m1","pageId":null,"taskId":null,"memoryId":null},
          {"type":"page","id":"p1","title":"Page","snippet":"page snippet","updatedAt":"2026-01-02T03:04:07Z","chatId":"c1","messageId":null,"pageId":"p1","taskId":null,"memoryId":null},
          {"type":"task","id":"t1","title":"Task","snippet":"task snippet","updatedAt":"2026-01-02T03:04:08Z","chatId":null,"messageId":null,"pageId":null,"taskId":"t1","memoryId":null},
          {"type":"memory","id":"mem1","title":"Memory","snippet":"memory snippet","updatedAt":"2026-01-02T03:04:09Z","chatId":"c1","messageId":"m1","pageId":null,"taskId":null,"memoryId":"mem1"}
        ]}
        """
        let transport = ScriptedTransport(data: { request in
            (Data(responseJSON.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: address, transport: transport)
        let response = try await client.search(
            query: "needle",
            types: [.chat, .message, .page, .task, .memory],
            limit: 10,
            adminToken: nil
        )
        #expect(response.query == "needle")
        #expect(response.results.map(\.type) == [.chat, .message, .page, .task, .memory])
        let firstDate = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.123Z")
        let secondDate = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        let chat = response.results[0]
        #expect(chat.id == "c1")
        #expect(chat.chatId == "c1")
        #expect(chat.messageId == nil)
        #expect(chat.updatedAt == firstDate)
        let message = response.results[1]
        #expect(message.chatId == "c1")
        #expect(message.messageId == "m1")
        #expect(message.pageId == nil)
        #expect(message.updatedAt == secondDate)
        let page = response.results[2]
        #expect(page.pageId == "p1")
        #expect(page.chatId == "c1")
        let task = response.results[3]
        #expect(task.taskId == "t1")
        #expect(task.chatId == nil)
        let memory = response.results[4]
        #expect(memory.memoryId == "mem1")
        #expect(memory.chatId == "c1")
        #expect(memory.messageId == "m1")
    }
}
