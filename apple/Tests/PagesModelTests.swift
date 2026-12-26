import Foundation
import Testing
@testable import TapsCore

@MainActor
struct PagesModelTests {
    private func makeModel(botId: String = "b1") -> (PagesModel, FakeTapsService) {
        let service = FakeTapsService()
        return (PagesModel(botId: botId, service: service), service)
    }

    @Test func loadPagesForBotWithLimit() async {
        let (model, service) = makeModel(botId: "b2")
        let first = fixturePageItem(id: "p1", botId: "b2", updated: 100)
        let second = fixturePageItem(id: "p2", botId: "b2", title: "Second", updated: 200)
        service.pageStore.setListHandler { _, _, _, _ in [second, first] }
        await model.load()
        #expect(service.pageStore.calls == [
            .listPages(botId: "b2", chatId: nil, query: nil, limit: 200),
        ])
        #expect(model.items == [second, first])
        #expect(model.documents.map(\.id) == ["p2", "p1"])
        #expect(model.hasLoaded)
        #expect(!model.isLoading)
        #expect(model.problem == nil)
        #expect(model.query.isEmpty)
    }

    @Test func searchTrimsSendsQueryAndClearsBlank() async {
        let (model, service) = makeModel()
        let item = fixturePageItem(title: "Report")
        service.pageStore.setListHandler { _, _, query, _ in
            query == "report" ? [item] : []
        }
        await model.search("  report \n")
        #expect(model.query == "report")
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: "report", limit: 200),
        ])
        #expect(model.items == [item])

        await model.search("report")
        #expect(service.pageStore.calls.count == 1)

        await model.search(" \n ")
        #expect(model.query.isEmpty)
        #expect(model.items.isEmpty)
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: "report", limit: 200),
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])
    }

    @Test func staleLoadSuccessChangesNothing() async {
        let (model, service) = makeModel()
        let oldGate = AsyncGate()
        let oldItem = fixturePageItem(id: "old", title: "Old")
        let newItem = fixturePageItem(id: "new", title: "New")
        service.pageStore.setListHandler { _, _, query, _ in
            if query == "old" {
                await oldGate.wait()
                return [oldItem]
            }
            return [newItem]
        }
        let oldTask = Task { await model.search("old") }
        await waitUntil { service.pageStore.calls.count == 1 && model.isLoading }
        await model.search("new")
        #expect(model.items == [newItem])
        #expect(model.problem == nil)
        #expect(!model.isLoading)

        oldGate.open()
        await oldTask.value
        #expect(model.items == [newItem])
        #expect(model.query == "new")
        #expect(model.problem == nil)
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
    }

    @Test func staleLoadFailureChangesNothing() async {
        let (model, service) = makeModel()
        let oldGate = AsyncGate()
        let newItem = fixturePageItem(id: "new", title: "New")
        service.pageStore.setListHandler { _, _, query, _ in
            if query == "old" {
                await oldGate.wait()
                throw TapsClientError.unreachable(.cannotConnectToHost)
            }
            return [newItem]
        }
        let oldTask = Task { await model.search("old") }
        await waitUntil { service.pageStore.calls.count == 1 && model.isLoading }
        await model.search("new")
        oldGate.open()
        await oldTask.value
        #expect(model.items == [newItem])
        #expect(model.query == "new")
        #expect(model.problem == nil)
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
    }

    @Test func staleLoadDoesNotClearNewerLoadingState() async {
        let (model, service) = makeModel()
        let oldGate = AsyncGate()
        let newGate = AsyncGate()
        service.pageStore.setListHandler { _, _, query, _ in
            if query == "first" {
                await oldGate.wait()
                return [fixturePageItem(id: "first")]
            }
            await newGate.wait()
            return [fixturePageItem(id: "second")]
        }
        let oldTask = Task { await model.search("first") }
        await waitUntil { service.pageStore.calls.count == 1 && model.isLoading }
        let newTask = Task { await model.search("second") }
        await waitUntil { service.pageStore.calls.count == 2 && model.isLoading }

        oldGate.open()
        await oldTask.value
        #expect(model.isLoading)
        #expect(model.items.isEmpty)
        #expect(model.problem == nil)

        newGate.open()
        await newTask.value
        #expect(!model.isLoading)
        #expect(model.items.map(\.id) == ["second"])
    }

    @Test func loadFailureKeepsItemsAndNextSuccessClearsProblem() async {
        let (model, service) = makeModel()
        let first = fixturePageItem(id: "p1")
        let second = fixturePageItem(id: "p2", title: "Second")
        service.pageStore.setListHandler { _, _, _, _ in [first] }
        await model.load()
        #expect(model.items == [first])
        #expect(model.problem == nil)

        service.pageStore.setListHandler { _, _, _, _ in
            throw TapsClientError.unreachable(.cannotConnectToHost)
        }
        await model.load()
        #expect(model.items == [first])
        #expect(model.problem == .cannotReach)
        #expect(model.hasLoaded)
        #expect(!model.isLoading)

        service.pageStore.setListHandler { _, _, _, _ in [second] }
        await model.load()
        #expect(model.items == [second])
        #expect(model.problem == nil)
        #expect(!model.isLoading)
    }

    @Test func cancelledLoadSetsNoProblem() async {
        let (model, service) = makeModel()
        let gate = AsyncGate()
        service.pageStore.setListHandler { _, _, _, _ in
            await gate.wait()
            return [fixturePageItem()]
        }
        let task = Task { await model.load() }
        await waitUntil { service.pageStore.calls.count == 1 && model.isLoading }
        task.cancel()
        gate.open()
        await task.value
        #expect(!model.isLoading)
        #expect(model.problem == nil)
        #expect(model.items.isEmpty)
        #expect(!model.hasLoaded)
    }

    @Test func loadDetailOpensPageAndDocumentUsesIt() async {
        let (model, service) = makeModel()
        let item1 = fixturePageItem(id: "p1", title: "List title", contentType: .markdown)
        let item2 = fixturePageItem(id: "p2", title: "Other", contentType: .jsonBlocks)
        service.pageStore.setListHandler { _, _, _, _ in [item1, item2] }
        await model.load()
        #expect(model.document(id: "p1") == PageDocument(item: item1))
        #expect(model.document(id: "missing") == nil)

        let record = fixturePageRecord(
            id: "p1",
            title: "Detail title",
            contentType: .markdown,
            content: "Body"
        )
        service.pageStore.setGetHandler { _ in record }
        await model.loadDetail(id: "p1")
        #expect(model.detail == record)
        #expect(!model.isLoadingDetail)
        #expect(model.detailProblem == nil)
        #expect(model.document(id: "p1") == PageDocument(record: record))
        #expect(model.document(id: "p1")?.title == "Detail title")
        #expect(model.items == [record.item, item2])

        let extra = fixturePageRecord(id: "p3", title: "Not listed", content: "Extra")
        service.pageStore.setGetHandler { _ in extra }
        await model.loadDetail(id: "p3")
        #expect(model.detail == extra)
        #expect(model.document(id: "p3") == PageDocument(record: extra))
        #expect(model.items == [record.item, item2])
    }

    @Test func loadDetailDropsOtherPageAndKeepsSamePageWhileLoading() async {
        let (model, service) = makeModel()
        let record1 = fixturePageRecord(id: "p1", content: "Old body")
        service.pageStore.setGetHandler { _ in record1 }
        await model.loadDetail(id: "p1")
        #expect(model.detail == record1)

        let sameGate = AsyncGate()
        let updated1 = fixturePageRecord(
            id: "p1",
            title: "Updated",
            version: 2,
            content: "New body"
        )
        service.pageStore.setGetHandler { _ in
            await sameGate.wait()
            return updated1
        }
        let sameTask = Task { await model.loadDetail(id: "p1") }
        await waitUntil { model.isLoadingDetail && service.pageStore.calls.count == 2 }
        #expect(model.detail == record1)
        sameGate.open()
        await sameTask.value
        #expect(model.detail == updated1)
        #expect(!model.isLoadingDetail)
        #expect(model.detailProblem == nil)

        let switchGate = AsyncGate()
        let record2 = fixturePageRecord(id: "p2", title: "Second", content: "Second body")
        service.pageStore.setGetHandler { _ in
            await switchGate.wait()
            return record2
        }
        let switchTask = Task { await model.loadDetail(id: "p2") }
        await waitUntil { model.isLoadingDetail && service.pageStore.calls.count == 3 }
        #expect(model.detail == nil)
        switchGate.open()
        await switchTask.value
        #expect(model.detail == record2)
        #expect(!model.isLoadingDetail)
        #expect(model.detailProblem == nil)
    }

    @Test func slowOldDetailIsIgnored() async {
        let (model, service) = makeModel()
        let item1 = fixturePageItem(id: "p1", title: "One")
        let item2 = fixturePageItem(id: "p2", title: "Two")
        service.pageStore.setListHandler { _, _, _, _ in [item1, item2] }
        await model.load()
        let gate = AsyncGate()
        let oldRecord = fixturePageRecord(id: "p1", title: "Old p1", content: "Old")
        let newRecord = fixturePageRecord(id: "p2", title: "New p2", content: "New")
        service.pageStore.setGetHandler { id in
            if id == "p1" {
                await gate.wait()
                return oldRecord
            }
            return newRecord
        }
        let oldTask = Task { await model.loadDetail(id: "p1") }
        await waitUntil { service.pageStore.calls.count == 2 && model.isLoadingDetail }
        await model.loadDetail(id: "p2")
        #expect(model.detail == newRecord)
        #expect(model.items == [item1, newRecord.item])

        gate.open()
        await oldTask.value
        #expect(model.detail == newRecord)
        #expect(model.items == [item1, newRecord.item])
        #expect(!model.isLoadingDetail)
        #expect(model.detailProblem == nil)
    }

    @Test func detailNotFoundRemovesPage() async {
        let (model, service) = makeModel()
        let item1 = fixturePageItem(id: "p1")
        let item2 = fixturePageItem(id: "p2", title: "Two")
        service.pageStore.setListHandler { _, _, _, _ in [item1, item2] }
        await model.load()
        let record1 = fixturePageRecord(id: "p1", content: "Body")
        service.pageStore.setGetHandler { _ in record1 }
        await model.loadDetail(id: "p1")
        #expect(model.detail == record1)

        service.pageStore.setGetHandler { _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        await model.loadDetail(id: "p1")
        #expect(model.detail == nil)
        #expect(model.detailProblem == nil)
        #expect(!model.isLoadingDetail)
        #expect(model.items == [item2])
        #expect(model.document(id: "p1") == nil)
    }

    @Test func detailFailureSetsProblemAndKeepsSamePage() async {
        let (model, service) = makeModel()
        let item1 = fixturePageItem(id: "p1")
        service.pageStore.setListHandler { _, _, _, _ in [item1] }
        await model.load()
        let record1 = fixturePageRecord(id: "p1", content: "Body")
        service.pageStore.setGetHandler { _ in record1 }
        await model.loadDetail(id: "p1")

        service.pageStore.setGetHandler { _ in
            throw TapsClientError.unreachable(.cannotConnectToHost)
        }
        await model.loadDetail(id: "p1")
        #expect(model.detail == record1)
        #expect(model.detailProblem == .cannotReach)
        #expect(!model.isLoadingDetail)
        #expect(model.items == [item1])
    }

    @Test func createTrimsTitleInsertsAndReloads() async {
        let (model, service) = makeModel()
        let created = fixturePageRecord(
            id: "p9",
            title: "New page",
            content: "  Body with spaces \n"
        )
        let reloadGate = AsyncGate()
        let existing = fixturePageItem(id: "p1", title: "Existing", updated: 300)
        service.pageStore.setCreateHandler { _ in created }
        service.pageStore.setListHandler { _, _, _, _ in
            await reloadGate.wait()
            return [created.item, existing]
        }
        let task = Task {
            await model.create(title: "  New page \n", content: "  Body with spaces \n")
        }
        await waitUntil { service.pageStore.calls.count == 2 && model.isLoading }
        #expect(model.items == [created.item])
        #expect(model.isWorking)

        reloadGate.open()
        let result = await task.value
        #expect(result == created)
        #expect(model.items == [created.item, existing])
        #expect(!model.isWorking)
        #expect(model.actionProblem == nil)
        #expect(model.conflict == nil)
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
        #expect(service.pageStore.calls == [
            .createPage(PageCreate(
                botId: "b1",
                title: "New page",
                content: "  Body with spaces \n"
            )),
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])
    }

    @Test func createWithBlankTitleSendsNothing() async {
        let (model, service) = makeModel()
        let result = await model.create(title: " \n\t ", content: "Body")
        #expect(result == nil)
        #expect(model.actionProblem == "Give the page a title.")
        #expect(service.pageStore.calls.isEmpty)
        #expect(!model.isWorking)
    }

    @Test func createFailureUsesServerMessageAndConnectionFallback() async {
        let (model, service) = makeModel()
        service.pageStore.setCreateHandler { _ in
            throw TapsClientError.server(
                status: 404,
                code: "not_found",
                message: "That bot no longer exists."
            )
        }
        let missing = await model.create(title: "Title", content: "Body")
        #expect(missing == nil)
        #expect(model.actionProblem == "That bot no longer exists.")

        service.pageStore.setCreateHandler { _ in
            throw TapsClientError.unreachable(.notConnectedToInternet)
        }
        let offline = await model.create(title: "Title", content: "Body")
        #expect(offline == nil)
        #expect(model.actionProblem == "You're offline. Taps will be here when you're back.")

        service.pageStore.setCreateHandler { _ in
            throw TapsClientError.server(status: 500, code: "internal_error", message: "  ")
        }
        let failed = await model.create(title: "Title", content: "Body")
        #expect(failed == nil)
        #expect(model.actionProblem == "The server had a problem. Try again in a moment.")
    }

    @Test func updateSuccessStoresRecordAndReloads() async {
        let (model, service) = makeModel()
        let original = fixturePageItem(id: "p1", title: "Original", version: 1)
        service.pageStore.setListHandler { _, _, _, _ in [original] }
        let originalRecord = fixturePageRecord(item: original, content: "Old body")
        service.pageStore.setGetHandler { _ in originalRecord }
        await model.load()
        await model.loadDetail(id: "p1")

        let updated = fixturePageRecord(
            id: "p1",
            title: "New",
            version: 2,
            content: "New body"
        )
        service.pageStore.setUpdateHandler { _, _ in updated }
        service.pageStore.setListHandler { _, _, _, _ in [updated.item] }
        let result = await model.update(
            id: "p1",
            PageUpdate(title: "New", content: "New body", expectedVersion: 99),
            expectedVersion: 1
        )
        #expect(result == updated)
        #expect(model.items == [updated.item])
        #expect(model.detail == updated)
        #expect(!model.isLoadingDetail)
        #expect(model.actionProblem == nil)
        #expect(model.conflict == nil)
        #expect(!model.isWorking)
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
            .getPage(id: "p1"),
            .updatePage(
                id: "p1",
                patch: PageUpdate(title: "New", content: "New body", expectedVersion: 1)
            ),
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])
    }

    @Test func updateAcceptedWhileCancelledIsApplied() async {
        let (model, service) = makeModel()
        let original = fixturePageItem(id: "p1", title: "Original", version: 1)
        service.pageStore.setListHandler { _, _, _, _ in [original] }
        await model.load()
        let gate = AsyncGate()
        let updated = fixturePageRecord(
            id: "p1",
            title: "Updated",
            version: 2,
            content: "New body"
        )
        service.pageStore.setUpdateHandler { _, _ in
            await gate.wait()
            return updated
        }
        service.pageStore.setListHandler { _, _, _, _ in [updated.item] }
        let task = Task {
            await model.update(id: "p1", PageUpdate(content: "New body"), expectedVersion: 1)
        }
        await waitUntil { service.pageStore.calls.count == 2 && model.isWorking }
        task.cancel()
        gate.open()
        let result = await task.value
        #expect(result == updated)
        #expect(model.items == [updated.item])
        #expect(model.actionProblem == nil)
        #expect(model.conflict == nil)
        #expect(!model.isWorking)
        #expect(!model.isLoading)
    }

    @Test func cancelledDetailSetsNoProblem() async {
        let (model, service) = makeModel()
        let item = fixturePageItem(id: "p1")
        service.pageStore.setListHandler { _, _, _, _ in [item] }
        await model.load()
        let gate = AsyncGate()
        let record = fixturePageRecord(id: "p1", content: "Body")
        service.pageStore.setGetHandler { _ in
            await gate.wait()
            return record
        }
        let task = Task { await model.loadDetail(id: "p1") }
        await waitUntil { service.pageStore.calls.count == 2 && model.isLoadingDetail }
        task.cancel()
        gate.open()
        await task.value
        #expect(!model.isLoadingDetail)
        #expect(model.detail == nil)
        #expect(model.detailProblem == nil)
    }

    @Test func updateConflictFetchesLatestWithoutRetrying() async {
        let (model, service) = makeModel()
        let original = fixturePageItem(id: "p1", title: "Original", version: 2)
        service.pageStore.setListHandler { _, _, _, _ in [original] }
        await model.load()
        let latest = fixturePageRecord(
            id: "p1",
            title: "Latest",
            version: 3,
            content: "Latest body"
        )
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(
                status: 409,
                code: "version_conflict",
                message: "The page is at version 3, not 2."
            )
        }
        service.pageStore.setGetHandler { _ in latest }
        let result = await model.update(
            id: "p1",
            PageUpdate(title: "Mine"),
            expectedVersion: 2
        )
        #expect(result == nil)
        #expect(model.conflict == PageConflict(
            pageId: "p1",
            expectedVersion: 2,
            latest: latest
        ))
        #expect(model.actionProblem == "The page is at version 3, not 2.")
        #expect(model.items == [latest.item])
        #expect(!model.isWorking)
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
            .updatePage(id: "p1", patch: PageUpdate(title: "Mine", expectedVersion: 2)),
            .getPage(id: "p1"),
        ])

        model.clearActionProblem()
        #expect(model.conflict == nil)
        #expect(model.actionProblem == nil)
    }

    @Test func updateConflictFetchFailureHasNoLatestAndFallsBackToMessage() async {
        let (model, service) = makeModel()
        let original = fixturePageItem(id: "p1", title: "Original", version: 2)
        service.pageStore.setListHandler { _, _, _, _ in [original] }
        await model.load()
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 409, code: "version_conflict", message: "   ")
        }
        service.pageStore.setGetHandler { _ in
            throw TapsClientError.unreachable(.cannotConnectToHost)
        }
        let result = await model.update(
            id: "p1",
            PageUpdate(title: "Mine"),
            expectedVersion: 2
        )
        #expect(result == nil)
        #expect(model.conflict == PageConflict(
            pageId: "p1",
            expectedVersion: 2,
            latest: nil
        ))
        #expect(model.actionProblem == "This page changed somewhere else.")
        #expect(model.items == [original])
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
            .updatePage(id: "p1", patch: PageUpdate(title: "Mine", expectedVersion: 2)),
            .getPage(id: "p1"),
        ])
    }

    @Test func updateConflictFetch404RemovesPage() async {
        let (model, service) = makeModel()
        let original = fixturePageItem(id: "p1", version: 2)
        service.pageStore.setListHandler { _, _, _, _ in [original] }
        await model.load()
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(
                status: 409,
                code: "version_conflict",
                message: "The page is at version 3, not 2."
            )
        }
        service.pageStore.setGetHandler { _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        let result = await model.update(
            id: "p1",
            PageUpdate(title: "Mine"),
            expectedVersion: 2
        )
        #expect(result == nil)
        #expect(model.items.isEmpty)
        #expect(model.conflict == PageConflict(
            pageId: "p1",
            expectedVersion: 2,
            latest: nil
        ))
        #expect(model.actionProblem == "The page is at version 3, not 2.")
    }

    @Test func update404RemovesPage() async {
        let (model, service) = makeModel()
        let first = fixturePageItem(id: "p1", version: 1)
        let second = fixturePageItem(id: "p2", title: "Second", version: 1)
        service.pageStore.setListHandler { _, _, _, _ in [first, second] }
        await model.load()
        let record = fixturePageRecord(item: first, content: "Body")
        service.pageStore.setGetHandler { _ in record }
        await model.loadDetail(id: "p1")
        service.pageStore.setUpdateHandler { _, _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        let result = await model.update(
            id: "p1",
            PageUpdate(title: "New"),
            expectedVersion: 1
        )
        #expect(result == nil)
        #expect(model.actionProblem == "That page no longer exists.")
        #expect(model.items == [second])
        #expect(model.detail == nil)
        #expect(model.document(id: "p1") == nil)
        #expect(model.conflict == nil)
        #expect(!model.isWorking)
    }

    @Test func updateValidatesBeforeSending() async {
        let (model, service) = makeModel()
        let empty = await model.update(id: "p1", PageUpdate(), expectedVersion: 1)
        #expect(empty == nil)
        #expect(model.actionProblem == "There is nothing to change.")
        #expect(service.pageStore.calls.isEmpty)

        let versionOnly = await model.update(
            id: "p1",
            PageUpdate(expectedVersion: 99),
            expectedVersion: 1
        )
        #expect(versionOnly == nil)
        #expect(model.actionProblem == "There is nothing to change.")

        let blankTitle = await model.update(
            id: "p1",
            PageUpdate(title: " \n "),
            expectedVersion: 1
        )
        #expect(blankTitle == nil)
        #expect(model.actionProblem == "Give the page a title.")
        #expect(service.pageStore.calls.isEmpty)
        #expect(!model.isWorking)
    }

    @Test func oldDetailFetchCannotOverwriteAnUpdate() async {
        let (model, service) = makeModel()
        let original = fixturePageItem(id: "p1", title: "Original", version: 1)
        service.pageStore.setListHandler { _, _, _, _ in [original] }
        await model.load()
        let detailGate = AsyncGate()
        let oldDetail = fixturePageRecord(item: original, content: "Old body")
        let updated = fixturePageRecord(
            id: "p1",
            title: "Updated",
            version: 2,
            content: "New body"
        )
        service.pageStore.setGetHandler { _ in
            await detailGate.wait()
            return oldDetail
        }
        let detailTask = Task { await model.loadDetail(id: "p1") }
        await waitUntil { service.pageStore.calls.count == 2 && model.isLoadingDetail }
        service.pageStore.setUpdateHandler { _, _ in updated }
        service.pageStore.setListHandler { _, _, _, _ in [updated.item] }
        let result = await model.update(
            id: "p1",
            PageUpdate(content: "New body"),
            expectedVersion: 1
        )
        #expect(result == updated)
        #expect(model.detail == updated)
        #expect(model.items == [updated.item])
        #expect(!model.isLoadingDetail)

        detailGate.open()
        await detailTask.value
        #expect(model.detail == updated)
        #expect(model.items == [updated.item])
        #expect(model.detailProblem == nil)
        #expect(!model.isLoadingDetail)
    }

    @Test func deleteSuccessRemovesPageAndClearsDetail() async {
        let (model, service) = makeModel()
        let first = fixturePageItem(id: "p1", version: 1)
        let second = fixturePageItem(id: "p2", title: "Second", version: 1)
        service.pageStore.setListHandler { _, _, _, _ in [first, second] }
        await model.load()
        let record = fixturePageRecord(item: first, content: "Body")
        service.pageStore.setGetHandler { _ in record }
        await model.loadDetail(id: "p1")
        service.pageStore.setDeleteHandler { _ in }
        service.pageStore.setListHandler { _, _, _, _ in [second] }
        let deleted = await model.delete(id: "p1")
        #expect(deleted)
        #expect(model.items == [second])
        #expect(model.detail == nil)
        #expect(model.document(id: "p1") == nil)
        #expect(model.actionProblem == nil)
        #expect(model.conflict == nil)
        #expect(!model.isWorking)
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
            .getPage(id: "p1"),
            .deletePage(id: "p1"),
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])
    }

    @Test func delete404RemovesPageAndOtherFailureSetsMessage() async {
        let (model, service) = makeModel()
        let first = fixturePageItem(id: "p1", version: 1)
        let second = fixturePageItem(id: "p2", title: "Second", version: 1)
        service.pageStore.setListHandler { _, _, _, _ in [first, second] }
        await model.load()
        service.pageStore.setDeleteHandler { _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        let missing = await model.delete(id: "p1")
        #expect(!missing)
        #expect(model.items == [second])
        #expect(model.actionProblem == "That page no longer exists.")
        #expect(!model.isWorking)

        service.pageStore.setDeleteHandler { _ in
            throw TapsClientError.server(status: 500, code: "internal_error", message: "Busy now.")
        }
        let failed = await model.delete(id: "p2")
        #expect(!failed)
        #expect(model.items == [second])
        #expect(model.actionProblem == "Busy now.")
    }

    @Test func isWorkingBlocksASecondChange() async {
        let (model, service) = makeModel()
        let gate = AsyncGate()
        let created = fixturePageRecord(id: "p1", title: "New", content: "Body")
        service.pageStore.setCreateHandler { _ in
            await gate.wait()
            return created
        }
        service.pageStore.setListHandler { _, _, _, _ in [created.item] }
        let firstTask = Task {
            await model.create(title: "New", content: "Body")
        }
        await waitUntil { model.isWorking && service.pageStore.calls.count == 1 }
        let secondCreate = await model.create(title: "Other", content: "Other")
        let secondUpdate = await model.update(
            id: "p1",
            PageUpdate(title: "Other"),
            expectedVersion: 1
        )
        let secondDelete = await model.delete(id: "p1")
        #expect(secondCreate == nil)
        #expect(secondUpdate == nil)
        #expect(!secondDelete)
        #expect(service.pageStore.calls.count == 1)
        #expect(model.actionProblem == nil)

        gate.open()
        let firstResult = await firstTask.value
        #expect(firstResult == created)
        #expect(!model.isWorking)
        #expect(model.items == [created.item])
        #expect(service.pageStore.calls == [
            .createPage(PageCreate(botId: "b1", title: "New", content: "Body")),
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])
    }

    @Test func revisionsLoadFirstAndOlderPages() async {
        let (model, service) = makeModel()
        let firstPage = (0..<50).map { index in
            fixturePageRevisionItem(
                pageId: "p1",
                version: 100 - index,
                title: "Version \(100 - index)"
            )
        }
        let olderPage = [
            fixturePageRevisionItem(pageId: "p1", version: 50, title: "Version 50"),
            fixturePageRevisionItem(pageId: "p1", version: 49, title: "Version 49"),
        ]
        service.pageStore.setListRevisionsHandler { _, _, before in
            if before != nil {
                return olderPage
            }
            return firstPage
        }
        await model.loadOlderRevisions()
        #expect(service.pageStore.calls.isEmpty)

        await model.loadRevisions(pageId: "p1")
        #expect(model.revisions == firstPage)
        #expect(model.hasMoreRevisions)
        #expect(!model.isLoadingRevisions)
        #expect(model.revisionsProblem == nil)
        #expect(service.pageStore.calls == [
            .listPageRevisions(pageId: "p1", limit: 50, before: nil),
        ])

        await model.loadOlderRevisions()
        #expect(model.revisions == firstPage + olderPage)
        #expect(!model.hasMoreRevisions)
        #expect(!model.isLoadingRevisions)
        #expect(model.revisionsProblem == nil)
        #expect(service.pageStore.calls == [
            .listPageRevisions(pageId: "p1", limit: 50, before: nil),
            .listPageRevisions(pageId: "p1", limit: 50, before: 51),
        ])

        await model.loadOlderRevisions()
        #expect(service.pageStore.calls.count == 2)
    }

    @Test func staleRevisionPageIsIgnored() async {
        let (model, service) = makeModel()
        let gate = AsyncGate()
        let p1Revisions = [fixturePageRevisionItem(pageId: "p1", version: 5)]
        let p2Revisions = [fixturePageRevisionItem(pageId: "p2", version: 2)]
        service.pageStore.setListRevisionsHandler { pageId, _, _ in
            if pageId == "p1" {
                await gate.wait()
                return p1Revisions
            }
            return p2Revisions
        }
        let oldTask = Task { await model.loadRevisions(pageId: "p1") }
        await waitUntil { service.pageStore.calls.count == 1 && model.isLoadingRevisions }
        await model.loadRevisions(pageId: "p2")
        #expect(model.revisions == p2Revisions)
        #expect(!model.isLoadingRevisions)

        gate.open()
        await oldTask.value
        #expect(model.revisions == p2Revisions)
        #expect(!model.isLoadingRevisions)
        #expect(model.revisionsProblem == nil)
        #expect(!model.hasMoreRevisions)
    }

    @Test func versionFetchAndRevisionErrors() async {
        let (model, service) = makeModel()
        let revision = fixturePageRevision(pageId: "p1", version: 3, content: "Body")
        service.pageStore.setGetRevisionHandler { _, _ in revision }
        let fetched = await model.revision(pageId: "p1", version: 3)
        #expect(fetched == revision)
        #expect(model.revisionsProblem == nil)
        #expect(service.pageStore.calls == [
            .getPageRevision(pageId: "p1", version: 3),
        ])

        service.pageStore.setGetRevisionHandler { _, _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        let missing = await model.revision(pageId: "p1", version: 9)
        #expect(missing == nil)
        #expect(model.revisionsProblem == "That version no longer exists.")

        service.pageStore.setGetRevisionHandler { _, _ in
            throw TapsClientError.server(status: 500, code: "internal_error", message: "Busy now.")
        }
        let failed = await model.revision(pageId: "p1", version: 3)
        #expect(failed == nil)
        #expect(model.revisionsProblem == "Busy now.")

        service.pageStore.setGetRevisionHandler { _, _ in revision }
        let cleared = await model.revision(pageId: "p1", version: 3)
        #expect(cleared == revision)
        #expect(model.revisionsProblem == nil)
    }

    @Test func revisionListErrorsAndOlderRetry() async {
        let (model, service) = makeModel()
        service.pageStore.setListRevisionsHandler { _, _, _ in
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        await model.loadRevisions(pageId: "p1")
        #expect(model.revisionsProblem == "That page no longer exists.")
        #expect(model.revisions.isEmpty)
        #expect(!model.isLoadingRevisions)
        #expect(!model.hasMoreRevisions)

        let firstPage = (0..<50).map { index in
            fixturePageRevisionItem(pageId: "p1", version: 100 - index)
        }
        let olderPage = [fixturePageRevisionItem(pageId: "p1", version: 50)]
        service.pageStore.setListRevisionsHandler { _, _, before in
            if before != nil {
                throw TapsClientError.unreachable(.cannotConnectToHost)
            }
            return firstPage
        }
        await model.loadRevisions(pageId: "p1")
        #expect(model.revisions == firstPage)
        #expect(model.hasMoreRevisions)
        #expect(model.revisionsProblem == nil)

        await model.loadOlderRevisions()
        #expect(model.revisions == firstPage)
        #expect(model.hasMoreRevisions)
        #expect(model.revisionsProblem == "Can't reach the server. Check that it is running and that this device is on the same network.")
        #expect(!model.isLoadingRevisions)

        service.pageStore.setListRevisionsHandler { _, _, before in
            if before != nil {
                return olderPage
            }
            return firstPage
        }
        await model.loadOlderRevisions()
        #expect(model.revisions == firstPage + olderPage)
        #expect(!model.hasMoreRevisions)
        #expect(model.revisionsProblem == nil)
    }
}
