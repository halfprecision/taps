import Foundation
import Testing
@testable import TapsCore

private func chatTestAttachment(
    id: String = "a1",
    mime: String = "image/png",
    filename: String,
    size: Int
) -> AttachmentReference {
    AttachmentReference(
        attachmentId: id,
        mimeType: mime,
        filename: filename,
        sizeBytes: size
    )
}

@MainActor
struct ChatExporterTests {
    @Test func exportsChronologicalTranscript() {
        let messages = [
            fixtureMessage(id: "m4", seq: 4, role: .assistant, blocks: [.text("All good.")]),
            fixtureMessage(id: "m2", seq: 2, role: .assistant, blocks: [.text("Hi there")]),
            fixtureMessage(id: "m3", seq: 3, role: .user, blocks: [.text("How are you?")]),
            fixtureMessage(id: "m1", seq: 1, role: .user, blocks: [.text("Hello")]),
        ]
        let expected = "# Team sync\n\n"
            + "## User\n\nHello\n\n"
            + "## Assistant\n\nHi there\n\n"
            + "## User\n\nHow are you?\n\n"
            + "## Assistant\n\nAll good.\n"
        #expect(ChatExporter.markdown(title: "Team sync", messages: messages) == expected)
    }

    @Test func deduplicatesMessagesByIDWithLastWins() {
        let messages = [
            fixtureMessage(id: "m1", seq: 1, role: .user, blocks: [.text("old text")]),
            fixtureMessage(id: "m1", seq: 1, role: .user, blocks: [.text("new text")]),
        ]
        let output = ChatExporter.markdown(title: "Duplicate", messages: messages)
        #expect(output.contains("new text"))
        #expect(!output.contains("old text"))
    }

    @Test func exportsAttachmentMetadataWithoutInternalData() {
        let image = chatTestAttachment(
            id: "secret-id-123",
            filename: "photo\nsecret.png",
            size: 2048
        )
        let emptyImage = chatTestAttachment(
            id: "secret-empty",
            filename: "  \n ",
            size: 1536
        )
        let fileNoSize = chatTestAttachment(
            id: "secret-file",
            mime: "text/plain",
            filename: "notes.txt",
            size: 0
        )
        let fileWithSize = chatTestAttachment(
            id: "secret-pdf",
            mime: "application/pdf",
            filename: "report.pdf",
            size: 1536
        )
        let message = fixtureMessage(
            id: "m1",
            seq: 1,
            role: .user,
            blocks: [
                .text("Look at these"),
                .image(image),
                .image(emptyImage),
                .file(fileNoSize),
                .file(fileWithSize),
            ]
        )
        let output = ChatExporter.markdown(title: "Files", messages: [message])
        #expect(output.contains("Look at these"))
        #expect(output.contains("- [Image: photosecret.png (2 KB)]"))
        #expect(output.contains("- [Image: attachment (1.5 KB)]"))
        #expect(output.contains("- [File: notes.txt]"))
        #expect(output.contains("- [File: report.pdf (1.5 KB)]"))
        #expect(!output.contains("secret-id-123"))
        #expect(!output.contains("secret-empty"))
        #expect(!output.contains("secret-file"))
        #expect(!output.contains("secret-pdf"))
        #expect(!output.contains("base64"))
        #expect(!output.contains("data:image"))
    }

    @Test func excludesInternalBlocksAndRendersApprovals() {
        let message = fixtureMessage(
            id: "m1",
            seq: 1,
            role: .assistant,
            blocks: [
                .text("Visible answer"),
                .toolCall(callId: "call-secret", name: "secret_tool", arguments: [:]),
                .toolResult(
                    callId: "call-secret",
                    name: "secret_tool",
                    ok: true,
                    output: "tool output secret"
                ),
                .status(state: .working, text: "Working secretly"),
                .unknown(type: "future_secret"),
                .approval(
                    approvalId: "approval-secret",
                    title: "Delete file?",
                    state: .approved,
                    answeredAt: nil,
                    outcome: nil,
                    choice: "Allow once"
                ),
                .approval(
                    approvalId: "approval-secret-2",
                    title: "Expired ask",
                    state: .pending,
                    answeredAt: nil,
                    outcome: "expired",
                    choice: nil
                ),
            ]
        )
        let output = ChatExporter.markdown(title: "Internal", messages: [message])
        #expect(output.contains("Visible answer"))
        #expect(output.contains("> Approval: Delete file? (approved, Allow once)"))
        #expect(output.contains("> Approval: Expired ask (expired)"))
        #expect(!output.contains("call-secret"))
        #expect(!output.contains("secret_tool"))
        #expect(!output.contains("tool output"))
        #expect(!output.contains("Working secretly"))
        #expect(!output.contains("future_secret"))
        #expect(!output.contains("approval-secret"))

        let onlyInternal = fixtureMessage(
            id: "m2",
            seq: 2,
            role: .assistant,
            blocks: [
                .toolCall(callId: "c1", name: "hidden", arguments: [:]),
                .status(state: .done, text: "hidden status"),
            ]
        )
        #expect(ChatExporter.markdown(title: "Skip", messages: [onlyInternal]) == "# Skip\n")
    }

    @Test func handlesEmptyConversationAndSpecialTitles() {
        #expect(ChatExporter.markdown(title: "   ", messages: []) == "# Untitled chat\n")
        #expect(ChatExporter.markdown(title: "  My Chat  ", messages: []) == "# My Chat\n")

        let file = ChatExporter.markdownFile(
            title: "Café / Chat: <test>?",
            messages: []
        )
        #expect(file.filename == "cafe-chat-test.md")
        #expect(file.contentTypeIdentifier == PageExporter.markdownUTI)
        #expect(
            String(decoding: file.data, as: UTF8.self)
                == "# Café / Chat: <test>?\n"
        )
    }

    @Test func loadAllMessagesForExportFetchesEveryOlderPage() async throws {
        let service = FakeTapsService()
        let newest = fixturePage([
            fixtureMessage(id: "m5", seq: 5, blocks: [.text("five")]),
            fixtureMessage(id: "m6", seq: 6, blocks: [.text("six")]),
        ], nextBefore: 5)
        let middle = fixturePage([
            fixtureMessage(id: "m3", seq: 3, blocks: [.text("three")]),
            fixtureMessage(id: "m4", seq: 4, blocks: [.text("four")]),
        ], nextBefore: 3)
        let oldest = fixturePage([
            fixtureMessage(id: "m1", seq: 1, role: .user, blocks: [.text("one")]),
            fixtureMessage(id: "m2", seq: 2, blocks: [.text("two")]),
        ], nextBefore: nil)
        service.setMessagesHandler(PageScript(pages: [newest, middle, oldest]).handler())
        let model = ChatModel(
            chat: fixtureChat(id: "c1", botId: "b1", title: "Export"),
            service: service
        )

        let messages = try await model.loadAllMessagesForExport()
        #expect(messages.map(\.seq) == [1, 2, 3, 4, 5, 6])
        #expect(messages.map(\.id) == ["m1", "m2", "m3", "m4", "m5", "m6"])
        #expect(service.messageCalls == [
            MessageCall(chatId: "c1", limit: 50, before: nil),
            MessageCall(chatId: "c1", limit: 50, before: 5),
            MessageCall(chatId: "c1", limit: 50, before: 3),
        ])

        let markdown = ChatExporter.markdown(title: model.title, messages: messages)
        #expect(markdown.contains("one"))
        #expect(markdown.contains("six"))
    }

    @Test func loadAllMessagesForExportReusesLoadedTranscript() async throws {
        let service = FakeTapsService()
        let newest = fixturePage([
            fixtureMessage(id: "m2", seq: 2, blocks: [.text("new")]),
        ], nextBefore: 2)
        let older = fixturePage([
            fixtureMessage(id: "m1", seq: 1, role: .user, blocks: [.text("old")]),
        ], nextBefore: nil)
        service.setMessagesHandler(PageScript(pages: [newest, older]).handler())
        let model = ChatModel(chat: fixtureChat(), service: service)
        await model.load()

        let messages = try await model.loadAllMessagesForExport()
        #expect(messages.map(\.seq) == [1, 2])
        #expect(service.messageCalls == [
            MessageCall(chatId: "c1", limit: 50, before: nil),
            MessageCall(chatId: "c1", limit: 50, before: 2),
        ])
    }

    @Test func draftChatExportReturnsEmptyTranscriptWithoutFetching() async throws {
        let service = FakeTapsService()
        let draft = ChatModel(chat: nil, service: service)
        let messages = try await draft.loadAllMessagesForExport()
        #expect(messages.isEmpty)
        #expect(service.messageCalls.isEmpty)
    }
}
