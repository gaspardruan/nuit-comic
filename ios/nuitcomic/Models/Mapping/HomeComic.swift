//
//  HomeComic.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import SwiftUI

struct HomeComic {
    let popularComics: [Comic]
    let newComics: [Comic]
    let rankedComics: [Comic]
    let recommendedComics: [Comic]
}

enum HomeSection {
    case popularComics
    case newComics
    case rankedComics
    case recommendedComics

    var localizedTitleKey: LocalizedStringKey {
        switch self {
        case .popularComics: "home.section.popular"
        case .newComics: "home.section.new"
        case .rankedComics: "home.section.ranked"
        case .recommendedComics: "home.section.recommended"
        }
    }
}

struct Comics: Decodable {
    let data: [Comic]
}

struct HomeComicResponse: Decodable {
    let mzsx: [Comic]
    let top: [Comic]
    let rmtj: [Comic]

    enum CodingKeys: String, CodingKey { case mzsx, top, rmtj }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mzsx = try container.decodeIfPresent([Comic].self, forKey: .mzsx) ?? []
        top = try container.decodeIfPresent([Comic].self, forKey: .top) ?? []
        rmtj = try container.decodeIfPresent([Comic].self, forKey: .rmtj) ?? []
    }
}

struct HomeComicResponseWrapper: Decodable {
    let data: HomeComicResponse
}
