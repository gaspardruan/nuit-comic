//
//  Chapter.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import Foundation

struct Chapter: Decodable, Identifiable {
    let id: Int
    let title: String
    let createTime: Date
    let imageList: [String]

    enum CodingKeys: String, CodingKey {
        case id, title
        case createTime = "create_time"
        case imageList = "imagelist"
    }

    init(id: Int, title: String, createTime: Date, imageList: [String]) {
        self.id = id
        self.title = title
        self.createTime = createTime
        self.imageList = imageList
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = Int(try container.text(forKey: .id)) else {
            throw DecodingError.dataCorruptedError(
                forKey: .id, in: container, debugDescription: "Invalid chapter ID")
        }
        self.id = id
        self.title = try container.text(forKey: .title)
        self.createTime = transTime(from: try container.text(forKey: .createTime))
        self.imageList = try container.text(forKey: .imageList)
            .split(separator: ",")
            .map { imageURL(String($0)) }
            .filter { !$0.isEmpty }
    }
}

struct Chapters: Decodable {
    let list: [Chapter]
    let lastPage: Bool?
}

struct ChaptersWrapper: Decodable {
    let result: Chapters
}
