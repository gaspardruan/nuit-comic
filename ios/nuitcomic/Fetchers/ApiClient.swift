//
//  APIClient.swift
//  nuitcomic
//
//  Created by Gaspard Ruan on 2026/1/22.
//

import Alamofire
import Foundation

final class ApiClient {
    static let shared = ApiClient()

    let session: Session

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15

        self.session = Session(configuration: configuration)
    }

    func request<T: Decodable>(
        _ relativeUrl: String,
        method: HTTPMethod = .get,
        parameters: Parameters? = nil,
        encoding: ParameterEncoding? = nil
    ) async throws -> T {
        let absoluteUrl = "\(ServerConfig.apiBaseUrl)\(relativeUrl)"

        let encoding =
            encoding
            ?? {
                switch method {
                case .get:
                    return URLEncoding.default
                case .post:
                    return URLEncoding.httpBody
                default:
                    return JSONEncoding.default
                }
            }()

        let request = session.request(
            absoluteUrl,
            method: method,
            parameters: parameters,
            encoding: encoding,
            headers: [.init(name: "Referer", value: ServerConfig.referer)],
        )
        .validate()

        let data = try await request.serializingData().value

        try validateAPIResponse(data)
        return try JSONDecoder().decode(T.self, from: data)
    }

}
