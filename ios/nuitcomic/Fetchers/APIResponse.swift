import Foundation

struct APIResponseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func validateAPIResponse(_ data: Data) throws {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw APIResponseError(message: String(localized: "network.invalidResponse"))
    }
    let message = object["msg"] as? String ?? String(localized: "network.invalidResponse")
    if let code = object["code"] as? Int, code != 200 {
        throw APIResponseError(message: message)
    }
    if let success = object["succ"] as? Int, success == 0 {
        // Empty dated lists use succ=0 even though the request completed successfully.
        if let result = object["result"] as? [String: Any],
            let list = result["list"] as? [Any], list.isEmpty,
            result["lastPage"] as? Bool == true
        { return }
        throw APIResponseError(message: message)
    }
}
