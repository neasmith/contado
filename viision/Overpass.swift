import Foundation

/// Запросы к OpenStreetMap через Overpass API.
nonisolated enum Overpass {
    static let endpoint = URL(string: "https://overpass-api.de/api/interpreter")!
    /// С мая 2026 сервер отказывает (406), если приложение не представилось.
    static let userAgent = "viision/0.1 (personal hobby project)"

    static func fetch(_ query: String) async throws -> Data {
        // Сервер молчит, пока не посчитает весь ответ, поэтому ждём долго.
        var request = URLRequest(url: endpoint, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("data=\(encoded)".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw OverpassError.http(code) }
        return data
    }
}

nonisolated enum OverpassError: LocalizedError {
    case http(Int)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .http(429): return "Too many requests to OpenStreetMap. Try again in a minute."
        case .http(504): return "OpenStreetMap server is busy. Try again later."
        case .http(let code): return "OpenStreetMap error \(code)."
        case .server(let message): return message
        }
    }
}

/// Ответ Overpass в JSON. Нам нужны только отношения (relations) с границами.
nonisolated struct OverpassResult: Decodable, Sendable {
    let elements: [OverpassElement]
    /// Сюда сервер пишет, если запрос оборвался посередине.
    let remark: String?
}

nonisolated struct OverpassElement: Decodable, Sendable {
    let type: String
    let id: Int64
    let tags: [String: String]?
    let members: [OverpassMember]?
}

nonisolated struct OverpassMember: Decodable, Sendable {
    let type: String
    let role: String
    let geometry: [GeoPoint]?
}
