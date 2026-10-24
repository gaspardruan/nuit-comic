//
//  ComicClient.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/4/22.
//

import Foundation

final class ComicClient {
    static let shared = ComicClient()

    private init() {}

    func chapters(comicID: Int, page: Int) async throws -> Chapters {
        let decoded: ChaptersWrapper = try await ApiClient.shared.request(
            "/chapterList.html", parameters: ["tp": "\(comicID)-1-\(page)-1000"])
        return decoded.result
    }

    func fetchAllComics() async throws -> [Comic] {
        let pageSize = 30
        var start = 0
        var comics: [Comic] = []
        var knownIDs = Set<Int>()

        while true {
            try Task.checkCancellation()
            let response: Comics = try await ApiClient.shared.request(
                "/getbook.html", method: .post,
                parameters: ["start": start, "limit": pageSize, "type": 1, "order": "id desc"]
            )
            try Task.checkCancellation()
            guard !response.data.isEmpty else { return comics }
            let newComics = response.data.filter { knownIDs.insert($0.id).inserted }
            guard !newComics.isEmpty else {
                throw APIResponseError(message: String(localized: "search.data.repeatedPage"))
            }
            comics.append(contentsOf: newComics)
            // Follow the returned count so a server-side page-size cap cannot truncate the index.
            start += response.data.count
        }
    }

    func fetchComicChanges(updatedSince watermark: Date, afterID maximumID: Int) async throws -> [Comic] {
        let updated = try await fetchRecentlyUpdatedComics(since: watermark)
        let added = try await fetchNewComics(afterID: maximumID)
        try Task.checkCancellation()
        var merged: [Int: Comic] = [:]
        for comic in updated + added {
            if let previous = merged[comic.id], previous.updateTime > comic.updateTime { continue }
            merged[comic.id] = comic
        }
        return merged.values.sorted { $0.id > $1.id }
    }

    private func fetchRecentlyUpdatedComics(since watermark: Date) async throws -> [Comic] {
        var page = 1
        var result: [Comic] = []
        var knownIDs = Set<Int>()
        var previousTime: Date?
        while true {
            try Task.checkCancellation()
            let response: ComicPageResponse = try await ApiClient.shared.request(
                "/cate.html", parameters: ["tp": "1--2-0-\(page)"])
            try Task.checkCancellation()
            let list = response.result.list
            // Validate the whole page before using its boundary to stop the download.
            for comic in list {
                try validateSyncComic(comic)
                if let previousTime, comic.updateTime > previousTime { throw invalidSyncPage() }
                previousTime = comic.updateTime
            }
            let unseen = list.filter { knownIDs.insert($0.id).inserted }
            if unseen.isEmpty && (!list.isEmpty || !response.result.lastPage) { throw invalidSyncPage() }
            result.append(contentsOf: unseen.filter { $0.updateTime >= watermark })
            if response.result.lastPage || list.contains(where: { $0.updateTime < watermark }) {
                return result
            }
            page += 1
        }
    }

    private func fetchNewComics(afterID maximumID: Int) async throws -> [Comic] {
        var start = 0
        var result: [Comic] = []
        var knownIDs = Set<Int>()
        var previousID: Int?
        while true {
            try Task.checkCancellation()
            let response: Comics = try await ApiClient.shared.request(
                "/getbook.html", method: .post,
                parameters: ["start": start, "limit": 30, "type": 1, "order": "id desc"])
            try Task.checkCancellation()
            let list = response.data
            guard !list.isEmpty else { return result }
            for comic in list {
                try validateSyncComic(comic)
                if let previousID, comic.id > previousID { throw invalidSyncPage() }
                previousID = comic.id
            }
            let unseen = list.filter { knownIDs.insert($0.id).inserted }
            guard !unseen.isEmpty else { throw invalidSyncPage() }
            result.append(contentsOf: unseen.filter { $0.id > maximumID })
            if list.contains(where: { $0.id <= maximumID }) { return result }
            start += list.count
        }
    }

    private func validateSyncComic(_ comic: Comic) throws {
        guard comic.id > 0, comic.updateTime.timeIntervalSince1970.isFinite,
            comic.updateTime.timeIntervalSince1970 > 0
        else { throw invalidSyncPage() }
    }

    private func invalidSyncPage() -> APIResponseError {
        APIResponseError(message: String(localized: "search.data.invalidPage"))
    }

    func section(_ section: HomeSection, day: Int, page: Int) async throws -> ComicPage {
        if section == .rankedComics {
            let decoded: RankingResponse = try await ApiClient.shared.request(
                "/rank.html", parameters: ["type": 1, "page": page])
            return ComicPage(list: decoded.result.most_clicks, lastPage: decoded.lastPage)
        }
        let category: String
        switch section {
        case .popularComics: category = "competitive"
        case .newComics: category = "newest"
        case .recommendedComics: category = "recommend"
        case .rankedComics: return ComicPage(list: [], lastPage: true)
        }
        let decoded: ComicPageResponse = try await ApiClient.shared.request(
            "/getpage.html", parameters: ["tp": "\(day)-\(category)-\(page)"])
        return decoded.result
    }
}
