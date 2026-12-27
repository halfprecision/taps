import Foundation
import Synchronization
import Testing
@testable import TapsCore

@MainActor
struct PageEditorTests {
    private func makeEditor(
        record: PageRecord = fixturePageRecord(
            id: "p1",
            title: "Original",
            version: 1,
            content: "Old body"
        )
    ) -> (PageEditor, PagesModel, FakeTapsService) {
        let service = FakeTapsService()
        let library = PagesModel(botId: "b1", service: service)
        service.pageStore.setPages([record])
        return (PageEditor(pageLibrary: library), library, service)
    }

    private func updateCalls(_ service: FakeTapsService) -> [PageCall] {
        service.pageStore.calls.filter { call in
            if case .updatePage = call {
                return true
            }
            return false
        }
    }

    @Test func saveSendsOnlyChangedFieldsAndEndsEditing() async {
        let record = fixturePageRecord(
            id: "p1",
            title: "Original",
            version: 1,
            content: "Old body"
        )
        let (editor, _, service) = makeEditor(record: record)
        editor.begin(record)
        #expect(editor.isEditing)
        #expect(editor.session?.pageId == "p1")
        #expect(editor.session?.baseVersion == 1)
        #expect(editor.canEditContent)
        #expect(!editor.hasChanges)
        #expect(!editor.canSave)

        editor.title = "  New title  "
        #expect(editor.hasChanges)
        #expect(editor.canSave)
        let saved = await editor.save()
        #expect(saved)
        #expect(!editor.isEditing)
        #expect(editor.title == "New title")
        #expect(editor.content == "Old body")
        #expect(editor.canEditContent)
        #expect(editor.problem == nil)
        #expect(updateCalls(service) == [
            .updatePage(
                id: "p1",
                patch: PageUpdate(title: "New title", expectedVersion: 1)
            ),
        ])

        let second = fixturePageRecord(
            id: "p1",
            title: "New title",
            version: 2,
            content: "Old body"
        )
        editor.begin(second)
        editor.content = "New body"
        let savedContent = await editor.save()
        #expect(savedContent)
        #expect(updateCalls(service).last == .updatePage(
            id: "p1",
            patch: PageUpdate(content: "New body", expectedVersion: 2)
        ))
    }

    @Test func saveWithNoChangesJustEndsEditing() async {
        let record = fixturePageRecord(id: "p1", title: "Original", content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        editor.begin(record)
        editor.title = "  Original  "
        #expect(!editor.hasChanges)
        let result = await editor.save()
        #expect(result)
        #expect(!editor.isEditing)
        #expect(updateCalls(service).isEmpty)
    }

    @Test func nonMarkdownPageNeverSendsContent() async {
        let record = fixturePageRecord(
            id: "p1",
            title: "Data",
            contentType: .jsonBlocks,
            content: "{\"a\":1}"
        )
        let (editor, _, service) = makeEditor(record: record)
        editor.begin(record)
        #expect(!editor.canEditContent)
        editor.content = "changed"
        #expect(!editor.hasChanges)
        editor.title = "New title"
        let saved = await editor.save()
        #expect(saved)
        #expect(updateCalls(service) == [
            .updatePage(
                id: "p1",
                patch: PageUpdate(title: "New title", expectedVersion: 1)
            ),
        ])
    }

    @Test func emptyTitleAndLimitsAreRejectedBeforeSending() async {
        let record = fixturePageRecord(id: "p1", title: "Original", content: "Body")
        let (editor, _, service) = makeEditor(record: record)

        editor.begin(record)
        editor.title = "   "
        let blankSaved = await editor.save()
        #expect(!blankSaved)
        #expect(editor.problem == "Give the page a title.")
        #expect(editor.isEditing)
        #expect(updateCalls(service).isEmpty)

        editor.begin(record)
        editor.title = String(repeating: "a", count: 201)
        let longTitleSaved = await editor.save()
        #expect(!longTitleSaved)
        #expect(editor.problem != nil)
        #expect(editor.isEditing)
        #expect(updateCalls(service).isEmpty)

        editor.begin(record)
        editor.content = String(repeating: "b", count: 200_001)
        let longContentSaved = await editor.save()
        #expect(!longContentSaved)
        #expect(editor.problem != nil)
        #expect(editor.isEditing)
        #expect(updateCalls(service).isEmpty)
    }

    @Test func saveFailureKeepsTextAndShowsProblem() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 500, code: "internal", message: "Busy now.")
        }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(!saved)
        #expect(editor.isEditing)
        #expect(editor.title == "Mine")
        #expect(editor.content == "My body")
        #expect(editor.problem == "Busy now.")
        #expect(!editor.isSaving)
    }

    @Test func save404KeepsEditorOpenWithText() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        editor.begin(record)
        editor.title = "Mine"
        let saved = await editor.save()
        #expect(!saved)
        #expect(editor.isEditing)
        #expect(editor.title == "Mine")
        #expect(editor.problem == "That page no longer exists.")
    }

    @Test func conflictLoadsLatestAuthorAndKeepsText() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let latest = fixturePageRecord(id: "p1", title: "Theirs", version: 3, content: "Their body")
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
        }
        service.pageStore.setGetHandler { _ in latest }
        service.pageStore.setGetRevisionHandler { _, version in
            fixturePageRevision(
                pageId: "p1",
                version: version,
                title: "Theirs",
                author: .assistant,
                content: "Their body"
            )
        }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(!saved)
        #expect(editor.isEditing)
        #expect(editor.title == "Mine")
        #expect(editor.content == "My body")
        #expect(editor.conflict == PageEditor.Conflict(latest: latest, author: .assistant))
        #expect(editor.problem == nil)
        #expect(service.pageStore.calls.contains(.getPageRevision(pageId: "p1", version: 3)))

        editor.dismissConflict()
        #expect(editor.conflict == nil)
        #expect(editor.isEditing)
        #expect(editor.isSaving == false)
    }

    @Test func lostAnswerWithSameTitleAndContentCountsAsSaved() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let latest = fixturePageRecord(id: "p1", title: "Mine", version: 4, content: "My body")
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
        }
        service.pageStore.setGetHandler { _ in latest }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(saved)
        #expect(!editor.isEditing)
        #expect(editor.conflict == nil)
        #expect(editor.title == "Mine")
        #expect(editor.content == "My body")
        #expect(!service.pageStore.calls.contains { call in
            if case .getPageRevision = call {
                return true
            }
            return false
        })
    }

    @Test func unreadableConflictShowsSpecificProblem() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
        }
        service.pageStore.setGetHandler { _ in
            throw TapsClientError.unreachable(.cannotConnectToHost)
        }
        editor.begin(record)
        editor.title = "Mine"
        let saved = await editor.save()
        #expect(!saved)
        #expect(editor.isEditing)
        #expect(editor.title == "Mine")
        #expect(editor.conflict == nil)
        #expect(editor.problem == "This page changed somewhere else, and the newer version could not be read. Your text is still here. Try again.")
    }

    @Test func keepMineSendsFullFieldsAndNewExpectedVersion() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let latest = fixturePageRecord(id: "p1", title: "Theirs", version: 3, content: "Their body")
        let savedRecord = fixturePageRecord(id: "p1", title: "Mine", version: 4, content: "My body")
        service.pageStore.setUpdateHandler { _, patch in
            if patch.expectedVersion == 1 {
                throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
            }
            return savedRecord
        }
        service.pageStore.setGetHandler { _ in latest }
        service.pageStore.setGetRevisionHandler { _, _ in
            fixturePageRevision(pageId: "p1", version: 3, author: .assistant, content: "Their body")
        }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(!saved)
        #expect(editor.conflict?.latest == latest)

        let kept = await editor.keepMine()
        #expect(kept)
        #expect(!editor.isEditing)
        #expect(editor.conflict == nil)
        #expect(editor.title == "Mine")
        #expect(editor.content == "My body")
        #expect(updateCalls(service).last == .updatePage(
            id: "p1",
            patch: PageUpdate(title: "Mine", content: "My body", expectedVersion: 3)
        ))
    }

    @Test func keepMineTwiceShowsTheNewConflict() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let firstLatest = fixturePageRecord(id: "p1", title: "Theirs", version: 3, content: "Their body")
        let secondLatest = fixturePageRecord(id: "p1", title: "Newer", version: 5, content: "Newer body")
        let finalRecord = fixturePageRecord(id: "p1", title: "Mine", version: 6, content: "My body")
        service.pageStore.setUpdateHandler { _, patch in
            if patch.expectedVersion == 1 {
                throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
            }
            if patch.expectedVersion == 3 {
                throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
            }
            return finalRecord
        }
        let getCount = Mutex(0)
        service.pageStore.setGetHandler { _ in
            let index = getCount.withLock { value -> Int in
                let current = value
                value += 1
                return current
            }
            return index == 0 ? firstLatest : secondLatest
        }
        service.pageStore.setGetRevisionHandler { _, version in
            fixturePageRevision(
                pageId: "p1",
                version: version,
                author: version == 5 ? .user : .assistant
            )
        }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(!saved)
        #expect(editor.conflict?.latest == firstLatest)
        #expect(editor.conflict?.author == .assistant)

        let firstKeep = await editor.keepMine()
        #expect(!firstKeep)
        #expect(editor.isEditing)
        #expect(editor.conflict?.latest == secondLatest)
        #expect(editor.conflict?.author == .user)
        #expect(editor.title == "Mine")
        #expect(editor.content == "My body")

        let secondKeep = await editor.keepMine()
        #expect(secondKeep)
        #expect(!editor.isEditing)
        #expect(updateCalls(service).last == .updatePage(
            id: "p1",
            patch: PageUpdate(title: "Mine", content: "My body", expectedVersion: 5)
        ))
    }

    @Test func useTheirsSavesMineThenTheirsWithVersions() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let latest = fixturePageRecord(id: "p1", title: "Theirs", version: 3, content: "Their body")
        let mineSaved = fixturePageRecord(id: "p1", title: "Mine", version: 4, content: "My body")
        let theirsSaved = fixturePageRecord(id: "p1", title: "Theirs", version: 5, content: "Their body")
        service.pageStore.setUpdateHandler { _, patch in
            switch patch.expectedVersion {
            case 1:
                throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
            case 3:
                return mineSaved
            default:
                return theirsSaved
            }
        }
        service.pageStore.setGetHandler { _ in latest }
        service.pageStore.setGetRevisionHandler { _, _ in
            fixturePageRevision(pageId: "p1", version: 3, author: .assistant)
        }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(!saved)

        let used = await editor.useTheirs()
        #expect(used)
        #expect(!editor.isEditing)
        #expect(editor.conflict == nil)
        #expect(editor.title == "Theirs")
        #expect(editor.content == "Their body")
        let updates = updateCalls(service)
        #expect(Array(updates.suffix(2)) == [
            .updatePage(
                id: "p1",
                patch: PageUpdate(title: "Mine", content: "My body", expectedVersion: 3)
            ),
            .updatePage(
                id: "p1",
                patch: PageUpdate(title: "Theirs", content: "Their body", expectedVersion: 4)
            ),
        ])
    }

    @Test func useTheirsSecondStepFailureKeepsMineSavedAndEditing() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let latest = fixturePageRecord(id: "p1", title: "Theirs", version: 3, content: "Their body")
        let mineSaved = fixturePageRecord(id: "p1", title: "Mine", version: 4, content: "My body")
        service.pageStore.setUpdateHandler { _, patch in
            if patch.expectedVersion == 1 {
                throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
            }
            if patch.expectedVersion == 3 {
                return mineSaved
            }
            throw TapsClientError.server(status: 500, code: "internal", message: "Busy now.")
        }
        service.pageStore.setGetHandler { _ in latest }
        service.pageStore.setGetRevisionHandler { _, _ in
            fixturePageRevision(pageId: "p1", version: 3, author: .assistant)
        }
        editor.begin(record)
        editor.title = "Mine"
        editor.content = "My body"
        let saved = await editor.save()
        #expect(!saved)

        let used = await editor.useTheirs()
        #expect(!used)
        #expect(editor.isEditing)
        #expect(editor.conflict == nil)
        #expect(editor.title == "Mine")
        #expect(editor.content == "My body")
        #expect(editor.session?.baseVersion == 4)
        #expect(editor.session?.baseTitle == "Mine")
        #expect(editor.session?.baseContent == "My body")
        #expect(editor.problem == "Your text was saved, but the other version could not be put back. You can restore it in the version history.")
        #expect(!editor.hasChanges)
    }

    @Test func restoreAndUndoRestoreUseHistoryVersions() async {
        let current = fixturePageRecord(
            id: "p1",
            title: "Current",
            summary: "Current summary",
            version: 2,
            content: "Current body"
        )
        let (editor, _, service) = makeEditor(record: current)
        let revision = fixturePageRevision(
            pageId: "p1",
            version: 1,
            title: "Old",
            summary: "Old summary",
            contentType: .markdown,
            author: .user,
            content: "Old body"
        )
        let restored = await editor.restore(revision, current: current)
        #expect(restored)
        #expect(editor.restored == PageEditor.Restored(
            pageId: "p1",
            restoredVersion: 1,
            recordBefore: current,
            newVersion: 3
        ))
        #expect(updateCalls(service).last == .updatePage(
            id: "p1",
            patch: PageUpdate(
                title: "Old",
                summary: "Old summary",
                contentType: .markdown,
                content: "Old body",
                expectedVersion: 2
            )
        ))
        #expect(service.pageStore.calls.contains { call in
            if case .updatePage(_, let patch) = call {
                return patch.expectedVersion == 2
            }
            return false
        })

        await editor.undoRestore()
        #expect(editor.restored == nil)
        #expect(editor.problem == nil)
        #expect(updateCalls(service).last == .updatePage(
            id: "p1",
            patch: PageUpdate(
                title: "Current",
                summary: "Current summary",
                contentType: .markdown,
                content: "Current body",
                expectedVersion: 3
            )
        ))
    }

    @Test func undoRestoreConflictKeepsBannerAndSetsProblem() async {
        let current = fixturePageRecord(id: "p1", title: "Current", version: 2, content: "Current body")
        let (editor, _, service) = makeEditor(record: current)
        let revision = fixturePageRevision(
            pageId: "p1",
            version: 1,
            title: "Old",
            summary: "Old summary",
            author: .user,
            content: "Old body"
        )
        let restored = await editor.restore(revision, current: current)
        #expect(restored)
        let latest = fixturePageRecord(id: "p1", title: "Elsewhere", version: 4, content: "Elsewhere")
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 409, code: "version_conflict", message: "Conflict.")
        }
        service.pageStore.setGetHandler { _ in latest }
        await editor.undoRestore()
        #expect(editor.restored != nil)
        #expect(editor.problem == "This page has changed since. Use the version history instead.")

        editor.clearRestored()
        #expect(editor.restored == nil)
        #expect(editor.problem == nil)
    }

    @Test func staleAnswerForOlderSessionDoesNotChangeNewerSession() async {
        let first = fixturePageRecord(id: "p1", title: "One", version: 1, content: "First body")
        let second = fixturePageRecord(id: "p2", title: "Two", version: 2, content: "Second body")
        let (editor, _, service) = makeEditor(record: first)
        let gate = AsyncGate()
        let staleSaved = fixturePageRecord(id: "p1", title: "One changed", version: 2, content: "First body")
        service.pageStore.setUpdateHandler { _, _ in
            await gate.wait()
            return staleSaved
        }
        editor.begin(first)
        editor.title = "One changed"
        let saveTask = Task { await editor.save() }
        await waitUntil { editor.isSaving && updateCalls(service).count == 1 }

        editor.begin(second)
        #expect(editor.session?.pageId == "p2")
        #expect(editor.title == "Two")
        #expect(editor.content == "Second body")
        #expect(editor.isEditing)

        gate.open()
        let result = await saveTask.value
        #expect(!result)
        #expect(editor.session?.pageId == "p2")
        #expect(editor.title == "Two")
        #expect(editor.content == "Second body")
        #expect(editor.isEditing)
        #expect(editor.conflict == nil)
        #expect(editor.problem == nil)
    }

    @Test func textTypedWhileSavingStaysUnsavedInsteadOfGettingLost() async {
        let record = fixturePageRecord(id: "p1", title: "Original", version: 1, content: "Body")
        let (editor, _, service) = makeEditor(record: record)
        let gate = AsyncGate()
        let savedRecord = fixturePageRecord(id: "p1", title: "Original", version: 2, content: "Body one")
        service.pageStore.setUpdateHandler { _, _ in
            await gate.wait()
            return savedRecord
        }
        editor.begin(record)
        editor.content = "Body one"
        let saveTask = Task { await editor.save() }
        await waitUntil { editor.isSaving && updateCalls(service).count == 1 }
        editor.content = "Body one two"
        gate.open()

        let finished = await saveTask.value
        #expect(!finished)
        #expect(editor.isEditing)
        #expect(!editor.isSaving)
        #expect(editor.content == "Body one two")
        #expect(editor.session?.baseVersion == 2)
        #expect(editor.canSave)
    }
}
