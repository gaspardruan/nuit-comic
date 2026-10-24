import Foundation

enum ServerConfig {
    static let imageBaseUrl = "https://images.example/public"
}

enum TestHTTPMethod { case get, post }

extension ChapterCache {
    static let shared = ChapterCache(readData: { _ in nil }, writeData: { _, _ in })
}

// Exercise the production cache encoding with an isolated storage backend.
final class ChapterCacheStorage {
    var data: [Int: Data] = [:]
    func makeCache() -> ChapterCache {
        ChapterCache(readData: { self.data[$0] }, writeData: { self.data[$0] = $1 })
    }
}

// Capture requests while compiling the app's client, fetchers, and decoders unchanged.
@MainActor
final class ApiClient {
    static let shared = ApiClient()
    var response: (String, TestHTTPMethod, [String: Any]?) async throws -> Data = { _, _, _ in
        fatalError("Install an API response fixture")
    }
    func request<T: Decodable>(
        _ path: String, method: TestHTTPMethod = .get,
        parameters: [String: Any]? = nil
    ) async throws -> T {
        let data = try await response(path, method, parameters)
        try validateAPIResponse(data)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

@main
@MainActor
struct APIContractRegressionTests {
    static func main() async throws {
        try mixedNumbersAndURLs()
        try changedComicMetadataHasValueSemantics()
        try homeAndResponseShapes()
        try businessErrorsAndEmptyPages()
        try await clientRoutesAndPagination()
        try await completeCatalogPagination()
        try await catalogFailuresAndCancellation()
        try await incrementalFeedsAndEqualTimeBoundaries()
        try await incrementalOrderingAndFailureChecks()
        await repeatedChapterPagesStop()
        try await chapterCacheRefreshAndFallback()
        try await chapterCacheCancellationAndInvalidData()
        try await homeSecondaryFailure()
        try await homeReappearanceAndRefresh()
        if CommandLine.arguments.count > 1 {
            try liveFixtures(URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        if CommandLine.arguments.count > 2 {
            try await liveCatalog(URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        if CommandLine.arguments.count > 3 {
            try await liveIncremental(
                URL(fileURLWithPath: CommandLine.arguments[3]),
                catalogDirectory: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
    }

    static func mixedNumbersAndURLs() throws {
        let comic = try decode(Comic.self, comicJSON())
        precondition(comic.id == 42 && comic.follow == 12 && comic.view == 4_000_000_000)
        precondition(comic.isOver && comic.score == 9.75)
        precondition(comic.image == "https://cdn.example/cover.webp" && comic.cover.isEmpty)
        precondition(comic.updateTime.timeIntervalSince1970 == 1_761_235_200)

        var legacy = comicJSON()
        legacy["id"] = "42"
        legacy["mark"] = "12"
        legacy["view"] = "4000000000"
        legacy["mhstatus"] = "1"
        legacy["pingfen"] = 9.75
        legacy["image"] = "/bookimages/42/cover.webp"
        legacy["cover"] = NSNull()
        let old = try decode(Comic.self, legacy)
        precondition(old.image == "https://images.example/public/bookimages/42/cover.webp")
        precondition(old.score == comic.score && old.cover.isEmpty)
        precondition(imageURL("//cdn.example/a.jpg") == "https://cdn.example/a.jpg")
        precondition(imageURL("  /bookimages/1/a.jpg  ") == "https://images.example/public/bookimages/1/a.jpg")
        precondition(imageURL(" ").isEmpty)
        var invalid = comicJSON()
        invalid["id"] = "invalid"
        expectFailure { _ = try decode(Comic.self, invalid) }
        invalid["id"] = NSNull()
        expectFailure { _ = try decode(Comic.self, invalid) }
        print("PASS: mixed numeric fields, empty covers, absolute and relative images, invalid IDs, and server timezone")
    }

    static func changedComicMetadataHasValueSemantics() throws {
        let original = try decode(Comic.self, comicJSON())
        let identical = try decode(Comic.self, comicJSON())
        var titleJSON = comicJSON()
        titleJSON["title"] = "Updated title"
        let changedTitle = try decode(Comic.self, titleJSON)
        var imageJSON = comicJSON()
        imageJSON["cover"] = "https://cdn.example/updated-cover.webp"
        let changedCover = try decode(Comic.self, imageJSON)
        precondition(original.id == changedTitle.id && original.id == changedCover.id)
        precondition(original == identical && [original] == [identical])
        precondition(original != changedTitle && original != changedCover)
        precondition([original] != [changedTitle] && [original] != [changedCover])
        precondition(Set([original, identical, changedTitle, changedCover]).count == 3)
        print("PASS: same-ID metadata changes remain distinct values and result arrays while list identity stays stable")
    }

    static func homeAndResponseShapes() throws {
        let wrapper = try decode(HomeComicResponseWrapper.self, homeJSON())
        precondition(wrapper.data.mzsx.count == 1)
        precondition(wrapper.data.top.count == 1 && wrapper.data.rmtj.count == 1)
        let missingSections = try decode(HomeComicResponseWrapper.self, ["data": ["mzsx": [comicJSON()]]])
        precondition(missingSections.data.mzsx.count == 1)
        precondition(missingSections.data.top.isEmpty && missingSections.data.rmtj.isEmpty)
        let emptySections = try decode(HomeComicResponseWrapper.self, ["data": ["mzsx": NSNull()]])
        precondition(emptySections.data.mzsx.isEmpty && emptySections.data.top.isEmpty && emptySections.data.rmtj.isEmpty)
        expectFailure {
            _ = try decode(HomeComicResponseWrapper.self, ["data": ["mzsx": "invalid"]])
        }
        let chapter = try decode(Chapter.self, chapterJSON(1))
        precondition(chapter.id == 1 && chapter.imageList == [
            "https://images.example/public/pages/1.jpg", "https://cdn.example/page2.jpg"])
        let page = try decode(ComicPageResponse.self, [
            "succ": 1, "result": ["list": [comicJSON()], "lastPage": false]])
        precondition(!page.result.lastPage && page.result.list.count == 1)
        print("PASS: new homepage sections, chapter images, and paginated list shapes decode correctly")
    }

    static func businessErrorsAndEmptyPages() throws {
        let empty = try data(["succ": 0, "msg": "No entries", "result": ["list": [], "lastPage": true]])
        try validateAPIResponse(empty)
        let page = try JSONDecoder().decode(ComicPageResponse.self, from: empty)
        precondition(page.result.list.isEmpty && page.result.lastPage)
        let failure = try data(["code": 403, "msg": "Sign in required", "data": ["list": [], "lastPage": true]])
        do {
            try validateAPIResponse(failure)
            fatalError("A business error must not become an empty successful page")
        } catch let error as APIResponseError {
            precondition(error.message == "Sign in required")
        }
        let failedDirectory = try data(["succ": 0, "msg": "Unavailable"])
        expectFailure { try validateAPIResponse(failedDirectory) }
        expectFailure { try validateAPIResponse(Data("<html>Bad gateway</html>".utf8)) }
        print("PASS: legal empty dated lists succeed; business errors and HTML error responses fail")
    }

    static func clientRoutesAndPagination() async throws {
        var directoryPages: [Int] = []
        ApiClient.shared.response = { path, method, parameters in
            precondition(method == .get)
            switch path {
            case "/chapterList.html":
                let parameter = parameters?["tp"] as! String
                let pieces = parameter.split(separator: "-").map(String.init)
                precondition(pieces[0] == "42" && pieces[1] == "1" && pieces[3] == "1000")
                let page = Int(pieces[2])!
                directoryPages.append(page)
                let ids = page == 1 ? Array(1...1000) : [1001]
                return try data(["succ": 1, "result": ["list": ids.map(chapterJSON), "lastPage": page == 2]])
            case "/getpage.html":
                precondition(parameters?["tp"] as? String == "6-recommend-3")
                return try data(["succ": 0, "result": ["list": [], "lastPage": true]])
            case "/rank.html":
                precondition(parameters?["type"] as? Int == 1 && parameters?["page"] as? Int == 2)
                return try data(["succ": 1, "result": ["most_clicks": [comicJSON()]], "lastPage": true])
            default: fatalError("Unexpected route \(path)")
            }
        }
        let fetcher = ChapterFetcher()
        await fetcher.fetch(comicID: 42)
        precondition(fetcher.errorMessage == nil && fetcher.chapters.map(\.id) == Array(1...1001))
        precondition(directoryPages == [1, 2] && !fetcher.isLoading)
        _ = try await ComicClient.shared.section(.recommendedComics, day: 6, page: 3)
        let rank = try await ComicClient.shared.section(.rankedComics, day: 0, page: 2)
        precondition(rank.list.count == 1 && rank.lastPage)

        ApiClient.shared.response = { _, _, _ in try data(["succ": 0, "msg": "No access"]) }
        let failed = ChapterFetcher()
        await failed.fetch(comicID: 42)
        precondition(failed.chapters.isEmpty && failed.errorMessage != nil && !failed.isLoading)
        print("PASS: production request routes, ascending 1,001-chapter pagination, rank pages, and directory errors")
    }

    static func completeCatalogPagination() async throws {
        for serverCap in [30, 7] {
            var starts: [Int] = []
            let catalog = (1...65).reversed().map { id -> [String: Any] in
                var comic = comicJSON()
                comic["id"] = id
                return comic
            }
            ApiClient.shared.response = { path, method, parameters in
                precondition(path == "/getbook.html" && method == .post)
                precondition(parameters?["limit"] as? Int == 30 && parameters?["type"] as? Int == 1)
                precondition(parameters?["order"] as? String == "id desc")
                let start = parameters?["start"] as! Int
                starts.append(start)
                let list = Array(catalog.dropFirst(start).prefix(serverCap))
                return try data(["code": 200, "data": list])
            }
            let downloaded = try await ComicClient.shared.fetchAllComics()
            precondition(downloaded.map(\.id) == Array((1...65).reversed()))
            precondition(starts.last == 65)
            if serverCap == 30 { precondition(starts == [0, 30, 60, 65]) }
        }
        var overlapStarts: [Int] = []
        ApiClient.shared.response = { _, _, parameters in
            let start = parameters?["start"] as! Int
            overlapStarts.append(start)
            let ids = start == 0 ? [5, 4, 3] : (start == 3 ? [3, 2, 1] : [])
            let list = ids.map { id -> [String: Any] in
                var comic = comicJSON()
                comic["id"] = id
                return comic
            }
            return try data(["code": 200, "data": list])
        }
        let deduplicated = try await ComicClient.shared.fetchAllComics()
        precondition(deduplicated.map(\.id) == [5, 4, 3, 2, 1] && overlapStarts == [0, 3, 6])
        print("PASS: complete catalog synchronization follows 30-item and smaller server caps, preserving raw offsets and deduplicating overlaps")
    }

    static func catalogFailuresAndCancellation() async throws {
        var calls = 0
        ApiClient.shared.response = { _, _, _ in
            calls += 1
            precondition(calls <= 2)
            return try data(["code": 200, "data": [comicJSON()]])
        }
        do {
            _ = try await ComicClient.shared.fetchAllComics()
            preconditionFailure("A repeated catalog must fail instead of looping or publishing an incomplete index")
        } catch is APIResponseError {}
        precondition(calls == 2)

        calls = 0
        ApiClient.shared.response = { _, _, _ in
            calls += 1
            if calls == 2 { throw URLError(.timedOut) }
            return try data(["code": 200, "data": [comicJSON()]])
        }
        do {
            _ = try await ComicClient.shared.fetchAllComics()
            preconditionFailure("A partial download must not be returned as a complete catalog")
        } catch is URLError {}
        precondition(calls == 2)

        calls = 0
        var pending: CheckedContinuation<Data, Error>?
        let (requested, requestSignal) = AsyncStream<Void>.makeStream()
        ApiClient.shared.response = { _, _, _ in
            calls += 1
            if calls == 1 { return try data(["code": 200, "data": [comicJSON()]]) }
            return try await withCheckedThrowingContinuation {
                pending = $0
                requestSignal.yield(())
                requestSignal.finish()
            }
        }
        let download = Task { try await ComicClient.shared.fetchAllComics() }
        for await _ in requested { break }
        download.cancel()
        pending!.resume(returning: try data(["code": 200, "data": []]))
        do {
            _ = try await download.value
            preconditionFailure("A cancelled download must not publish any catalog")
        } catch is CancellationError {}
        precondition(calls == 2)
        print("PASS: repeated pages, later failures, and cancellation cannot return a partial catalog")
    }

    static func incrementalFeedsAndEqualTimeBoundaries() async throws {
        let watermark = transTime(from: "2026-10-22 12:00:00")
        var paths: [String] = []
        ApiClient.shared.response = { path, method, parameters in
            paths.append(path)
            if path == "/cate.html" {
                precondition(method == .get)
                let page = parameters?["tp"] as! String
                if page == "1--2-0-1" {
                    return try categoryPage([
                        datedComic(10, "2026-10-23 12:00:00", title: "Newer copy"),
                        datedComic(5, "2026-10-22 12:00:00")], last: false)
                }
                precondition(page == "1--2-0-2")
                return try categoryPage([
                    datedComic(4, "2026-10-22 12:00:00"), datedComic(3, "2026-10-21 12:00:00")], last: false)
            }
            precondition(path == "/getbook.html" && method == .post && parameters?["start"] as? Int == 0)
            return try data(["code": 200, "data": [
                datedComic(10, "2026-10-20 12:00:00", title: "Older copy"),
                datedComic(9, "2026-10-19 12:00:00"), datedComic(5, "2026-10-22 12:00:00")]])
        }
        let changes = try await ComicClient.shared.fetchComicChanges(updatedSince: watermark, afterID: 5)
        precondition(changes.map(\.id) == [10, 9, 5, 4])
        precondition(changes[0].title == "Newer copy")
        precondition(changes[1].updateTime < watermark)
        precondition(paths == ["/cate.html", "/cate.html", "/getbook.html"])

        ApiClient.shared.response = { path, _, _ in
            if path == "/cate.html" { return try categoryPage([], last: true) }
            return try data(["code": 200, "data": [datedComic(5, "2026-10-20 12:00:00")]])
        }
        let unchanged = try await ComicClient.shared.fetchComicChanges(updatedSince: watermark, afterID: 5)
        precondition(unchanged.isEmpty)
        print("PASS: incremental scans include equal timestamps across pages, catch newer IDs with old dates, merge duplicate IDs by newest metadata, and stop on unchanged feeds")
    }

    static func incrementalOrderingAndFailureChecks() async throws {
        let watermark = transTime(from: "2026-10-22 12:00:00")
        for scenario in ["time-order", "time-cross-page", "repeated-final", "invalid-date", "id-order", "id-cross-page"] {
            var categoryRequests = 0
            var idRequests = 0
            ApiClient.shared.response = { path, _, _ in
                if path == "/cate.html" {
                    categoryRequests += 1
                    switch scenario {
                    case "time-order":
                        return try categoryPage([datedComic(1, "2026-10-21"), datedComic(2, "2026-10-23")], last: true)
                    case "time-cross-page":
                        return try categoryPage([datedComic(categoryRequests, categoryRequests == 1 ? "2026-10-23" : "2026-10-24")], last: false)
                    case "repeated-final":
                        precondition(categoryRequests <= 2)
                        return try categoryPage([datedComic(1, "2026-10-23")], last: categoryRequests == 2)
                    case "invalid-date": return try categoryPage([datedComic(1, "invalid")], last: true)
                    default: return try categoryPage([], last: true)
                    }
                }
                idRequests += 1
                if scenario == "id-order" {
                    return try data(["code": 200, "data": [datedComic(5, "2026-10-23"), datedComic(6, "2026-10-23")]])
                }
                precondition(scenario == "id-cross-page" && idRequests <= 2)
                return try data(["code": 200, "data": [datedComic(idRequests == 1 ? 9 : 10, "2026-10-23")]])
            }
            do {
                _ = try await ComicClient.shared.fetchComicChanges(updatedSince: watermark, afterID: 5)
                preconditionFailure("Invalid incremental feed was accepted: \(scenario)")
            } catch is APIResponseError {}
        }
        ApiClient.shared.response = { path, _, _ in
            if path == "/cate.html" { return try categoryPage([datedComic(2, "2026-10-23")], last: true) }
            throw URLError(.timedOut)
        }
        do {
            _ = try await ComicClient.shared.fetchComicChanges(updatedSince: watermark, afterID: 5)
            preconditionFailure("One successful feed must not mask a failed second feed")
        } catch is URLError {}
        print("PASS: incremental scans reject invalid dates, unordered whole pages and page boundaries, repeated terminal pages, and failed second feeds")
    }

    static func categoryPage(_ comics: [[String: Any]], last: Bool) throws -> Data {
        try data(["succ": 1, "result": ["list": comics, "lastPage": last]])
    }

    static func datedComic(_ id: Int, _ date: String, title: String = "Sample") -> [String: Any] {
        var comic = comicJSON()
        comic["id"] = id
        comic["update_time"] = date
        comic["title"] = title
        return comic
    }

    static func repeatedChapterPagesStop() async {
        var calls = 0
        ApiClient.shared.response = { _, _, _ in
            calls += 1
            precondition(calls <= 2)
            return try data(["succ": 1, "result": ["list": [chapterJSON(1)], "lastPage": false]])
        }
        let fetcher = ChapterFetcher()
        await fetcher.fetch(comicID: 42)
        precondition(calls == 2 && fetcher.chapters.isEmpty && fetcher.errorMessage != nil)
        precondition(!fetcher.isLoading)
        print("PASS: repeated nonterminal chapter pages fail without duplicates or an unbounded download")
    }

    static func homeSecondaryFailure() async throws {
        ApiClient.shared.response = { path, method, parameters in
            if path == "/getJphc.html" {
                precondition(method == .post && parameters?["limit"] as? Int == 6)
                throw URLError(.timedOut)
            }
            precondition(path == "/home.html")
            return try data(homeJSON())
        }
        let fetcher = HomeComicFetcher()
        await fetcher.fetchAll()
        precondition(fetcher.homeComic?.newComics.count == 1)
        precondition(fetcher.homeComic?.popularComics.isEmpty == true && !fetcher.isLoading)
        print("PASS: one optional featured request does not prevent the remaining homepage from loading")
    }

    static func homeReappearanceAndRefresh() async throws {
        var requests: [String: Int] = [:]
        ApiClient.shared.response = { path, _, _ in
            requests[path, default: 0] += 1
            if path == "/getJphc.html" {
                var comic = comicJSON()
                comic["id"] = 100 + requests[path]!
                return try data(["code": 200, "data": [comic]])
            }
            precondition(path == "/home.html")
            return try data(homeJSON())
        }
        let fetcher = HomeComicFetcher()
        await fetcher.loadIfNeeded()
        precondition(fetcher.homeComic?.popularComics.first?.id == 101)
        await fetcher.loadIfNeeded()
        await fetcher.loadIfNeeded()
        precondition(requests == ["/home.html": 1, "/getJphc.html": 1])
        precondition(fetcher.homeComic?.popularComics.first?.id == 101)

        await fetcher.fetchAll()
        precondition(requests == ["/home.html": 2, "/getJphc.html": 2])
        precondition(fetcher.homeComic?.popularComics.first?.id == 102)
        precondition(fetcher.errorMessage == nil && !fetcher.isLoading)

        var homeAttempts = 0
        ApiClient.shared.response = { path, _, _ in
            if path == "/getJphc.html" { return try data(["code": 200, "data": [comicJSON()]]) }
            homeAttempts += 1
            if homeAttempts == 1 { throw URLError(.timedOut) }
            return try data(homeJSON())
        }
        let retry = HomeComicFetcher()
        await retry.loadIfNeeded()
        precondition(retry.homeComic == nil && retry.errorMessage != nil)
        await retry.loadIfNeeded()
        precondition(homeAttempts == 2 && retry.homeComic != nil && retry.errorMessage == nil)
        print("PASS: returning to a loaded homepage preserves its feed without requests; explicit refresh reloads it and initial failures remain retryable")
    }

    static func chapterCacheRefreshAndFallback() async throws {
        let storage = ChapterCacheStorage()
        let cache = storage.makeCache()
        let old = try decode(Chapter.self, chapterJSON(99))
        await cache.save([old], comicID: 42)
        let otherBook = await cache.load(comicID: 7)
        precondition(otherBook == nil)
        let restored = await cache.load(comicID: 42)!
        precondition(restored[0].id == old.id && restored[0].title == old.title)
        precondition(restored[0].createTime == old.createTime && restored[0].imageList == old.imageList)

        var pages: [Int] = []
        let fresh = ChapterFetcher(fetchPage: { _, page in
            pages.append(page)
            return try decode(Chapters.self, ["list": [chapterJSON(page)], "lastPage": page == 2])
        }, cache: cache)
        await fresh.fetch(comicID: 42)
        precondition(pages == [1, 2] && fresh.chapters.map(\.id) == [1, 2])
        let saved = await cache.load(comicID: 42)!
        precondition(saved.map(\.id) == [1, 2])
        let snapshot = storage.data[42]

        let failedLaterPage = ChapterFetcher(fetchPage: { _, page in
            if page == 2 { throw URLError(.notConnectedToInternet) }
            return try decode(Chapters.self, ["list": [chapterJSON(3)], "lastPage": false])
        }, cache: cache)
        await failedLaterPage.fetch(comicID: 42)
        precondition(failedLaterPage.chapters.map(\.id) == [1, 2])
        precondition(failedLaterPage.errorMessage == nil && !failedLaterPage.isLoading)
        precondition(storage.data[42] == snapshot)

        let offline = ChapterFetcher(fetchPage: { _, _ in throw URLError(.notConnectedToInternet) }, cache: cache)
        await offline.fetch(comicID: 42)
        precondition(offline.chapters.map(\.id) == [1, 2] && offline.errorMessage == nil)

        let empty = ChapterFetcher(fetchPage: { _, _ in
            try decode(Chapters.self, ["list": [], "lastPage": true])
        }, cache: cache)
        await empty.fetch(comicID: 42)
        let savedEmpty = await cache.load(comicID: 42)
        precondition(empty.chapters.isEmpty && empty.errorMessage != nil && savedEmpty?.isEmpty == true)
        print("PASS: chapter cache preserves metadata and book identity, refreshes from the network, falls back to a complete snapshot after failures, and accepts a fresh empty directory")
    }

    static func chapterCacheCancellationAndInvalidData() async throws {
        let storage = ChapterCacheStorage()
        let cache = storage.makeCache()
        await cache.save([try decode(Chapter.self, chapterJSON(99))], comicID: 42)
        let snapshot = storage.data[42]
        let cancelled = ChapterFetcher(fetchPage: { _, page in
            if page == 2 {
                withUnsafeCurrentTask { $0?.cancel() }
                throw URLError(.cancelled)
            }
            return try decode(Chapters.self, ["list": [chapterJSON(1)], "lastPage": false])
        }, cache: cache)
        await Task { await cancelled.fetch(comicID: 42) }.value
        precondition(cancelled.chapters.isEmpty && cancelled.errorMessage == nil && !cancelled.isLoading)
        precondition(storage.data[42] == snapshot)

        storage.data[42] = Data("invalid cache".utf8)
        let offline = ChapterFetcher(fetchPage: { _, _ in throw URLError(.notConnectedToInternet) }, cache: cache)
        await offline.fetch(comicID: 42)
        precondition(offline.chapters.isEmpty && offline.errorMessage != nil && !offline.isLoading)
        print("PASS: cancellation neither falls back nor overwrites chapters; corrupt offline caches retain the original load failure")
    }

    static func liveFixtures(_ directory: URL) throws {
        func read(_ name: String) throws -> Data {
            let result = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
            try validateAPIResponse(result)
            return result
        }
        let decoder = JSONDecoder()
        _ = try decoder.decode(HomeComicResponseWrapper.self, from: read("home"))
        for file in ["featured", "random"] { _ = try decoder.decode(Comics.self, from: read(file)) }
        for file in ["list", "list-empty"] { _ = try decoder.decode(ComicPageResponse.self, from: read(file)) }
        _ = try decoder.decode(RankingResponse.self, from: read("rank"))
        for file in ["chapters", "chapters-long"] { _ = try decoder.decode(ChaptersWrapper.self, from: read(file)) }
        print("PASS: all 8 supported website responses decode with the production iOS models")
    }

    static func liveCatalog(_ directory: URL) async throws {
        ApiClient.shared.response = { path, method, parameters in
            precondition(path == "/getbook.html" && method == .post)
            let offset = parameters?["start"] as! Int
            return try Data(contentsOf: directory.appendingPathComponent("page-\(offset).json"))
        }
        let catalog = try await ComicClient.shared.fetchAllComics()
        precondition(!catalog.isEmpty && Set(catalog.map(\.id)).count == catalog.count)
        print("PASS: production client and decoders replay the entire live catalog (\(catalog.count) comics)")
    }

    static func liveIncremental(_ directory: URL, catalogDirectory: URL) async throws {
        let decoder = JSONDecoder()
        let catalog = try decoder.decode(Comics.self, from: Data(contentsOf: catalogDirectory.appendingPathComponent("catalog.json"))).data
        let latest = catalog.map(\.updateTime).max()!
        let maximumID = catalog.map(\.id).max()!
        let secondPage = try decoder.decode(ComicPageResponse.self, from: Data(contentsOf: directory.appendingPathComponent("category-updated-2.json"))).result.list
        for watermark in [latest, secondPage[5].updateTime] {
            var categoryPages: [Int] = []
            var idPages: [Int] = []
            ApiClient.shared.response = { path, _, parameters in
                if path == "/cate.html" {
                    let page = Int((parameters?["tp"] as! String).split(separator: "-").last!)!
                    categoryPages.append(page)
                    return try Data(contentsOf: directory.appendingPathComponent("category-updated-\(page).json"))
                }
                precondition(path == "/getbook.html")
                let offset = parameters?["start"] as! Int
                idPages.append(offset)
                return try Data(contentsOf: catalogDirectory.appendingPathComponent("page-\(offset).json"))
            }
            let changes = try await ComicClient.shared.fetchComicChanges(updatedSince: watermark, afterID: maximumID)
            precondition(Set(changes.map(\.id)).count == changes.count)
            precondition(changes.allSatisfy { $0.updateTime >= watermark || $0.id > maximumID })
            precondition(categoryPages == (watermark == latest ? [1] : [1, 2]))
            precondition(idPages == [0])
        }
        print("PASS: production incremental sync replays current server data using two requests for an up-to-date index and three for an older watermark")
    }

    static func homeJSON() -> [String: Any] {
        ["code": 200, "data": ["mzsx": [comicJSON()], "top": [comicJSON()],
                                "rmtj": [comicJSON()], "cnxh": [comicJSON()]]]
    }

    static func comicJSON() -> [String: Any] {
        ["id": 42, "title": "Sample", "image": "https://cdn.example/cover.webp", "cover": "",
         "desc": "Description", "auther": "Author", "keyword": "Adventure", "mark": 12,
         "view": 4_000_000_000, "update_time": "2025-10-24 00:00:00", "mhstatus": 1, "pingfen": "9.75"]
    }

    static func chapterJSON(_ id: Int) -> [String: Any] {
        ["id": id, "title": "Chapter \(id)", "create_time": "2025-10-24 00:00:00",
         "imagelist": " /pages/1.jpg, https://cdn.example/page2.jpg, "]
    }

    static func decode<T: Decodable>(_ type: T.Type, _ json: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: data(json))
    }

    static func data(_ json: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: json)
    }

    static func expectFailure(_ operation: () throws -> Void) {
        do { try operation(); fatalError("Expected an error") } catch {}
    }
}
