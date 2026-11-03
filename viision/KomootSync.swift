//
//  KomootSync.swift
//  viision
//
//  Поездки из Komoot без экспорта и импорта.
//  Открытого API для обычных пользователей у Komoot нет — пользуемся тем же внутренним,
//  что и komootgpx (api.komoot.de). Если Komoot его поменяет, синхронизация перестанет
//  работать, а ручной импорт GPX останется.
//
//  Вход: почта и пароль отправляются один раз, Komoot возвращает номер пользователя и ключ.
//  Дальше ходим с ключом, пароль нигде не хранится. Ключ лежит в Keychain телефона.
//

import Foundation
import Security

// MARK: - Доступ

/// Доступ к Komoot: номер пользователя и ключ, который Komoot выдаёт вместо пароля.
nonisolated struct KomootAccount: Codable, Sendable {
    let userID: String
    let token: String
    let displayName: String
}

nonisolated enum KomootError: LocalizedError {
    case wrongLogin       // неверная почта или пароль
    case expired          // ключ больше не действует — надо войти заново
    case http(Int)
    case unexpected       // Komoot ответил не так, как мы ждали

    var errorDescription: String? {
        switch self {
        case .wrongLogin: return "Wrong email or password."
        case .expired: return "Komoot asks to sign in again."
        case .http(let code): return "Komoot didn't answer (error \(code)). Try again later."
        case .unexpected: return "Komoot answered in an unexpected way."
        }
    }
}

/// Ключ Komoot в Keychain: защищённом хранилище телефона, а не в обычных файлах.
nonisolated enum KomootKeychain {
    private static let service = "viision.komoot"
    private static let accountKey = "account"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: accountKey]
    }

    static func load() -> KomootAccount? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(KomootAccount.self, from: data)
    }

    static func save(_ account: KomootAccount) {
        delete()
        guard let data = try? JSONEncoder().encode(account) else { return }
        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

// MARK: - Запросы к Komoot

/// Записанная поездка в списке Komoot.
nonisolated struct KomootTour: Sendable {
    let id: String
    let name: String
    let sport: String?      // racebike, touringbicycle, hike…
    let date: Date?         // начало записи
}

nonisolated enum KomootClient {
    /// Вход: почта и пароль → номер пользователя и ключ.
    static func login(email: String, password: String) async throws -> KomootAccount {
        let escaped = email.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? email
        guard let url = URL(string: "https://api.komoot.de/v006/account/email/\(escaped)/") else {
            throw KomootError.wrongLogin
        }
        let data: Data
        do {
            data = try await get(url, user: email, password: password)
        } catch KomootError.expired {
            throw KomootError.wrongLogin
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userID = text(json["username"]),
              let token = json["password"] as? String else { throw KomootError.unexpected }
        let name = (json["user"] as? [String: Any])?["displayname"] as? String ?? userID
        return KomootAccount(userID: userID, token: token, displayName: name)
    }

    /// Все записанные поездки (запланированные маршруты пропускаем). Список приходит страницами.
    static func recordedTours(_ account: KomootAccount) async throws -> [KomootTour] {
        var result: [KomootTour] = []
        var next = URL(string: "https://api.komoot.de/v007/users/\(account.userID)/tours/")
        var pages = 0
        while let url = next, pages < 500 {
            pages += 1
            let data = try await get(url, user: account.userID, password: account.token)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw KomootError.unexpected
            }
            let tours = (json["_embedded"] as? [String: Any])?["tours"] as? [[String: Any]] ?? []
            for tour in tours where (tour["type"] as? String) == "tour_recorded" {
                guard let id = text(tour["id"]) else { continue }
                result.append(KomootTour(id: id,
                                         name: tour["name"] as? String ?? "Activity",
                                         sport: tour["sport"] as? String,
                                         date: (tour["date"] as? String).flatMap(parseDate)))
            }
            let links = json["_links"] as? [String: Any]
            let href = (links?["next"] as? [String: Any])?["href"] as? String
            next = href.flatMap { URL(string: $0) }
        }
        return result
    }

    /// Точки поездки, собранные в обычный GPX — дальше он идёт тем же путём, что ручной импорт.
    static func gpx(of tour: KomootTour, _ account: KomootAccount) async throws -> Data {
        guard let url = URL(string: "https://api.komoot.de/v007/tours/\(tour.id)?_embedded=coordinates&format=coordinate_array")
        else { throw KomootError.unexpected }
        let data = try await get(url, user: account.userID, password: account.token)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KomootError.unexpected
        }
        let coordinates = (json["_embedded"] as? [String: Any])?["coordinates"] as? [String: Any]
        let items = coordinates?["items"] as? [[String: Any]] ?? []
        guard !items.isEmpty else { throw KomootError.unexpected }
        let start = (json["date"] as? String).flatMap(parseDate) ?? tour.date

        // Время точки «t» — в миллисекундах: от начала поездки (если у первой точки 0)
        // или от 1970 года.
        let firstT = number(items[0]["t"])
        let relative = firstT == 0
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="viision" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(escape(tour.name))</name>
        """
        if let sport = tour.sport { xml += "<type>\(escape(sport))</type>" }
        xml += "<trkseg>\n"
        for item in items {
            guard let lat = number(item["lat"]), let lon = number(item["lng"]) else { continue }
            xml += "<trkpt lat=\"\(String(format: "%.7f", lat))\" lon=\"\(String(format: "%.7f", lon))\">"
            if let alt = number(item["alt"]) { xml += "<ele>\(String(format: "%.1f", alt))</ele>" }
            if let t = number(item["t"]) {
                let time: Date? = relative ? start.map { $0.addingTimeInterval(t / 1000) }
                                           : Date(timeIntervalSince1970: t / 1000)
                if let time { xml += "<time>\(formatter.string(from: time))</time>" }
            }
            xml += "</trkpt>\n"
        }
        xml += "</trkseg></trk>\n</gpx>\n"
        return Data(xml.utf8)
    }

    // MARK: Мелочи

    private static func get(_ url: URL, user: String, password: String) async throws -> Data {
        var request = URLRequest(url: url)
        let credentials = Data("\(user):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: return data
        case 401, 403: throw KomootError.expired
        default: throw KomootError.http(code)
        }
    }

    /// Номер может прийти и строкой, и числом.
    private static func text(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    /// Дата Komoot: «2026-10-02T07:12:33.000Z» или со сдвигом «+02:00» / «+0200».
    private static func parseDate(_ string: String) -> Date? {
        if let date = GPXTime.parse(string) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    private static func escape(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Что уже забрали

/// Documents/komoot.json: какие поездки Komoot уже забраны и когда была синхронизация.
/// Удалённая в приложении поездка остаётся в списке — поэтому обратно не вернётся.
nonisolated struct KomootState: Codable, Sendable {
    var syncedIDs: [String] = []
    var lastSync: Date?

    static var url: URL { URL.documentsDirectory.appending(path: "komoot.json") }

    static func load() -> KomootState {
        (try? JSONDecoder().decode(KomootState.self, from: Data(contentsOf: url))) ?? KomootState()
    }

    func save() {
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

/// Итог синхронизации: скачанные GPX (во временной папке) и ошибка, если на чём-то споткнулись.
nonisolated struct KomootSyncResult: Sendable {
    let files: [URL]
    let error: String?
    let needsLogin: Bool    // ключ больше не действует — надо войти заново
}

nonisolated enum KomootSync {
    /// Скачивает новые записанные поездки. Поездки, которые уже есть в приложении
    /// (импортированы раньше вручную или через komootgpx), не качаем второй раз:
    /// узнаём их по номеру Komoot в имени файла или по времени старта.
    static func download(account: KomootAccount, existing: [(file: String, start: Date)]) async -> KomootSyncResult {
        var state = KomootState.load()
        var synced = Set(state.syncedIDs)
        var files: [URL] = []
        var problem: String?
        var needsLogin = false

        let folder = FileManager.default.temporaryDirectory.appending(path: "komoot", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        do {
            let tours = try await KomootClient.recordedTours(account)
            for tour in tours where !synced.contains(tour.id) {
                let known = existing.contains { item in
                    item.file.hasSuffix("-\(tour.id).gpx") || item.file == "komoot-\(tour.id).gpx"
                        || (tour.date.map { abs($0.timeIntervalSince(item.start)) < 120 } ?? false)
                }
                if known {
                    synced.insert(tour.id)
                    continue
                }
                let data = try await KomootClient.gpx(of: tour, account)
                let file = folder.appending(path: "komoot-\(tour.id).gpx")
                try data.write(to: file)
                files.append(file)
                synced.insert(tour.id)
            }
            state.lastSync = Date()
        } catch KomootError.expired {
            needsLogin = true
            problem = KomootError.expired.localizedDescription
        } catch {
            problem = error.localizedDescription
        }

        state.syncedIDs = synced.sorted()
        state.save()
        return KomootSyncResult(files: files, error: problem, needsLogin: needsLogin)
    }
}
