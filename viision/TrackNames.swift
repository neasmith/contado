//
//  TrackNames.swift
//  viision
//
//  Названия поездок: автоназвание по коммунам + ручное переименование.
//  Коммуны берутся из скачанных стран (Places) — без интернета и без Apple.
//  Поездка в стране, которая ещё не скачана, временно называется по дате («Ride on 12 May»)
//  и получит название, когда страну скачают.
//  ЧЕРНОВИК: правила потом проработать всерьёз (районы, перевалы, озёра, endurance…).
//

import Foundation

/// Файл с названиями: Documents/names.json. Оригинальные GPX не трогаем.
nonisolated struct NamesFile: Codable, Sendable {
    var auto: [String: String] = [:]     // id поездки → автоназвание
    var custom: [String: String] = [:]   // id поездки → твоё название (главнее автоматического)
    /// 2 — автоназвания по своим границам коммун. Раньше (nil) их давал геокодер Apple:
    /// такие названия при первом запуске стираются и подбираются заново.
    var version: Int?

    static let currentVersion = 2
    static var url: URL { URL.documentsDirectory.appending(path: "names.json") }

    static func load() -> NamesFile {
        guard let data = try? Data(contentsOf: url),
              var file = try? JSONDecoder().decode(NamesFile.self, from: data) else {
            return NamesFile(version: currentVersion)
        }
        if file.version != currentVersion {
            file.auto = [:]                 // названия от Apple — заново, по своим границам; свои остаются
            file.version = currentVersion
            file.save()
        }
        return file
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.url, options: .atomic)
    }
}

/// Где какая коммуна — по скачанным странам. Собирается в фоне, когда Places загрузил границы.
/// Коммуны разложены по клеткам 0,1° × 0,1°: для точки проверяем только коммуны её клетки.
nonisolated struct PlaceFinder: Sendable {
    private let municipalities: [Region]
    private let grid: [Int64: [Int]]
    private let countries: [RegionShape]

    private static let cell = 0.1
    private static func key(_ latitude: Double, _ longitude: Double) -> Int64 {
        key(row: Int((latitude / cell).rounded(.down)), column: Int((longitude / cell).rounded(.down)))
    }
    private static func key(row: Int, column: Int) -> Int64 {
        Int64(row) << 32 | Int64(UInt32(bitPattern: Int32(column)))
    }

    init(regions: [Region]) {
        let list = regions.filter { $0.level == 8 && $0.hasShape }
        var grid: [Int64: [Int]] = [:]
        for (index, area) in list.enumerated() {
            guard let box = GeoBox(around: area.rings.joined()) else { continue }
            let rows = Int((box.minLatitude / Self.cell).rounded(.down))...Int((box.maxLatitude / Self.cell).rounded(.down))
            let columns = Int((box.minLongitude / Self.cell).rounded(.down))...Int((box.maxLongitude / Self.cell).rounded(.down))
            for r in rows {
                for c in columns { grid[Self.key(row: r, column: c), default: []].append(index) }
            }
        }
        municipalities = list
        self.grid = grid
        countries = regions.filter { $0.level == 2 && $0.hasShape }.map { RegionShape(rings: $0.rings) }
    }

    /// Точка внутри одной из скачанных стран.
    func isCovered(_ latitude: Double, _ longitude: Double) -> Bool {
        countries.contains { $0.contains(latitude: latitude, longitude: longitude) }
    }

    /// Название коммуны в точке; nil — коммуны не нашлось (море, озеро, щель между упрощёнными границами).
    func municipality(_ latitude: Double, _ longitude: Double) -> String? {
        for index in grid[Self.key(latitude, longitude)] ?? [] {
            let area = municipalities[index]
            if RegionShape(rings: area.rings, stripCount: 32).contains(latitude: latitude, longitude: longitude) {
                return area.name
            }
        }
        return nil
    }
}

/// Правила черновых названий.
nonisolated enum AutoNamer {
    /// Пока коммун нет (страна не скачана): «Ride on 12 May», «Walk on 3 June».
    static func temporaryName(for track: Track) -> String {
        let word: String
        switch track.analysis.mode {
        case .bike: word = "Ride"
        case .foot: word = "Walk"
        case .run: word = "Run"
        }
        return "\(word) on \(track.startDate.formatted(.dateTime.day().month(.wide)))"
    }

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
    /// Что показывать: твоё название, иначе автоназвание, иначе временное — по дате.
    func name(of track: Track) -> String {
        names.custom[track.id] ?? names.auto[track.id] ?? AutoNamer.temporaryName(for: track)
    }

    /// Пустое название — вернуть автоматическое.
    func rename(_ track: Track, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        names.custom[track.id] = trimmed.isEmpty ? nil : trimmed
        names.save()
    }

    /// Подбирает автоназвания поездкам, у которых их ещё нет, по коммунам скачанных стран.
    /// Название даём, только если все опорные точки поездки — в скачанных странах: иначе
    /// поездка Болонья → Ницца без Франции навсегда осталась бы «Ride in Bologna».
    func nameTracks(with finder: PlaceFinder?) async {
        guard let finder else { return }
        let waiting = tracks.filter { names.auto[$0.id] == nil }
        guard !waiting.isEmpty else { return }
        let found = await Task.detached { () -> [String: String] in
            var result: [String: String] = [:]
            for track in waiting {
                let points = AutoNamer.keyPoints(of: track)
                let places = points.map { finder.municipality($0.latitude, $0.longitude) }
                // Точка «покрыта», если нашлась коммуна или она хотя бы внутри скачанной страны
                // (контур страны упрощён, у берега точка может чуть выпасть — коммуна это поправит).
                let covered = zip(points, places).allSatisfy { point, place in
                    place != nil || finder.isCovered(point.latitude, point.longitude)
                }
                guard !points.isEmpty, covered else { continue }
                if let name = AutoNamer.name(for: track, cities: places) { result[track.id] = name }
            }
            return result
        }.value
        guard !found.isEmpty else { return }
        names.auto.merge(found) { old, _ in old }
        names.save()
    }
}
