//
//  Comic.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import Foundation

struct Comic: Identifiable, Decodable, Equatable, Hashable {
    let id: Int
    let title: String
    let image: String
    let cover: String
    let description: String
    let author: String
    let keyword: String
    let follow: Int
    let view: Int64
    let updateTime: Date
    let isOver: Bool
    let score: Double

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case image
        case cover
        case description = "desc"
        case author = "auther"
        case keyword
        case follow = "mark"
        case view
        case updateTime = "update_time"
        case isOver = "mhstatus"
        case score = "pingfen"
    }

    init() {
        self.id = 0
        self.title = ""
        self.image = ""
        self.cover = ""
        self.description = ""
        self.author = ""
        self.keyword = ""
        self.follow = 0
        self.view = 0
        self.updateTime = .distantPast
        self.isOver = false
        self.score = 0.0
    }

    init(
        id: Int,
        title: String,
        image: String,
        cover: String,
        description: String,
        author: String,
        keyword: String,
        follow: Int,
        view: Int64,
        updateTime: Date,
        isOver: Bool,
        score: Double
    ) {
        self.id = id
        self.title = title
        self.image = image
        self.cover = cover
        self.description = description
        self.author = author
        self.keyword = keyword
        self.follow = follow
        self.view = view
        self.updateTime = updateTime
        self.isOver = isOver
        self.score = score
    }

    init(from comic: StoredComic) {
        self.id = comic.id
        self.title = comic.title
        self.image = comic.image
        self.cover = comic.cover
        self.description = comic.desc
        self.author = comic.author
        self.keyword = comic.keyword
        self.follow = comic.follow
        self.view = comic.view
        self.updateTime = comic.updateTime
        self.isOver = comic.isOver
        self.score = comic.score
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = Int(try container.text(forKey: .id)) else {
            throw DecodingError.dataCorruptedError(
                forKey: .id, in: container, debugDescription: "Invalid comic ID")
        }
        self.id = id
        self.title = try container.text(forKey: .title)
        self.image = imageURL(try container.text(forKey: .image))
        self.cover = imageURL(try container.text(forKey: .cover))
        self.description = try container.text(forKey: .description)
        self.author = try container.text(forKey: .author)
        self.keyword = try container.text(forKey: .keyword)
        self.follow = Int(try container.text(forKey: .follow)) ?? 0
        self.view = Int64(try container.text(forKey: .view)) ?? 0
        self.updateTime = transTime(from: try container.text(forKey: .updateTime))
        self.isOver = try container.text(forKey: .isOver) == "1"
        self.score = Double(try container.text(forKey: .score)) ?? 9.0
    }
}

// The current API mixes JSON numbers with legacy string values.
extension KeyedDecodingContainer {
    func text(forKey key: Key) throws -> String {
        if !contains(key) { return "" }
        if try decodeNil(forKey: key) { return "" }
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int64.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
        throw DecodingError.typeMismatch(
            String.self, .init(codingPath: codingPath + [key], debugDescription: "Expected text or a number"))
    }
}

func imageURL(_ value: String) -> String {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { return "" }
    if value.hasPrefix("https://") || value.hasPrefix("http://") { return value }
    if value.hasPrefix("//") { return "https:" + value }
    return ServerConfig.imageBaseUrl + (value.hasPrefix("/") ? value : "/" + value)
}
