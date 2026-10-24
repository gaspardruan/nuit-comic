//
//  KingfisherSetup.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import Alamofire
import Cache
import Foundation
import Kingfisher

enum ServerConfig {

    static let referer = "https://yymh.app/"

    static let apiBaseUrl = "https://yymh.app/api"

    static let imageBaseUrl = "https://icnyy.tengxun.best/public"

    // Kingfisher Request Modifier
    static let requestModifier = AnyModifier { request in
        var r = request
        r.setValue(referer, forHTTPHeaderField: "Referer")
        return r
    }
}

private let chapterStorage: Storage<String, Data> = {
    let diskConfig = DiskConfig(
        name: "chapter_directories_v1",
        maxSize: 32 * 1024 * 1024
    )

    let memoryConfig = MemoryConfig(
        expiry: .seconds(180),
        countLimit: 100
    )

    let storage = try! Storage<String, Data>(
        diskConfig: diskConfig,
        memoryConfig: memoryConfig,
        fileManager: .default,
        transformer: TransformerFactory.forData()
    )
    try? storage.removeExpiredObjects()
    return storage
}()

func prepareChapterCache() {
    // Initialize and trim the current cache on the startup background task.
    _ = chapterStorage
    let legacyDirectory = URL.cachesDirectory.appending(path: "json_cache", directoryHint: .isDirectory)
    try? FileManager.default.removeItem(at: legacyDirectory)
}

extension ChapterCache {
    static let shared = ChapterCache(
        readData: { try? chapterStorage.object(forKey: String($0)) },
        writeData: {
            try? chapterStorage.setObject($1, forKey: String($0))
            try? chapterStorage.removeExpiredObjects()
        }
    )
}

func setupKingfisher() {
    let cache = ImageCache.default

    cache.memoryStorage.config.totalCostLimit = 128 * 1024 * 1024  // 128 MiB for covers
    cache.memoryStorage.config.expiration = .seconds(60)

    cache.diskStorage.config.sizeLimit = 2 * 1024 * 1024 * 1024  // 2GB
    cache.diskStorage.config.expiration = .seconds(60 * 5)

    ImageDownloader.default.downloadTimeout = 15
    ImageDownloader.default.sessionConfiguration.httpMaximumConnectionsPerHost = 9
}
