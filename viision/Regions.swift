import Foundation

/// Точка на карте. Ключи lat/lon — как в файле границ.
nonisolated struct GeoPoint: Codable, Sendable, Equatable, LatLon {
    let latitude: Double
    let longitude: Double

    nonisolated enum CodingKeys: String, CodingKey {
        case latitude = "lat"
        case longitude = "lon"
    }
}

/// Административная область: провинция (admin_level 6), коммуна (8) или квартал (10).
nonisolated struct Region: Codable, Sendable, Identifiable {
    let id: Int64          // номер отношения (relation) в OSM
    let name: String
    let level: Int
    var parentID: Int64?   // провинция для коммуны, коммуна для квартала
    /// Замкнутые контуры (первая точка = последней). Их может быть несколько (анклавы),
    /// а «дырки» внутри учитываются сами правилом чёт-нечет.
    let rings: [[GeoPoint]]
}

// MARK: - Файл

/// Границы лежат внутри приложения: OSM/bologna-areas.json.
/// Его готовит скрипт tools/make_osm_data.py из выгрузки OpenStreetMap.
nonisolated enum RegionsFile {
    static let name = "bologna-areas"

    static func load() -> [Region]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json")
                ?? Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "OSM"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Region].self, from: data)
    }

    /// Раньше приложение скачивало границы и улицы само. Эти файлы больше не нужны — убираем.
    static func removeOldDownloads() {
        let folder = URL.documentsDirectory.appending(path: "Areas")
        try? FileManager.default.removeItem(at: folder.appending(path: "Streets"))
        try? FileManager.default.removeItem(at: folder.appending(path: "regions.json"))
    }
}

// MARK: - Точка внутри области

nonisolated enum RegionGeometry {
    /// Точка гарантированно внутри области: проводим горизонтальную линию через середину
    /// и берём середину самого широкого участка, который лежит внутри. Нужна для подписи на карте.
    static func interiorPoint(of rings: [[GeoPoint]]) -> GeoPoint {
        func span(_ ring: [GeoPoint]) -> Double {
            let lats = ring.map(\.latitude)
            return (lats.max() ?? 0) - (lats.min() ?? 0)
        }
        let main = rings.max { span($0) < span($1) } ?? []
        let lats = main.map(\.latitude)
        // Крошечный сдвиг, чтобы линия не прошла ровно через вершину.
        let lat = ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2 + 1e-9

        var crossings: [Double] = []
        for ring in rings where ring.count > 1 {
            for i in 0..<(ring.count - 1) {
                let a = ring[i], b = ring[i + 1]
                if (a.latitude > lat) != (b.latitude > lat) {
                    crossings.append(a.longitude + (lat - a.latitude) / (b.latitude - a.latitude)
                                     * (b.longitude - a.longitude))
                }
            }
        }
        crossings.sort()

        // Пересечения идут парами: вход — выход.
        var best = GeoPoint(latitude: lat, longitude: main.first?.longitude ?? 0)
        var bestWidth = -1.0
        var i = 0
        while i + 1 < crossings.count {
            let width = crossings[i + 1] - crossings[i]
            if width > bestWidth {
                bestWidth = width
                best = GeoPoint(latitude: lat, longitude: (crossings[i] + crossings[i + 1]) / 2)
            }
            i += 2
        }
        return best
    }
}

// MARK: - Проверка «точка внутри»

/// Луч из точки вправо: нечётное число пересечений с границей — точка внутри.
/// Граница заранее разрезана на горизонтальные полосы, проверяем рёбра только своей полосы.
nonisolated struct RegionShape: Sendable {
    nonisolated struct Edge: Sendable {
        let lat1, lon1, lat2, lon2: Double
    }

    let minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
    private let stripHeight: Double
    private let strips: [[Edge]]

    init(rings: [[GeoPoint]], stripCount: Int = 256) {
        var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0
        for ring in rings {
            for p in ring {
                minLat = min(minLat, p.latitude)
                maxLat = max(maxLat, p.latitude)
                minLon = min(minLon, p.longitude)
                maxLon = max(maxLon, p.longitude)
            }
        }
        let height = max((maxLat - minLat) / Double(stripCount), 1e-9)
        func strip(_ lat: Double) -> Int {
            min(stripCount - 1, max(0, Int((lat - minLat) / height)))
        }

        var strips = [[Edge]](repeating: [], count: stripCount)
        for ring in rings where ring.count > 1 {
            for i in 0..<(ring.count - 1) {
                let a = ring[i], b = ring[i + 1]
                let edge = Edge(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
                // Ребро попадает во все полосы, которые оно задевает.
                for s in strip(min(a.latitude, b.latitude))...strip(max(a.latitude, b.latitude)) {
                    strips[s].append(edge)
                }
            }
        }

        self.minLat = minLat
        self.maxLat = maxLat
        self.minLon = minLon
        self.maxLon = maxLon
        self.stripHeight = height
        self.strips = strips
    }

    func contains(latitude: Double, longitude: Double) -> Bool {
        // Сначала дешёвая проверка по прямоугольнику.
        guard latitude >= minLat, latitude <= maxLat,
              longitude >= minLon, longitude <= maxLon else { return false }
        let s = min(strips.count - 1, max(0, Int((latitude - minLat) / stripHeight)))
        var inside = false
        for e in strips[s] where (e.lat1 > latitude) != (e.lat2 > latitude) {
            let crossLon = e.lon1 + (latitude - e.lat1) / (e.lat2 - e.lat1) * (e.lon2 - e.lon1)
            if longitude < crossLon { inside.toggle() }
        }
        return inside
    }
}

// MARK: - Поездки по областям

nonisolated enum RegionVisits {
    /// Сколько поездок прошло через каждую область. Считаем только велосипед и пешком.
    static func count(tracks: [Track], regions: [Region]) -> [Int64: Int] {
        let shapes = regions.map { RegionShape(rings: $0.rings) }
        var result: [Int64: Int] = [:]
        for track in tracks {
            var visited = Set<Int>()   // индексы областей, где поездка уже была
            for segment in track.analysis.segments where segment.kind == .bike || segment.kind == .walk {
                for k in segment.startIndex...segment.endIndex {
                    let point = track.points[k]
                    for (index, shape) in shapes.enumerated() where !visited.contains(index) {
                        if shape.contains(latitude: point.latitude, longitude: point.longitude) {
                            visited.insert(index)
                        }
                    }
                }
            }
            for index in visited {
                result[regions[index].id, default: 0] += 1
            }
        }
        return result
    }
}

// MARK: - Контуры для карты

/// Упрощённые контуры области (15 м, все точки карта не потянет) и точка для подписи.
nonisolated struct AreaOutline: Sendable {
    let id: Int64
    let rings: [[GeoPoint]]
    let label: GeoPoint

    static func outlines(for regions: [Region]) -> [Int64: AreaOutline] {
        var result: [Int64: AreaOutline] = [:]
        for region in regions {
            result[region.id] = AreaOutline(
                id: region.id,
                rings: region.rings.map { LineSimplifier.simplify($0, tolerance: 15) },
                label: RegionGeometry.interiorPoint(of: region.rings))
        }
        return result
    }
}
