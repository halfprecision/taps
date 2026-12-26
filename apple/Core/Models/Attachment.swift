import Foundation

public struct Attachment: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let chatId: String?
    public let messageId: String?
    public let filename: String
    public let mimeType: String
    public let sizeBytes: Int
    public let sha256: String
    public let createdAt: Date

    public init(
        id: String,
        chatId: String? = nil,
        messageId: String? = nil,
        filename: String,
        mimeType: String,
        sizeBytes: Int,
        sha256: String,
        createdAt: Date
    ) {
        self.id = id
        self.chatId = chatId
        self.messageId = messageId
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.createdAt = createdAt
    }
}

/// What a message block says about its file.
public struct AttachmentReference: Decodable, Equatable, Sendable {
    public let attachmentId: String
    public let mimeType: String
    public let filename: String
    public let sizeBytes: Int

    public init(
        attachmentId: String,
        mimeType: String,
        filename: String,
        sizeBytes: Int
    ) {
        self.attachmentId = attachmentId
        self.mimeType = mimeType
        self.filename = filename
        self.sizeBytes = sizeBytes
    }
}
