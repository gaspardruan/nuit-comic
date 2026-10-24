//
//  HomeComicFetcher.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/23.
//

import Foundation
import Observation

@MainActor
@Observable
final class HomeComicFetcher {
    var homeComic: HomeComic?
    var isLoading = false
    var errorMessage: String?

    func loadIfNeeded() async {
        guard homeComic == nil else { return }
        await fetchAll()
    }

    func fetchAll() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            async let popular: Comics? = try? ApiClient.shared.request(
                "/getJphc.html", method: .post, parameters: ["limit": 6])
            let decoded: HomeComicResponseWrapper = try await ApiClient.shared.request(
                "/home.html")
            let popularComics = await popular?.data ?? []
            try Task.checkCancellation()
            let data = decoded.data
            homeComic = HomeComic(
                popularComics: popularComics,
                newComics: data.mzsx,
                rankedComics: data.top,
                recommendedComics: data.rmtj
            )
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
