//
//  TrackNames.swift
//  viision
//
//  Названия поездок: черновое автоназвание по городам + ручное переименование.
//  ЧЕРНОВИК: правила потом проработать всерьёз (районы, перевалы, озёра, endurance…).
//

import Foundation
import MapKit

/// Файл с названиями: Documents/names.json. Оригинальные GPX не трогаем.
nonisolated struct NamesFile: Codable, Sendable {
    var auto: [String: String] = [:]     // id поездки → автоназвание
    var custom: [String: String] = [:]   // id поездки → твоё название (главнее автоматического)
    var places: [String: String] = [:]   // «44.50,11.33» → город ("" — города там нет)

    static var url: URL { URL.documentsDirectory.appending(path: "names.json") }

    static func load() -> NamesFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(NamesFile.self, from: data) else { return NamesFile() }
        return file
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.url, options: .atomic)
    }

    /// Ключ места с точностью ~1 км: соседние точки (например, старты от дома) — одно место.
    static func placeKey(_ point: TrackPoint) -> String {
        String(format: "%.2f,%.2f", point.latitude, point.longitude)
    }
}

/// Ответ на вопрос «какой тут город».
nonisolated enum PlaceAnswer: Sendable {
    case city(String)
    case noCity      // спросили — города там нет (лес, горы)
    case failed      // нет сети или Apple просит подождать
}

nonisolated enum PlaceLookup {
    /// Спрашиваем у карт Apple, какой город в этой точке.
    static func city(at point: TrackPoint) async -> PlaceAnswer {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else { return .failed }
        do {
            let items: [MKMapItem]? = try await request.mapItems
            if let city = items?.first?.addressRepresentations?.cityName { return .city(city) }
            return .noCity
        } catch {
            return .failed
        }
    }
}

/// Правила черновых названий.
nonisolated enum AutoNamer {
    /// Кольцо: финиш ближе 3 км к старту.
    static func isLoop(_ track: Track) -> Bool {
        guard let first = track.points.first, let last = track.points.last else { return false }
        return first.distance(to: last) < 3000
    }

    /// Точки, про которые спрашиваем город: старт, опорные по пути и финиш.
    static func keyPoints(of track: Track) -> [TrackPoint] {
        guard let first = track.points.first, let last = track.points.last else { return [] }
        let km = track.distance / 1000
        let middleCount: Int
        switch track.analysis.mode {
        case .foot, .run:
            middleCount = 0
        case .bike:
            if isLoop(track) {
                middleCount = km >= 100 ? 3 : (km >= 15 ? 1 : 0)   // длинное кольцо — 3 опорных города
            } else {
                middleCount = km >= 100 ? 1 : 0                    // длинная поездка из A в B — 1 по пути
            }
        }

        var result = [first]
        if middleCount > 0 {
            // Опорные точки на ¼, ½, ¾ пути (или на ½, если точка одна).
            var targets = (1...middleCount).map { track.distance * Double($0) / Double(middleCount + 1) }
            var walked = 0.0
            for i in track.points.indices.dropFirst() {
                walked += track.points[i - 1].distance(to: track.points[i])
                if let target = targets.first, walked >= target {
                    result.append(track.points[i])
                    targets.removeFirst()
                }
            }
        }
        result.append(last)
        return result
    }

    /// Название по городам в ключевых точках (в том же порядке, что keyPoints). nil — назвать не из чего.
    static func name(for track: Track, cities: [String?]) -> String? {
        let start = cities.first ?? nil
        let end = cities.last ?? nil
        // Дни считаем по ночёвкам (остановкам от 4 часов), а не по календарю:
        // заезд без сна через полночь останется одним заездом.
        let days = track.stops.filter { $0.duration >= 4 * 3600 }.count + 1
        let suffix = days > 1 ? " · \(days) days" : ""

        switch track.analysis.mode {
        case .foot, .run:
            let word = track.analysis.mode == .run ? "Run" : "Walk"
            if let start, let end, start != end, !isLoop(track) {
                return "\(word): \(start) → \(end)\(suffix)"
            }
            guard let place = start ?? end else { return nil }
            return "\(word) in \(place)\(suffix)"
        case .bike:
            // Города по порядку, без повторов подряд: Bologna → Arezzo → Sarsina → Bologna.
            var route: [String] = []
            for city in cities.compactMap({ $0 }) where city != route.last {
                route.append(city)
            }
            guard !route.isEmpty else { return nil }
            if route.count == 1 { return "Ride in \(route[0])\(suffix)" }
            return route.joined(separator: " → ") + suffix
        }
    }
}

extension TrackStore {
    /// Что показывать: твоё название, иначе автоназвание, иначе имя из файла.
    func name(of track: Track) -> String {
        names.custom[track.id] ?? names.auto[track.id] ?? track.name
    }

    /// Пустое название — вернуть автоматическое.
    func rename(_ track: Track, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        names.custom[track.id] = trimmed.isEmpty ? nil : trimmed
        names.save()
    }

    /// Подбирает автоназвания поездкам, у которых их ещё нет. Запросы — по одному, с паузой.
    func nameMissingTracks() async {
        guard !isNaming else { return }   // уже идёт — новые поездки он подхватит сам
        isNaming = true
        defer { isNaming = false }

        while let track = tracks.first(where: { names.auto[$0.id] == nil && !namingTried.contains($0.id) }) {
            namingTried.insert(track.id)
            var cities: [String?] = []
            for point in AutoNamer.keyPoints(of: track) {
                switch await city(at: point) {
                case .city(let name): cities.append(name)
                case .noCity: cities.append(nil)
                case .failed: return       // нет сети или Apple притормаживает — продолжим при следующем запуске
                }
            }
            if let name = AutoNamer.name(for: track, cities: cities) {
                names.auto[track.id] = name
                names.save()
            }
        }
    }

    /// Город в точке: сначала из запомненных, иначе спрашиваем Apple (не чаще раза в 1,2 с).
    private func city(at point: TrackPoint) async -> PlaceAnswer {
        let key = NamesFile.placeKey(point)
        if let known = names.places[key] { return known.isEmpty ? .noCity : .city(known) }
        try? await Task.sleep(for: .seconds(1.2))
        let answer = await PlaceLookup.city(at: point)
        switch answer {
        case .city(let name): names.places[key] = name
        case .noCity: names.places[key] = ""
        case .failed: break
        }
        return answer
    }
}
