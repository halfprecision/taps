import Foundation
import Testing
@testable import TapsCore

struct PageDocumentTests {
    private func parseDate(_ text: String, fractional: Bool = false) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: fractional).parse(text)
    }

    @Test func decodesPageListItemsAndNullChat() throws {
        let created = try parseDate("2026-01-02T03:04:05Z")
        let updated = try parseDate("2026-01-02T03:04:06Z")
        let item = try decodeModel(
            PageListItem.self,
            from: fixturePageItemJSON(
                id: "p1",
                botId: "b1",
                chatId: nil,
                title: "Report",
                summary: "Summary",
                contentType: "json-blocks",
                version: 3
            )
        )
        #expect(item == fixturePageItem(
            id: "p1",
            botId: "b1",
            chatId: nil,
            title: "Report",
            summary: "Summary",
            contentType: .jsonBlocks,
            version: 3,
            created: created.timeIntervalSince1970,
            updated: updated.timeIntervalSince1970
        ))
        #expect(item.chatId == nil)

        let chatItem = try decodeModel(
            PageListItem.self,
            from: fixturePageItemJSON(chatId: "c1")
        )
        #expect(chatItem.chatId == "c1")
    }

    @Test func decodesEveryContentTypeAndAnUnknownOne() throws {
        let known: [(String, PageContentType)] = [
            ("markdown", .markdown),
            ("json-blocks", .jsonBlocks),
            ("html-sandbox", .htmlSandbox),
        ]
        for (raw, expected) in known {
            let item = try decodeModel(
                PageListItem.self,
                from: fixturePageItemJSON(contentType: raw)
            )
            #expect(item.contentType == expected)
            #expect(expected.rawValue == raw)
            #expect(PageContentType(rawValue: raw) == expected)
        }
        let unknown = try decodeModel(
            PageListItem.self,
            from: fixturePageItemJSON(contentType: "future-type")
        )
        #expect(unknown.contentType == .unknown("future-type"))
        #expect(unknown.contentType.rawValue == "future-type")
        #expect(PageContentType(rawValue: "future-type") == .unknown("future-type"))
    }

    @Test func decodesPageRecordAndFractionalDates() throws {
        let created = try parseDate("2026-01-02T03:04:05.500Z", fractional: true)
        let updated = try parseDate("2026-01-02T03:04:06Z")
        let record = try decodeModel(
            PageRecord.self,
            from: fixturePageRecordJSON(
                id: "p1",
                botId: "b1",
                chatId: "c1",
                title: "Report",
                summary: "Summary",
                contentType: "html-sandbox",
                version: 2,
                content: "{\"blocks\":[]}",
                createdAt: "2026-01-02T03:04:05.500Z",
                updatedAt: "2026-01-02T03:04:06Z"
            )
        )
        #expect(record == fixturePageRecord(
            id: "p1",
            botId: "b1",
            chatId: "c1",
            title: "Report",
            summary: "Summary",
            contentType: .htmlSandbox,
            version: 2,
            content: "{\"blocks\":[]}",
            created: created.timeIntervalSince1970,
            updated: updated.timeIntervalSince1970
        ))
        #expect(record.id == "p1")
        #expect(record.item.createdAt == created)
        #expect(record.item.updatedAt == updated)
        #expect(record.content == "{\"blocks\":[]}")
    }

    @Test func decodesRevisionItemsAndFullRevisions() throws {
        let created = try parseDate("2026-01-02T03:04:06Z")
        let item = try decodeModel(
            PageRevisionListItem.self,
            from: fixturePageRevisionItemJSON(
                pageId: "p1",
                version: 4,
                title: "Old title",
                summary: "Old summary",
                contentType: "json-blocks",
                author: "assistant"
            )
        )
        #expect(item == fixturePageRevisionItem(
            pageId: "p1",
            version: 4,
            title: "Old title",
            summary: "Old summary",
            contentType: .jsonBlocks,
            author: .assistant,
            created: created.timeIntervalSince1970
        ))
        #expect(item.id == 4)

        for (raw, expected) in [
            ("user", PageAuthor.user),
            ("assistant", PageAuthor.assistant),
            ("future", PageAuthor.unknown("future")),
        ] {
            let decoded = try decodeModel(
                PageRevisionListItem.self,
                from: fixturePageRevisionItemJSON(author: raw)
            )
            #expect(decoded.author == expected)
            #expect(expected.rawValue == raw)
        }

        let revision = try decodeModel(
            PageRevision.self,
            from: fixturePageRevisionJSON(
                pageId: "p1",
                version: 4,
                title: "Old title",
                summary: "Old summary",
                contentType: "html-sandbox",
                author: "user",
                content: "old content"
            )
        )
        #expect(revision == fixturePageRevision(
            pageId: "p1",
            version: 4,
            title: "Old title",
            summary: "Old summary",
            contentType: .htmlSandbox,
            author: .user,
            content: "old content",
            created: created.timeIntervalSince1970
        ))
    }

    @Test func encodesCreateAndUpdateOmittingNil() throws {
        let minimalCreate = PageCreate(botId: "b1", title: "Title", content: "Body")
        let minimalCreateBody = try decodeJSONObject(try JSONEncoder().encode(minimalCreate))
        #expect(minimalCreateBody == [
            "botId": .string("b1"),
            "title": .string("Title"),
            "content": .string("Body"),
        ])

        let fullCreate = PageCreate(
            botId: "b1",
            title: "Title",
            content: "Body",
            chatId: "c1",
            summary: "Summary",
            contentType: .jsonBlocks
        )
        let fullCreateBody = try decodeJSONObject(try JSONEncoder().encode(fullCreate))
        #expect(fullCreateBody == [
            "botId": .string("b1"),
            "title": .string("Title"),
            "content": .string("Body"),
            "chatId": .string("c1"),
            "summary": .string("Summary"),
            "contentType": .string("json-blocks"),
        ])

        let emptyUpdate = try decodeJSONObject(try JSONEncoder().encode(PageUpdate()))
        #expect(emptyUpdate.isEmpty)

        let titleUpdate = PageUpdate(title: "New")
        let titleBody = try decodeJSONObject(try JSONEncoder().encode(titleUpdate))
        #expect(titleBody == ["title": .string("New")])

        let fullUpdate = PageUpdate(
            title: "New",
            summary: "New summary",
            contentType: .htmlSandbox,
            content: "New body",
            expectedVersion: 2
        )
        let fullBody = try decodeJSONObject(try JSONEncoder().encode(fullUpdate))
        #expect(fullBody == [
            "title": .string("New"),
            "summary": .string("New summary"),
            "contentType": .string("html-sandbox"),
            "content": .string("New body"),
            "expectedVersion": .number(2),
        ])
    }

    @Test func pageUpdateIsEmptyOnlyWithoutContentFields() {
        #expect(PageUpdate().isEmpty)
        #expect(PageUpdate(expectedVersion: 3).isEmpty)
        #expect(!PageUpdate(title: "T").isEmpty)
        #expect(!PageUpdate(summary: "S").isEmpty)
        #expect(!PageUpdate(contentType: .markdown).isEmpty)
        #expect(!PageUpdate(content: "C").isEmpty)
        #expect(!PageUpdate(content: "", expectedVersion: 1).isEmpty)
    }

    @Test func mapsItemsAndRecordsToPageDocuments() {
        let types: [PageContentType] = [
            .markdown,
            .jsonBlocks,
            .htmlSandbox,
            .unknown("future-type"),
        ]
        for contentType in types {
            let item = fixturePageItem(
                id: "p1",
                title: "Title",
                summary: "Summary",
                contentType: contentType,
                updated: 500
            )
            let fromItem = PageDocument(item: item)
            #expect(fromItem.id == "p1")
            #expect(fromItem.title == "Title")
            #expect(fromItem.summary == "Summary")
            #expect(fromItem.edited == testDate(500))
            #expect(fromItem.kind == nil)
            #expect(fromItem.body == "")
            #expect(fromItem.isPlainText == (contentType != .markdown))

            let record = fixturePageRecord(
                id: "p1",
                title: "Title",
                summary: "Summary",
                contentType: contentType,
                content: "Page body",
                updated: 500
            )
            let fromRecord = PageDocument(record: record)
            #expect(fromRecord.id == "p1")
            #expect(fromRecord.title == "Title")
            #expect(fromRecord.summary == "Summary")
            #expect(fromRecord.edited == testDate(500))
            #expect(fromRecord.kind == nil)
            #expect(fromRecord.body == "Page body")
            #expect(fromRecord.isPlainText == (contentType != .markdown))
        }
    }
}
