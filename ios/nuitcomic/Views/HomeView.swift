//
//  Untitled.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import SwiftUI

struct HomeView: View {
    @State private var fetcher = HomeComicFetcher()

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("home.title")
        }
        .task { await fetcher.loadIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        if let homeComic = fetcher.homeComic {
            ScrollView(.vertical) {
                section(.popularComics, comics: homeComic.popularComics)
                section(.newComics, comics: homeComic.newComics)
                section(.rankedComics, comics: homeComic.rankedComics)
                section(.recommendedComics, comics: homeComic.recommendedComics)
                RandomComicSection()

            }
            .refreshable { await fetcher.fetchAll() }

        } else if let error = fetcher.errorMessage {
            ContentUnavailableView(
                label: { Text("home.loadFailed") },
                description: { Text(error) },
                actions: { Button("common.retry", action: fetchAll) }
            )
        } else {
            ProgressView("home.loading")
        }
    }

    @ViewBuilder
    private func section(_ section: HomeSection, comics: [Comic]) -> some View {
        if !comics.isEmpty { NavigableSectionView(section: section, comics: comics) }
    }

    private func fetchAll() {
        Task { await fetcher.fetchAll() }
    }
}

struct NavigableSectionView: View {
    let section: HomeSection
    let comics: [Comic]
    var body: some View {
        ComicSection(comics: comics) {
            NavigationLink {
                SectionDetailView(section: section)
            } label: {
                HStack {
                    Text(section.localizedTitleKey)
                        .font(.title2)
                        .foregroundColor(.primary)
                    Image(systemName: "chevron.right")
                        .foregroundColor(.secondary)
                }
                .fontWeight(.semibold)
            }
        }
    }
}

#Preview {
    HomeView()
        .environment(AppState.defaultState)
}
