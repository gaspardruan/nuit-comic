//
//  SectionComicListView.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/24.
//

import SwiftUI

struct SectionDetailView: View {
    let section: HomeSection
    @State private var fetcher: ConditionComicFetcher
    @State private var selectedDay = 0

    init(section: HomeSection) {
        self.section = section
        self.fetcher = ConditionComicFetcher(section: section)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(section.localizedTitleKey)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) {
                if section != .rankedComics {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(0..<7) { day in
                                Button(dayLabel(day)) { selectedDay = day }
                                    .buttonStyle(.bordered)
                                    .tint(day == selectedDay ? .accentColor : .secondary)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                    .scrollIndicators(.hidden)
                    .background(.bar)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if fetcher.errorMessage != nil && !fetcher.comics.isEmpty {
                    Button("common.retry", action: loadMore).padding().frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
            .task(id: selectedDay) { await fetcher.load(day: selectedDay) }
    }

    @ViewBuilder
    private var content: some View {
        if !fetcher.comics.isEmpty {
            ComicList(comics: fetcher.comics, onReachBottom: loadMore)
        } else if let error = fetcher.errorMessage {
            ContentUnavailableView(
                label: { Text("home.loadFailed") },
                description: { Text(error) },
                actions: { Button("common.retry", action: loadMore) }
            )
        } else if fetcher.isFinished {
            ContentUnavailableView("home.empty", systemImage: "books.vertical")
        } else {
            ProgressView("home.loading")
        }
    }

    private func dayLabel(_ day: Int) -> String {
        if day == 0 { return String(localized: "home.today") }
        if day == 1 { return String(localized: "home.yesterday") }
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.setLocalizedDateFormatFromTemplate("Md")
        return formatter.string(from: Date().addingTimeInterval(-Double(day) * 86_400))
    }

    private func loadMore() {
        Task { await fetcher.loadMore() }
    }
}

#Preview {
    NavigationStack {
        SectionDetailView(section: .newComics)
    }
}
