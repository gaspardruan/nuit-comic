//
//  ChapterFetcher.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/26.
//

import Foundation

@MainActor
@Observable
final class ChapterFetcher {
    typealias FetchPage = (Int, Int) async throws -> Chapters
    private let fetchPage: FetchPage
    private let cache: ChapterCache

    init(fetchPage: @escaping FetchPage = { comicID, page in
        try await ComicClient.shared.chapters(comicID: comicID, page: page)
    }, cache: ChapterCache = .shared) {
        self.fetchPage = fetchPage
        self.cache = cache
    }

    var chapters: [Chapter] = []
    var isLoading = true
    var errorMessage: String?

    func fetch(comicID: Int) async {
        guard chapters.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            try Task.checkCancellation()
            var result: [Chapter] = []
            var page = 1
            var knownIDs = Set<Int>()
            while true {
                let decoded = try await fetchPage(comicID, page)
                try Task.checkCancellation()
                let newChapters = decoded.list.filter { knownIDs.insert($0.id).inserted }
                if newChapters.isEmpty && decoded.lastPage == false {
                    throw APIResponseError(message: String(localized: "detail.chapters.invalidPage"))
                }
                result.append(contentsOf: newChapters)
                if decoded.lastPage != false { break }
                page += 1
            }
            await cache.save(result, comicID: comicID)
            try Task.checkCancellation()
            chapters = result
            if chapters.isEmpty { errorMessage = String(localized: "detail.chapters.empty") }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            let cached = await cache.load(comicID: comicID)
            guard !Task.isCancelled else { return }
            if let cached, !cached.isEmpty {
                chapters = cached
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}
