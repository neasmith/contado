//
//  GapRestore.swift
//  viision
//
//  Восстановление пропусков. Пропуск — кусок «без GPS»: запись прервалась больше чем на минуту,
//  а ты за это время сдвинулся (TrackAnalyzer). Путь между концами пропуска строит сервер
//  маршрутов FOSSGIS (routing.openstreetmap.de, движок OSRM, данные OpenStreetMap — как у нашей
//  карты): сначала велосипедный, если нет — пеший, если и его нет — прямая.
//  Промежуточные точки, которые поставил ты, идут в тот же запрос.
//
//  Почему не маршруты Apple: по условиям Apple (Developer Program License Agreement, Attachment 6,
//  §2.4–2.5) их данные можно показывать только на карте Apple и нельзя хранить постоянно,
//  а у нас карта MapLibre и восстановленное хранится в файле.
//
//  На сервер уходят только концы пропуска и твои точки — и только когда ты сам нажал «Restore».
//  Исходный GPX не меняется никогда. Восстановленное лежит отдельно (Documents/restored.json)
//  и рисуется пунктиром. В Places восстановленные куски засчитываются.
//

import Foundation

/// Чем построен восстановленный путь.
nonisolated enum RouteSource: String, Codable, Sendable {
    case bike       // велосипедный маршрут OpenStreetMap
    case walk       // пеший маршрут: велосипедного не нашлось
    case straight   // прямая: маршрута не нашлось или сервер не ответил
}

/// Восстановленный пропуск одной поездки.
nonisolated struct RestoredGap: Codable, Sendable, Equatable {
    let start: Date            // время точки перед пропуском — по нему пропуск узнаётся
    let end: Date              // время точки после пропуска
    let points: [GeoPoint]     // путь от начала до конца пропуска
    let via: [GeoPoint]        // промежуточные точки, которые поставил ты
    let source: RouteSource

    /// Длина пути, м.
    var length: Double { GeoPoint.length(of: points) }

    /// Точки пути с временем: делим время пропуска пропорционально пройденному пути.
    var trackPoints: [TrackPoint] {
        let total = max(length, 1)
        let seconds = end.timeIntervalSince(start)
        var passed = 0.0
        var result: [TrackPoint] = []
        result.reserveCapacity(points.count)
        for (i, p) in points.enumerated() {
            if i > 0 { passed += GeoPoint.distance(points[i - 1], p) }
            result.append(TrackPoint(latitude: p.latitude, longitude: p.longitude, elevation: nil,
                                     time: start.addingTimeInterval(seconds * passed / total)))
        }
        return result
    }
}

extension GeoPoint {
    /// Расстояние между точками, м (как у TrackPoint).
    nonisolated static func distance(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let earthRadius = 6_371_000.0
        let toRadians = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * toRadians
        let dLon = (b.longitude - a.longitude) * toRadians
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(a.latitude * toRadians) * cos(b.latitude * toRadians) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// Длина линии через точки, м.
    nonisolated static func length(of points: [GeoPoint]) -> Double {
        var total = 0.0
        for i in points.indices.dropFirst() {
            total += distance(points[i - 1], points[i])
        }
        return total
    }
}

/// Documents/restored.json: номер поездки → её восстановленные пропуски.
nonisolated struct RestoredFile: Codable, Sendable {
    var rides: [String: [RestoredGap]] = [:]

    static var url: URL { URL.documentsDirectory.appending(path: "restored.json") }

    static func load() -> RestoredFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(RestoredFile.self, from: data) else { return RestoredFile() }
        return file
    }

    func save() {
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

// MARK: - Маршрут через пропуск

/// Предложенный путь через пропуск.
struct GapRoute {
    let points: [GeoPoint]
    let source: RouteSource
    let problem: String?    // почему путь — прямая, если сервер не ответил
}

enum GapRouter {
    private static let server = "https://routing.openstreetmap.de"
    /// Правило сервера — не чаще одного запроса в секунду. Здесь — когда можно следующий.
    private static var nextRequest = Date.distantPast

    /// Путь через точки по порядку: начало пропуска, твои промежуточные точки, конец пропуска.
    /// Велосипедный маршрут, если нет — пеший, если нет — прямая через все точки.
    static func route(through stops: [GeoPoint]) async -> GapRoute {
        guard stops.count >= 2, let first = stops.first, let last = stops.last else {
            return GapRoute(points: stops, source: .straight, problem: nil)
        }
        let profiles: [(name: String, source: RouteSource)] = [("bike", .bike), ("foot", .walk)]
        for profile in profiles {
            switch await osrmRoute(through: stops, profile: profile.name) {
            case .route(let line):
                // Маршрут начинается и кончается на ближайшей дороге — дотягиваем до самих концов пропуска.
                let points = LineSimplifier.simplify([first] + line + [last], tolerance: 5)
                return GapRoute(points: points, source: profile.source, problem: nil)
            case .noRoute:
                continue
            case .unreachable:
                return GapRoute(points: stops, source: .straight,
                                problem: "Couldn't reach the route server — straight line for now.")
            }
        }
        return GapRoute(points: stops, source: .straight, problem: nil)
    }

    private enum Answer {
        case route([GeoPoint])
        case noRoute        // сервер ответил, но дороги между точками нет
        case unreachable    // нет сети, сервер не ответил или ответил ошибкой
    }

    /// Один запрос к OSRM: все точки сразу. profile — "bike" или "foot".
    private static func osrmRoute(through stops: [GeoPoint], profile: String) async -> Answer {
        // Ждём своей очереди: место в очереди занимаем сразу, до ожидания.
        let slot = max(Date(), nextRequest)
        nextRequest = slot.addingTimeInterval(1)
        let wait = slot.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard !Task.isCancelled else { return .unreachable }

        let coordinates = stops
            .map { String(format: "%.6f,%.6f", $0.longitude, $0.latitude) }
            .joined(separator: ";")
        // У сервера FOSSGIS вид транспорта — в начале пути, а «driving» в адресе — часть формата OSRM.
        guard let url = URL(string: "\(server)/routed-\(profile)/route/v1/driving/\(coordinates)"
                            + "?overview=full&geometries=geojson&alternatives=false&steps=false") else {
            return .unreachable
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("viision (personal iPhone app)", forHTTPHeaderField: "User-Agent")
        guard let response = try? await URLSession.shared.data(for: request),
              let answer = try? JSONDecoder().decode(OSRMAnswer.self, from: response.0) else { return .unreachable }
        guard answer.code == "Ok" else {
            // NoRoute, NoSegment — дороги нет; остальное (перегрузка, ошибка) — сервер недоступен.
            return ["NoRoute", "NoSegment"].contains(answer.code) ? .noRoute : .unreachable
        }
        let line = answer.routes?.first?.geometry.coordinates
            .filter { $0.count >= 2 }
            .map { GeoPoint(latitude: $0[1], longitude: $0[0]) } ?? []
        return line.count >= 2 ? .route(line) : .noRoute
    }

    /// Куда вставить новую промежуточную точку: туда, где путь через неё удлиняется меньше всего.
    static func insert(_ point: GeoPoint, into via: [GeoPoint], from start: GeoPoint, to end: GeoPoint) -> [GeoPoint] {
        let stops = [start] + via + [end]
        var best = 0
        var bestExtra = Double.infinity
        for i in 0..<(stops.count - 1) {
            let extra = GeoPoint.distance(stops[i], point) + GeoPoint.distance(point, stops[i + 1])
                - GeoPoint.distance(stops[i], stops[i + 1])
            if extra < bestExtra {
                bestExtra = extra
                best = i
            }
        }
        // Между stops[best] и stops[best + 1] — это место best в списке промежуточных точек.
        var result = via
        result.insert(point, at: best)
        return result
    }
}

/// Ответ OSRM: нужны только код и линия маршрута ([долгота, широта]).
nonisolated private struct OSRMAnswer: Decodable {
    let code: String
    let routes: [Route]?

    nonisolated struct Route: Decodable {
        let geometry: Geometry
    }

    nonisolated struct Geometry: Decodable {
        let coordinates: [[Double]]
    }
}
