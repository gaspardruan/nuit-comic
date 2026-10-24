import Foundation

// Cache a complete directory so a failed later page cannot mix old and new chapters.
actor ChapterCache {
    private let readData: (Int) -> Data?
    private let writeData: (Int, Data) -> Void

    init(readData: @escaping (Int) -> Data?, writeData: @escaping (Int, Data) -> Void) {
        self.readData = readData
        self.writeData = writeData
    }

    func load(comicID: Int) -> [Chapter]? {
        guard let data = readData(comicID),
            let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return nil }
        return entries.map {
            Chapter(id: $0.id, title: $0.title, createTime: $0.createTime, imageList: $0.imageList)
        }
    }

    func save(_ chapters: [Chapter], comicID: Int) {
        guard !Task.isCancelled else { return }
        let entries = chapters.map {
            Entry(id: $0.id, title: $0.title, createTime: $0.createTime, imageList: $0.imageList)
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        writeData(comicID, data)
    }

    private struct Entry: Codable {
        let id: Int
        let title: String
        let createTime: Date
        let imageList: [String]
    }
}
