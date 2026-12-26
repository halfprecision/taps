import Foundation
@testable import TapsCore

func fixturePageItem(
    id: String = "p1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Report",
    summary: String = "Summary",
    contentType: PageContentType = .markdown,
    version: Int = 1,
    created: TimeInterval = 100,
    updated: TimeInterval = 200
) -> PageListItem {
    PageListItem(
        id: id,
        botId: botId,
        chatId: chatId,
        title: title,
        summary: summary,
        contentType: contentType,
        version: version,
        createdAt: testDate(created),
        updatedAt: testDate(updated)
    )
}

func fixturePageRecord(
    id: String = "p1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Report",
    summary: String = "Summary",
    contentType: PageContentType = .markdown,
    version: Int = 1,
    content: String = "Hello",
    created: TimeInterval = 100,
    updated: TimeInterval = 200
) -> PageRecord {
    PageRecord(
        item: fixturePageItem(
            id: id,
            botId: botId,
            chatId: chatId,
            title: title,
            summary: summary,
            contentType: contentType,
            version: version,
            created: created,
            updated: updated
        ),
        content: content
    )
}

func fixturePageRecord(
    item: PageListItem,
    content: String = "Hello"
) -> PageRecord {
    PageRecord(item: item, content: content)
}

func fixturePageRevisionItem(
    pageId: String = "p1",
    version: Int = 1,
    title: String = "Report",
    summary: String = "Summary",
    contentType: PageContentType = .markdown,
    author: PageAuthor = .user,
    created: TimeInterval = 200
) -> PageRevisionListItem {
    PageRevisionListItem(
        pageId: pageId,
        version: version,
        title: title,
        summary: summary,
        contentType: contentType,
        author: author,
        createdAt: testDate(created)
    )
}

func fixturePageRevision(
    pageId: String = "p1",
    version: Int = 1,
    title: String = "Report",
    summary: String = "Summary",
    contentType: PageContentType = .markdown,
    author: PageAuthor = .user,
    content: String = "Hello",
    created: TimeInterval = 200
) -> PageRevision {
    PageRevision(
        item: fixturePageRevisionItem(
            pageId: pageId,
            version: version,
            title: title,
            summary: summary,
            contentType: contentType,
            author: author,
            created: created
        ),
        content: content
    )
}

func fixturePageRevision(
    item: PageRevisionListItem,
    content: String = "Hello"
) -> PageRevision {
    PageRevision(item: item, content: content)
}

func fixturePageItemJSON(
    id: String = "p1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Report",
    summary: String = "Summary",
    contentType: String = "markdown",
    version: Int = 1,
    createdAt: String = "2026-01-02T03:04:05Z",
    updatedAt: String = "2026-01-02T03:04:06Z"
) -> String {
    let chat = chatId.map { "\"\(jsonEscape($0))\"" } ?? "null"
    return "{\"id\":\"\(jsonEscape(id))\",\"botId\":\"\(jsonEscape(botId))\",\"chatId\":\(chat),\"title\":\"\(jsonEscape(title))\",\"summary\":\"\(jsonEscape(summary))\",\"contentType\":\"\(jsonEscape(contentType))\",\"version\":\(version),\"createdAt\":\"\(createdAt)\",\"updatedAt\":\"\(updatedAt)\"}"
}

func fixturePageRecordJSON(
    id: String = "p1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Report",
    summary: String = "Summary",
    contentType: String = "markdown",
    version: Int = 1,
    content: String = "Hello",
    createdAt: String = "2026-01-02T03:04:05Z",
    updatedAt: String = "2026-01-02T03:04:06Z"
) -> String {
    let item = fixturePageItemJSON(
        id: id,
        botId: botId,
        chatId: chatId,
        title: title,
        summary: summary,
        contentType: contentType,
        version: version,
        createdAt: createdAt,
        updatedAt: updatedAt
    )
    return "\(item.dropLast()),\"content\":\"\(jsonEscape(content))\"}"
}

func fixturePageRevisionItemJSON(
    pageId: String = "p1",
    version: Int = 1,
    title: String = "Report",
    summary: String = "Summary",
    contentType: String = "markdown",
    author: String = "user",
    createdAt: String = "2026-01-02T03:04:06Z"
) -> String {
    "{\"pageId\":\"\(jsonEscape(pageId))\",\"version\":\(version),\"title\":\"\(jsonEscape(title))\",\"summary\":\"\(jsonEscape(summary))\",\"contentType\":\"\(jsonEscape(contentType))\",\"author\":\"\(jsonEscape(author))\",\"createdAt\":\"\(createdAt)\"}"
}

func fixturePageRevisionJSON(
    pageId: String = "p1",
    version: Int = 1,
    title: String = "Report",
    summary: String = "Summary",
    contentType: String = "markdown",
    author: String = "user",
    content: String = "Hello",
    createdAt: String = "2026-01-02T03:04:06Z"
) -> String {
    let item = fixturePageRevisionItemJSON(
        pageId: pageId,
        version: version,
        title: title,
        summary: summary,
        contentType: contentType,
        author: author,
        createdAt: createdAt
    )
    return "\(item.dropLast()),\"content\":\"\(jsonEscape(content))\"}"
}
