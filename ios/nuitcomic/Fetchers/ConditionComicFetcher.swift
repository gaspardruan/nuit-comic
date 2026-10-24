//
//  SectionComicFetcher.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/24.
//

import Foundation

@MainActor
@Observable
final class ConditionComicFetcher {
    typealias FetchPage = (Int, Int) async throws -> ComicPage
    private let fetchPage: FetchPage
    private var pageNum = 1
    private var day: Int?
    private var requestID = UUID()

    var comics: [Comic] = []
    var errorMessage: String?
    var isLoading = false
    var isFinished = false

    init(section: HomeSection, fetchPage: FetchPage? = nil) {
        self.fetchPage = fetchPage ?? { day, page in
            try await ComicClient.shared.section(section, day: day, page: page)
        }
    }

    func load(day: Int) async {
        if self.day == day && (!comics.isEmpty || isFinished) { return }
        requestID = UUID()
        self.day = day
        pageNum = 1
        comics = []
        errorMessage = nil
        isFinished = false
        isLoading = false
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, !isFinished else { return }
        let currentRequest = requestID
        isLoading = true
        errorMessage = nil
        defer { if requestID == currentRequest { isLoading = false } }
        do {
            let page = try await fetchPage(day ?? 0, pageNum)
            try Task.checkCancellation()
            guard requestID == currentRequest else { return }
            var knownIDs = Set(comics.map(\.id))
            comics.append(contentsOf: page.list.filter { knownIDs.insert($0.id).inserted })
            isFinished = page.lastPage || page.list.isEmpty
            pageNum += 1
        } catch is CancellationError {
            return
        } catch {
            if requestID == currentRequest { errorMessage = error.localizedDescription }
        }
    }
}
