import Foundation
import Observation

@MainActor
@Observable
public final class PagePresentation {
    public var isShowingHistory = false
    public var isConfirmingDelete = false
    public var isConfirmingCloseEditor = false

    public init() {}
}

@MainActor
@Observable
public final class PageEditor {
    public struct Session: Equatable, Sendable {
        public let pageId: String
        public let baseTitle: String
        public let baseContent: String
        public let baseVersion: Int
        public let contentType: PageContentType

        public init(
            pageId: String,
            baseTitle: String,
            baseContent: String,
            baseVersion: Int,
            contentType: PageContentType
        ) {
            self.pageId = pageId
            self.baseTitle = baseTitle
            self.baseContent = baseContent
            self.baseVersion = baseVersion
            self.contentType = contentType
        }
    }

    public struct Conflict: Equatable, Sendable {
        public let latest: PageRecord
        public let author: PageAuthor?

        public init(latest: PageRecord, author: PageAuthor?) {
            self.latest = latest
            self.author = author
        }
    }

    public struct Restored: Equatable, Sendable {
        public let pageId: String
        public let restoredVersion: Int
        public let recordBefore: PageRecord
        public let newVersion: Int

        public init(
            pageId: String,
            restoredVersion: Int,
            recordBefore: PageRecord,
            newVersion: Int
        ) {
            self.pageId = pageId
            self.restoredVersion = restoredVersion
            self.recordBefore = recordBefore
            self.newVersion = newVersion
        }
    }

    public private(set) var session: Session?
    public var title = ""
    public var content = ""
    public private(set) var isEditing = false
    public private(set) var isSaving = false
    public private(set) var problem: String?
    public private(set) var conflict: Conflict?
    public private(set) var restored: Restored?
    public let presentation = PagePresentation()

    @ObservationIgnored private let pageLibrary: PagesModel
    @ObservationIgnored private var generation = 0

    private static let conflictUnreadableText = "This page changed somewhere else, and the newer version could not be read. Your text is still here. Try again."
    private static let useTheirsFailureText = "Your text was saved, but the other version could not be put back. You can restore it in the version history."
    private static let undoConflictText = "This page has changed since. Use the version history instead."
    private static let titleLimit = 200
    private static let contentLimit = 200_000

    public init(pageLibrary: PagesModel) {
        self.pageLibrary = pageLibrary
    }

    public var canEditContent: Bool {
        session?.contentType == .markdown
    }

    public var hasChanges: Bool {
        guard let session else {
            return false
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseTitle = session.baseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle != baseTitle {
            return true
        }
        if session.contentType == .markdown && content != session.baseContent {
            return true
        }
        return false
    }

    public var canSave: Bool {
        isEditing && !isSaving && hasChanges
    }

    public func begin(_ record: PageRecord) {
        generation += 1
        let nextSession = Session(
            pageId: record.item.id,
            baseTitle: record.item.title,
            baseContent: record.content,
            baseVersion: record.item.version,
            contentType: record.item.contentType
        )
        session = nextSession
        title = record.item.title
        content = record.content
        isEditing = true
        isSaving = false
        problem = nil
        conflict = nil
        restored = nil
        pageLibrary.clearActionProblem()
    }

    public func discard() {
        generation += 1
        if let session {
            title = session.baseTitle
            content = session.baseContent
        }
        session = nil
        isEditing = false
        isSaving = false
        problem = nil
        conflict = nil
        pageLibrary.clearActionProblem()
    }

    public func clearProblem() {
        problem = nil
    }

    public func dismissConflict() {
        conflict = nil
        pageLibrary.clearActionProblem()
    }

    public func save() async -> Bool {
        guard let session, isEditing, !isSaving else {
            return false
        }
        guard hasChanges else {
            endEditing()
            return true
        }
        if let validation = validationProblem() {
            problem = validation
            return false
        }
        let generation = self.generation
        let trimmed = trimmedTitle
        let sentTitle = title
        let sentContent = content
        var patch = PageUpdate()
        if trimmed != session.baseTitle.trimmingCharacters(in: .whitespacesAndNewlines) {
            patch.title = trimmed
        }
        if session.contentType == .markdown && content != session.baseContent {
            patch.content = content
        }
        guard !patch.isEmpty else {
            endEditing()
            return true
        }
        isSaving = true
        problem = nil
        conflict = nil
        pageLibrary.clearActionProblem()
        let outcome = await performUpdate(
            patch,
            pageId: session.pageId,
            expectedVersion: session.baseVersion,
            savedTitle: trimmed,
            savedContent: content,
            generation: generation
        )
        guard generation == self.generation else {
            return false
        }
        switch outcome {
        case .saved(let record):
            guard title == sentTitle, content == sentContent else {
                keepTyping(after: record)
                return false
            }
            finishSaved(record)
            return true
        case .conflictShown, .failed:
            isSaving = false
            return false
        }
    }

    public func keepMine() async -> Bool {
        guard let session, let conflict, !isSaving else {
            return false
        }
        if let validation = validationProblem() {
            problem = validation
            return false
        }
        let generation = self.generation
        let trimmed = trimmedTitle
        let editable = session.contentType == .markdown
        let patch = PageUpdate(
            title: trimmed,
            content: editable ? content : nil
        )
        isSaving = true
        problem = nil
        pageLibrary.clearActionProblem()
        let outcome = await performUpdate(
            patch,
            pageId: session.pageId,
            expectedVersion: conflict.latest.item.version,
            savedTitle: trimmed,
            savedContent: content,
            generation: generation
        )
        guard generation == self.generation else {
            return false
        }
        switch outcome {
        case .saved(let record):
            finishSaved(record)
            return true
        case .conflictShown, .failed:
            isSaving = false
            return false
        }
    }

    public func useTheirs() async -> Bool {
        guard let session, let conflict, !isSaving else {
            return false
        }
        if let validation = validationProblem() {
            problem = validation
            return false
        }
        let generation = self.generation
        let trimmed = trimmedTitle
        let editable = session.contentType == .markdown
        let theirs = conflict.latest
        let minePatch = PageUpdate(
            title: trimmed,
            content: editable ? content : nil
        )
        isSaving = true
        problem = nil
        pageLibrary.clearActionProblem()
        let mineOutcome = await performUpdate(
            minePatch,
            pageId: session.pageId,
            expectedVersion: theirs.item.version,
            savedTitle: trimmed,
            savedContent: content,
            generation: generation
        )
        guard generation == self.generation else {
            return false
        }
        let mineRecord: PageRecord
        switch mineOutcome {
        case .saved(let record):
            mineRecord = record
        case .conflictShown, .failed:
            isSaving = false
            return false
        }
        if let current = self.session {
            self.session = Session(
                pageId: current.pageId,
                baseTitle: mineRecord.item.title,
                baseContent: mineRecord.content,
                baseVersion: mineRecord.item.version,
                contentType: current.contentType
            )
        }
        let theirsPatch = PageUpdate(
            title: theirs.item.title,
            content: theirs.content
        )
        pageLibrary.clearActionProblem()
        let theirsOutcome = await performUpdate(
            theirsPatch,
            pageId: session.pageId,
            expectedVersion: mineRecord.item.version,
            savedTitle: theirs.item.title,
            savedContent: theirs.content,
            generation: generation
        )
        guard generation == self.generation else {
            return false
        }
        switch theirsOutcome {
        case .saved(let record):
            finishSaved(record)
            return true
        case .conflictShown, .failed:
            self.conflict = nil
            problem = Self.useTheirsFailureText
            isSaving = false
            return false
        }
    }

    public func restore(_ revision: PageRevision, current: PageRecord) async -> Bool {
        guard !isSaving else {
            return false
        }
        let generation = self.generation
        isSaving = true
        problem = nil
        conflict = nil
        pageLibrary.clearActionProblem()
        let patch = PageUpdate(
            title: revision.item.title,
            summary: revision.item.summary,
            contentType: revision.item.contentType,
            content: revision.content
        )
        let record = await pageLibrary.update(
            id: current.item.id,
            patch,
            expectedVersion: current.item.version
        )
        guard generation == self.generation else {
            return false
        }
        isSaving = false
        if let record {
            restored = Restored(
                pageId: record.item.id,
                restoredVersion: revision.item.version,
                recordBefore: current,
                newVersion: record.item.version
            )
            problem = nil
            updateSessionIfMatching(record)
            pageLibrary.clearActionProblem()
            return true
        }
        let conflictSeen = pageLibrary.conflict != nil
        let libraryProblem = pageLibrary.actionProblem
        pageLibrary.clearActionProblem()
        if conflictSeen {
            problem = "This page changed somewhere else."
        } else if let libraryProblem, !libraryProblem.isEmpty {
            problem = libraryProblem
        } else {
            problem = "That didn't work. Try again."
        }
        return false
    }

    public func undoRestore() async {
        guard let restored, !isSaving else {
            return
        }
        let generation = self.generation
        isSaving = true
        problem = nil
        pageLibrary.clearActionProblem()
        let before = restored.recordBefore
        let patch = PageUpdate(
            title: before.item.title,
            summary: before.item.summary,
            contentType: before.item.contentType,
            content: before.content
        )
        let record = await pageLibrary.update(
            id: restored.pageId,
            patch,
            expectedVersion: restored.newVersion
        )
        guard generation == self.generation else {
            return
        }
        isSaving = false
        if let record {
            self.restored = nil
            problem = nil
            updateSessionIfMatching(record)
            pageLibrary.clearActionProblem()
            return
        }
        let conflictSeen = pageLibrary.conflict != nil
        let libraryProblem = pageLibrary.actionProblem
        pageLibrary.clearActionProblem()
        if conflictSeen {
            problem = Self.undoConflictText
        } else if let libraryProblem, !libraryProblem.isEmpty {
            problem = libraryProblem
        } else {
            problem = "That didn't work. Try again."
        }
    }

    public func clearRestored() {
        restored = nil
        problem = nil
    }

    private enum UpdateOutcome {
        case saved(PageRecord)
        case conflictShown
        case failed
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func validationProblem() -> String? {
        let trimmed = trimmedTitle
        if trimmed.isEmpty {
            return "Give the page a title."
        }
        if title.count > Self.titleLimit {
            return "The title is too long. Use 200 characters or fewer."
        }
        if canEditContent && content.count > Self.contentLimit {
            return "The page is too long. Use 200,000 characters or fewer."
        }
        return nil
    }

    private func endEditing() {
        if let session {
            title = session.baseTitle
            content = session.baseContent
        }
        session = nil
        isEditing = false
        isSaving = false
        problem = nil
        conflict = nil
    }

    /// The owner typed on while the save was running: what they typed is still unsaved.
    private func keepTyping(after record: PageRecord) {
        session = Session(
            pageId: record.item.id,
            baseTitle: record.item.title,
            baseContent: record.content,
            baseVersion: record.item.version,
            contentType: record.item.contentType
        )
        isSaving = false
        problem = nil
        conflict = nil
    }

    private func finishSaved(_ record: PageRecord) {
        if session != nil {
            session = Session(
                pageId: record.item.id,
                baseTitle: record.item.title,
                baseContent: record.content,
                baseVersion: record.item.version,
                contentType: record.item.contentType
            )
        }
        title = record.item.title
        content = record.content
        isEditing = false
        isSaving = false
        problem = nil
        conflict = nil
    }

    private func updateSessionIfMatching(_ record: PageRecord) {
        guard let current = session, current.pageId == record.item.id else {
            return
        }
        session = Session(
            pageId: record.item.id,
            baseTitle: record.item.title,
            baseContent: record.content,
            baseVersion: record.item.version,
            contentType: record.item.contentType
        )
        title = record.item.title
        content = record.content
    }

    private func performUpdate(
        _ patch: PageUpdate,
        pageId: String,
        expectedVersion: Int,
        savedTitle: String,
        savedContent: String,
        generation: Int
    ) async -> UpdateOutcome {
        let record = await pageLibrary.update(
            id: pageId,
            patch,
            expectedVersion: expectedVersion
        )
        guard generation == self.generation else {
            return .failed
        }
        if let record {
            return .saved(record)
        }
        if let libraryConflict = pageLibrary.conflict {
            guard let latest = libraryConflict.latest else {
                conflict = nil
                problem = Self.conflictUnreadableText
                return .failed
            }
            let alreadySaved = latest.item.title == savedTitle
                && latest.content == savedContent
            if alreadySaved {
                pageLibrary.clearActionProblem()
                return .saved(latest)
            }
            let revision = await pageLibrary.revision(
                pageId: latest.id,
                version: latest.item.version
            )
            guard generation == self.generation else {
                return .failed
            }
            conflict = Conflict(latest: latest, author: revision?.item.author)
            problem = nil
            return .conflictShown
        }
        if let libraryProblem = pageLibrary.actionProblem, !libraryProblem.isEmpty {
            problem = libraryProblem
        } else {
            problem = "That didn't work. Try again."
        }
        conflict = nil
        return .failed
    }
}
