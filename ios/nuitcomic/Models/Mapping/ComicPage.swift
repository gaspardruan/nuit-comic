import Foundation

struct ComicPage: Decodable {
    let list: [Comic]
    let lastPage: Bool
}

struct ComicPageResponse: Decodable {
    let result: ComicPage
}

struct RankingResponse: Decodable {
    struct Rankings: Decodable {
        let most_clicks: [Comic]
    }
    let result: Rankings
    let lastPage: Bool
}
