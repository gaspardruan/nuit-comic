//
//  RamdomComicSection.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/23.
//

import SwiftUI

struct RandomComicSection: View {
    @State private var fetcher: RandomComicFetcher

    init(comics: [Comic]? = nil, excludedID: Int? = nil) {
        fetcher = RandomComicFetcher(comics: comics, excludedID: excludedID)
    }

    var body: some View {
        ComicSection(comics: fetcher.comics) {
            Button(action: handleTap) {
                HStack {
                    Text("random.recommend")
                        .font(.title3)
                        .foregroundColor(.primary)
                    Image(systemName: "arrow.trianglehead.2.clockwise")
                        .foregroundColor(.secondary)
                }
                .fontWeight(.semibold)
            }
        }
        .overlay(alignment: .bottom) {
            if fetcher.errorMessage != nil {
                Button("common.retry", action: handleTap)
                    .buttonStyle(.borderedProminent)
            }
        }
        .task {
            await fetcher.firstRandom()
        }
    }

    private func handleTap() {
        Task { await fetcher.random() }
    }
}

#Preview {
    ScrollView {
        RandomComicSection(comics: LocalData.comics)
    }
}
