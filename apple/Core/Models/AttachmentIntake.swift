import Foundation

public enum AttachmentIntakePayload: Equatable, Sendable {
    case fileURLs([URL])
    case imageData(Data, name: String)
}

public enum AttachmentIntake: Sendable {
    public static func draft(fromFileURL url: URL) -> Result<AttachmentDraft, AttachmentProblem> {
        guard url.isFileURL else {
            return .failure(.unreadable)
        }
        do {
            return .success(try AttachmentDraft.file(at: url))
        } catch {
            return .failure(AttachmentProblem(error))
        }
    }

    public static func drafts(
        fromFileURLs urls: [URL]
    ) -> [Result<AttachmentDraft, AttachmentProblem>] {
        urls.map { draft(fromFileURL: $0) }
    }

    public static func draft(
        fromImageData data: Data,
        name: String = "Dropped image"
    ) -> Result<AttachmentDraft, AttachmentProblem> {
        do {
            return .success(try AttachmentDraft.picture(data: data, name: name))
        } catch {
            return .failure(AttachmentProblem(error))
        }
    }

    public static func process(
        _ payload: AttachmentIntakePayload
    ) -> [Result<AttachmentDraft, AttachmentProblem>] {
        switch payload {
        case .fileURLs(let urls):
            return drafts(fromFileURLs: urls)
        case .imageData(let data, let name):
            return [draft(fromImageData: data, name: name)]
        }
    }

    @MainActor
    public static func stage(
        _ outcomes: [Result<AttachmentDraft, AttachmentProblem>],
        into model: ChatModel
    ) {
        for outcome in outcomes {
            model.stage(outcome)
        }
    }
}
