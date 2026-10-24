import Foundation
import Observation
import SwiftData
import SQLite3

enum ServerConfig {
    static let imageBaseUrl = "https://example.invalid"
}

// Control network completion while exercising the real AppState and SQLite store.
@MainActor
final class ComicClient {
    static let shared = ComicClient()
    private(set) var requestCount = 0
    private(set) var requestKinds: [String] = []
    private(set) var lastWatermark: Date?
    private(set) var lastMaximumID: Int?
    private var pending: CheckedContinuation<[Comic], Error>?
    private var waiter: CheckedContinuation<Void, Never>?

    func section(_ section: HomeSection, day: Int, page: Int) async throws -> ComicPage {
        fatalError("Inject a test page")
    }

    func fetchAllComics() async throws -> [Comic] {
        requestKinds.append("full")
        return try await fetchCatalog()
    }

    func fetchComicChanges(updatedSince: Date, afterID: Int) async throws -> [Comic] {
        requestKinds.append("incremental")
        lastWatermark = updatedSince
        lastMaximumID = afterID
        return try await fetchCatalog()
    }

    private func fetchCatalog() async throws -> [Comic] {
        requestCount += 1
        return try await withCheckedThrowingContinuation {
            pending = $0
            waiter?.resume()
            waiter = nil
        }
    }

    func waitForRequest() async {
        if pending == nil {
            await withCheckedContinuation { waiter = $0 }
        }
    }

    func finish(_ result: Result<[Comic], Error>) {
        let request = pending!
        pending = nil
        request.resume(with: result)
    }
}

@MainActor
final class ControlledPages {
    struct Request {
        let query: String
        let page: Int
        let completion: CheckedContinuation<ComicPage, Error>
        func finish(_ result: Result<ComicPage, Error>) { completion.resume(with: result) }
    }
    var requestCount = 0
    private var requests: [Request] = []
    private var waiter: CheckedContinuation<Request, Never>?

    func fetch(_ query: String, _ page: Int) async throws -> ComicPage {
        requestCount += 1
        return try await withCheckedThrowingContinuation { continuation in
            let request = Request(query: query, page: page, completion: continuation)
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: request)
            } else {
                requests.append(request)
            }
        }
    }

    func next() async -> Request {
        if !requests.isEmpty { return requests.removeFirst() }
        return await withCheckedContinuation { waiter = $0 }
    }
}

@main
@MainActor
struct SearchIndexRegressionTests {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-index-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }

        try await firstSyncNotifiesSearch(directory: directory)
        try await failedSyncCanRetry(directory: directory)
        try await cachedIndexSurvivesFailure(directory: directory)
        try await emptyCatalogFinishesLoading(directory: directory)
        try await cancelledRefreshKeepsIndex(directory: directory)
        try await offlineSearchCoversAllFields(directory: directory)
        await datedSectionsKeepPagesAndRejectStaleResults()
        try await incrementalUpdatesReplaceRowsAndAdvanceMetadata(directory: directory)
        try await incrementalFailurePreservesAllState(directory: directory)
        try await legacyMetadataAndWeeklyRebuild(directory: directory)
        try await incrementalTransactionRollsBack(directory: directory)
    }

    static func firstSyncNotifiesSearch(directory: URL) async throws {
        let app = try makeApp(databaseURL: directory.appendingPathComponent("first.sqlite"))
        let before = try await app.searchComics(query: "Adventure")
        precondition(before.isEmpty && !app.hasSearchIndex)

        let refresh = Task { await app.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        precondition(app.isRefreshingSearchIndex && !app.hasSearchIndex)

        let requestCount = ComicClient.shared.requestCount
        await app.refreshSearchIndexIfNeeded()
        precondition(ComicClient.shared.requestCount == requestCount)

        // SearchView observes this timestamp as part of its task identity.
        let (updates, continuation) = AsyncStream<Void>.makeStream()
        withObservationTracking {
            _ = app.searchStatus?.lastSyncAt
        } onChange: {
            continuation.yield(())
            continuation.finish()
        }

        ComicClient.shared.finish(.success([sampleComic]))
        await refresh.value
        for await _ in updates { break }

        let after = try await app.searchComics(query: "Adventure")
        precondition(after.map(\.id) == [sampleComic.id])
        precondition(app.hasSearchIndex && !app.isRefreshingSearchIndex)
        precondition(app.searchIndexError == nil)
        print("PASS: first sync notifies observers and makes the unchanged query searchable")
        print("PASS: overlapping startup refreshes share one network request")

        await app.refreshSearchIndexIfNeeded()
        precondition(ComicClient.shared.requestCount == requestCount)
        print("PASS: a fresh local index does not require another download")
    }

    static func failedSyncCanRetry(directory: URL) async throws {
        let app = try makeApp(databaseURL: directory.appendingPathComponent("retry.sqlite"))
        let first = Task { await app.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        ComicClient.shared.finish(.failure(URLError(.notConnectedToInternet)))
        await first.value
        precondition(!app.hasSearchIndex && app.searchIndexError != nil)
        precondition(!app.isRefreshingSearchIndex)

        let retry = Task { await app.refreshSearchIndexIfNeeded(force: true) }
        await ComicClient.shared.waitForRequest()
        precondition(app.isRefreshingSearchIndex && app.searchIndexError == nil)
        ComicClient.shared.finish(.success([sampleComic]))
        await retry.value
        let results = try await app.searchComics(query: "Adventure")
        precondition(app.hasSearchIndex && results.count == 1)
        print("PASS: a failed first sync exposes an error and retry restores search")
    }

    static func cachedIndexSurvivesFailure(directory: URL) async throws {
        let store = ComicSearchStore(databaseURL: directory.appendingPathComponent("cached.sqlite"))
        let savedStatus = try await store.replaceIndex(with: [sampleComic])
        let app = try makeApp(store: store)

        let refresh = Task { await app.refreshSearchIndexIfNeeded(force: true) }
        await ComicClient.shared.waitForRequest()
        let during = try await app.searchComics(query: "Adventure")
        precondition(app.hasSearchIndex && during.count == 1)
        ComicClient.shared.finish(.failure(URLError(.timedOut)))
        await refresh.value

        let after = try await app.searchComics(query: "Adventure")
        precondition(app.hasSearchIndex && after.count == 1 && app.searchIndexError != nil)
        precondition(app.searchStatus?.lastSyncAt == savedStatus.lastSyncAt)
        print("PASS: a failed background update preserves searchable local data")
    }

    static func emptyCatalogFinishesLoading(directory: URL) async throws {
        let app = try makeApp(databaseURL: directory.appendingPathComponent("empty.sqlite"))
        let refresh = Task { await app.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        ComicClient.shared.finish(.success([]))
        await refresh.value
        precondition(app.hasSearchIndex && !app.isRefreshingSearchIndex)
        precondition(app.searchStatus?.comicCount == 0 && app.searchIndexError == nil)
        let requestCount = ComicClient.shared.requestCount
        await app.refreshSearchIndexIfNeeded()
        precondition(ComicClient.shared.requestCount == requestCount)
        print("PASS: a successfully downloaded empty catalog finishes loading and respects the 12-hour refresh interval")
    }

    static func cancelledRefreshKeepsIndex(directory: URL) async throws {
        let store = ComicSearchStore(databaseURL: directory.appendingPathComponent("cancelled.sqlite"))
        let saved = try await store.replaceIndex(with: [sampleComic])
        let app = try makeApp(store: store)
        let refresh = Task { await app.refreshSearchIndexIfNeeded(force: true) }
        await ComicClient.shared.waitForRequest()
        refresh.cancel()
        ComicClient.shared.finish(.success([comic(99)]))
        await refresh.value
        let results = try await app.searchComics(query: "Adventure")
        precondition(results.map(\.id) == [42])
        precondition(app.searchStatus?.lastSyncAt == saved.lastSyncAt)
        precondition(!app.isRefreshingSearchIndex && app.searchIndexError == nil)

        let networkCancellation = Task { await app.refreshSearchIndexIfNeeded(force: true) }
        await ComicClient.shared.waitForRequest()
        networkCancellation.cancel()
        ComicClient.shared.finish(.failure(URLError(.cancelled)))
        await networkCancellation.value
        let afterNetworkCancellation = try await app.searchComics(query: "Adventure")
        precondition(afterNetworkCancellation.map(\.id) == [42])
        precondition(app.searchStatus?.lastSyncAt == saved.lastSyncAt)
        precondition(!app.isRefreshingSearchIndex && app.searchIndexError == nil)

        let cancelledWrite = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.replaceIndex(with: [comic(99)])
        }
        do {
            _ = try await cancelledWrite.value
            preconditionFailure("Cancelled writes must not replace the index")
        } catch is CancellationError {}
        let after = try await store.status()
        precondition(after.lastSyncAt == saved.lastSyncAt && after.comicCount == 1)
        print("PASS: task cancellation, network cancellation errors, and cancelled SQLite writes preserve the index and timestamp")
    }

    static func offlineSearchCoversAllFields(directory: URL) async throws {
        let databaseURL = directory.appendingPathComponent("offline.sqlite")
        let store = ComicSearchStore(databaseURL: databaseURL)
        let savedComic = Comic(
            id: 123, title: "UniqueAdventure", image: "", cover: "", description: "SynopsisNeedle",
            author: "NavigatorAuthor", keyword: "CozyKeyword", follow: 0, view: 0,
            updateTime: transTime(from: "2026-10-20 00:00:00"), isOver: false, score: 9)
        let savedStatus = try await store.replaceIndex(with: [savedComic])
        let reopened = ComicSearchStore(databaseURL: databaseURL)
        let app = try makeApp(store: reopened)
        let requestCount = ComicClient.shared.requestCount
        await app.refreshSearchIndexIfNeeded()
        for query in ["UniqueAdventure", "SynopsisNeedle", "NavigatorAuthor", "CozyKeyword"] {
            let results = try await app.searchComics(query: query)
            precondition(results.map(\.id) == [123])
        }
        precondition(ComicClient.shared.requestCount == requestCount)
        precondition(app.searchStatus?.lastSyncAt == savedStatus.lastSyncAt)
        print("PASS: reopened SQLite index searches titles, descriptions, authors, and keywords without a network request")
    }

    static func datedSectionsKeepPagesAndRejectStaleResults() async {
        let network = ControlledPages()
        let fetcher = ConditionComicFetcher(section: .newComics) { day, page in
            try await network.fetch(String(day), page)
        }
        let today = Task { await fetcher.load(day: 0) }
        let old = await network.next()
        let yesterday = Task { await fetcher.load(day: 1) }
        let current = await network.next()
        precondition(current.query == "1" && current.page == 1)
        current.finish(.success(page([2], last: false)))
        await yesterday.value
        old.finish(.success(page([1], last: true)))
        await today.value
        precondition(fetcher.comics.map(\.id) == [2] && !fetcher.isFinished)

        let more = Task { await fetcher.loadMore() }
        let second = await network.next()
        precondition(second.query == "1" && second.page == 2)
        second.finish(.success(page([3], last: true)))
        await more.value
        await fetcher.load(day: 1)
        precondition(fetcher.comics.map(\.id) == [2, 3] && network.requestCount == 3)
        print("PASS: date changes reset pagination, reject stale pages, and preserve loaded pages on return")
    }

    static func page(_ ids: [Int], last: Bool) -> ComicPage {
        ComicPage(list: ids.map(comic), lastPage: last)
    }

    static func comic(_ id: Int) -> Comic {
        Comic(
            id: id, title: "Sample Adventure \(id)", image: "", cover: "", description: "",
            author: "Test", keyword: "", follow: 0, view: 0, updateTime: transTime(from: "2026-10-20 00:00:00"),
            isOver: false, score: 0)
    }

    static func incrementalUpdatesReplaceRowsAndAdvanceMetadata(directory: URL) async throws {
        let url = directory.appendingPathComponent("incremental.sqlite")
        let store = ComicSearchStore(databaseURL: url)
        _ = try await store.replaceIndex(with: [indexedComic(10, "OldTitle", "2026-10-20"), indexedComic(20, "Untouched", "2026-10-21")])
        try setMetadata("last_sync_at", value: String(Date().addingTimeInterval(-13 * 3600).timeIntervalSince1970), in: url)
        let before = try await store.status()
        let app = try makeApp(store: store)
        let refresh = Task { await app.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        precondition(ComicClient.shared.requestKinds.last == "incremental")
        precondition(ComicClient.shared.lastWatermark == before.sourceUpdatedAt && ComicClient.shared.lastMaximumID == 20)
        ComicClient.shared.finish(.success([
            indexedComic(10, "UpdatedTitle", "2026-10-22"), indexedComic(21, "NewOldDate", "2026-10-01")]))
        await refresh.value
        let after = try await store.status()
        precondition(after.comicCount == 3 && after.maximumComicID == 21)
        precondition(after.sourceUpdatedAt == transTime(from: "2026-10-22"))
        precondition(after.lastFullSyncAt == before.lastFullSyncAt && after.lastSyncAt! > before.lastSyncAt!)
        let outdated = try await app.searchComics(query: "OldTitle")
        let updated = try await app.searchComics(query: "UpdatedTitle")
        let added = try await app.searchComics(query: "NewOldDate")
        precondition(outdated.isEmpty && updated.map(\.id) == [10] && added.map(\.id) == [21])

        try setMetadata("last_sync_at", value: String(Date().addingTimeInterval(-13 * 3600).timeIntervalSince1970), in: url)
        let noChanges = Task { await app.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        ComicClient.shared.finish(.success([]))
        await noChanges.value
        let unchanged = try await store.status()
        precondition(unchanged.comicCount == 3 && unchanged.sourceUpdatedAt == after.sourceUpdatedAt)
        precondition(unchanged.maximumComicID == after.maximumComicID && unchanged.lastFullSyncAt == after.lastFullSyncAt)
        precondition(unchanged.lastSyncAt! >= after.lastSyncAt!)
        print("PASS: incremental upsert adds books, replaces existing FTS rows, preserves unchanged books and full-sync time, and handles no changes")
    }

    static func incrementalFailurePreservesAllState(directory: URL) async throws {
        let url = directory.appendingPathComponent("incremental-failure.sqlite")
        let store = ComicSearchStore(databaseURL: url)
        _ = try await store.replaceIndex(with: [sampleComic])
        try setMetadata("last_sync_at", value: String(Date().addingTimeInterval(-13 * 3600).timeIntervalSince1970), in: url)
        let before = try await store.status()
        let app = try makeApp(store: store)
        for cancelled in [false, true] {
            let refresh = Task { await app.refreshSearchIndexIfNeeded() }
            await ComicClient.shared.waitForRequest()
            precondition(ComicClient.shared.requestKinds.last == "incremental")
            if cancelled { refresh.cancel() }
            ComicClient.shared.finish(.failure(URLError(cancelled ? .cancelled : .timedOut)))
            await refresh.value
            let after = try await store.status()
            assertSameStatus(before, after)
            precondition(!app.isRefreshingSearchIndex)
            precondition((app.searchIndexError == nil) == cancelled)
        }
        let results = try await store.search(query: "Adventure")
        precondition(results.map(\.id) == [42])
        print("PASS: failed and cancelled incremental downloads preserve rows, both timestamps, and both watermarks")
    }

    static func legacyMetadataAndWeeklyRebuild(directory: URL) async throws {
        let url = directory.appendingPathComponent("legacy-upgrade.sqlite")
        let store = ComicSearchStore(databaseURL: url)
        _ = try await store.replaceIndex(with: [sampleComic])
        try setMetadata("last_full_sync_at", value: nil, in: url)
        let app = try makeApp(store: store)
        let upgrade = Task { await app.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        precondition(ComicClient.shared.requestKinds.last == "full")
        let stillSearchable = try await app.searchComics(query: "Adventure")
        precondition(stillSearchable.count == 1)
        ComicClient.shared.finish(.success([sampleComic, indexedComic(50, "RemovedNextWeek", "2026-10-21")]))
        await upgrade.value
        let upgraded = try await store.status()
        precondition(upgraded.lastFullSyncAt != nil && upgraded.comicCount == 2)

        let container = try ModelContainer(
            for: StoredComic.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        container.mainContext.insert(StoredComic(
            from: indexedComic(50, "RemovedNextWeek", "2026-10-21"), lastReadChapterIndex: 4,
            chapterCount: 10, isCollected: true))
        let weeklyApp = AppState(
            storedComicStore: StoredComicStore(context: container.mainContext), comicSearchStore: store,
            defaults: UserDefaults(suiteName: "weekly-search-tests-\(UUID())")!)
        try setMetadata("last_full_sync_at", value: String(Date().addingTimeInterval(-8 * 86400).timeIntervalSince1970), in: url)
        let weekly = Task { await weeklyApp.refreshSearchIndexIfNeeded() }
        await ComicClient.shared.waitForRequest()
        precondition(ComicClient.shared.requestKinds.last == "full")
        ComicClient.shared.finish(.success([sampleComic]))
        await weekly.value
        let removed = try await store.search(query: "RemovedNextWeek")
        precondition(removed.isEmpty)
        let favorites = try container.mainContext.fetch(FetchDescriptor<StoredComic>())
        precondition(favorites.count == 1 && favorites[0].id == 50 && favorites[0].lastReadChapterIndex == 4)
        precondition(weeklyApp.searchStatus!.lastFullSyncAt! >= upgraded.lastFullSyncAt!)

        let forced = Task { await weeklyApp.refreshSearchIndexIfNeeded(force: true) }
        await ComicClient.shared.waitForRequest()
        precondition(ComicClient.shared.requestKinds.last == "full")
        ComicClient.shared.finish(.success([sampleComic]))
        await forced.value
        print("PASS: old databases initialize incrementally needed metadata without blocking local search; weekly and manual full rebuilds remove stale index rows without touching favorites")
    }

    static func incrementalTransactionRollsBack(directory: URL) async throws {
        let url = directory.appendingPathComponent("transaction-rollback.sqlite")
        let store = ComicSearchStore(databaseURL: url)
        let before = try await store.replaceIndex(with: [sampleComic])
        var database: OpaquePointer?
        precondition(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        precondition(sqlite3_exec(database, """
            CREATE TRIGGER reject_sync_metadata BEFORE UPDATE ON search_metadata
            WHEN NEW.key = 'last_sync_at'
            BEGIN SELECT RAISE(ABORT, 'simulated metadata write failure'); END;
            """, nil, nil, nil) == SQLITE_OK)
        do {
            _ = try await store.upsertIndex(with: [indexedComic(42, "Changed", "2026-10-23"), indexedComic(99, "Added", "2026-10-23")])
            preconditionFailure("An aborted transaction must not publish partial changes")
        } catch {}
        let after = try await store.status()
        assertSameStatus(before, after)
        let original = try await store.search(query: "Adventure")
        let added = try await store.search(query: "Added")
        precondition(original.map(\.id) == [42] && added.isEmpty)
        print("PASS: SQLite failure after row updates rolls back every row and metadata change")
    }

    static func indexedComic(_ id: Int, _ title: String, _ date: String) -> Comic {
        Comic(id: id, title: title, image: "", cover: "", description: "", author: "", keyword: "",
              follow: 0, view: 0, updateTime: transTime(from: date), isOver: false, score: 9)
    }

    static func assertSameStatus(_ lhs: SearchStatus, _ rhs: SearchStatus) {
        precondition(lhs.comicCount == rhs.comicCount && lhs.lastSyncAt == rhs.lastSyncAt)
        precondition(lhs.lastFullSyncAt == rhs.lastFullSyncAt && lhs.sourceUpdatedAt == rhs.sourceUpdatedAt)
        precondition(lhs.maximumComicID == rhs.maximumComicID)
    }

    static func setMetadata(_ key: String, value: String?, in url: URL) throws {
        var database: OpaquePointer?
        precondition(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let sql = value == nil ? "DELETE FROM search_metadata WHERE key = ?;" : "UPDATE search_metadata SET value = ? WHERE key = ?;"
        precondition(sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let value {
            precondition(sqlite3_bind_text(statement, 1, value, -1, transient) == SQLITE_OK)
            precondition(sqlite3_bind_text(statement, 2, key, -1, transient) == SQLITE_OK)
        } else {
            precondition(sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK)
        }
        precondition(sqlite3_step(statement) == SQLITE_DONE)
    }

    static func makeApp(databaseURL: URL) throws -> AppState {
        try makeApp(store: ComicSearchStore(databaseURL: databaseURL))
    }

    static func makeApp(store: ComicSearchStore) throws -> AppState {
        let container = try ModelContainer(
            for: StoredComic.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return AppState(
            storedComicStore: StoredComicStore(context: container.mainContext),
            comicSearchStore: store,
            defaults: UserDefaults(suiteName: "search-index-tests-\(UUID())")!
        )
    }

    static var sampleComic: Comic {
        Comic(
            id: 42, title: "Sample Adventure", image: "", cover: "", description: "",
            author: "Test", keyword: "", follow: 0, view: 0, updateTime: transTime(from: "2026-10-20 00:00:00"),
            isOver: false, score: 0)
    }
}
