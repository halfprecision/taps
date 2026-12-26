import Foundation

public struct StagedAttachment: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case idle
        case uploading
        case uploaded(Attachment)
        case failed(AttachmentProblem)
    }

    public let id: UUID
    public let draft: AttachmentDraft
    public internal(set) var state: State

    public init(
        id: UUID = UUID(),
        draft: AttachmentDraft,
        state: State = .idle
    ) {
        self.id = id
        self.draft = draft
        self.state = state
    }
}
