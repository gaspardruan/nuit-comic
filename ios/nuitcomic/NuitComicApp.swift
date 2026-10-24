//
//  nuitcomicApp.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import SwiftData
import SwiftUI

@main
struct nuitcomicApp: App {
    @Environment(\.scenePhase) private var scenePhase

    private let appState: AppState
    private let modelContainer: ModelContainer

    init() {
        setupKingfisher()
        Task.detached(priority: .utility) {
            prepareChapterCache()
        }
        modelContainer = try! ModelContainer(for: StoredComic.self, SearchHistory.self)
        let storedComicStore = StoredComicStore(context: modelContainer.mainContext)
        appState = AppState(storedComicStore: storedComicStore)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
                .modelContainer(modelContainer)
                .task {
                    await appState.refreshSearchIndexIfNeeded()
                }
                .task {
                    await appState.checkAppUpdateIfNeeded()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    guard newPhase == .active else { return }

                    Task {
                        await appState.refreshSearchIndexIfNeeded()
                    }
                    Task {
                        await appState.checkAppUpdateIfNeeded()
                    }
                }
        }
    }
}
