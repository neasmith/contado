import Foundation

/// Точка на карте. Ключи lat/lon как в ответах OpenStreetMap, поэтому одна структура
/// годится и для чтения ответа сервера, и для нашего файла.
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

/// Границы храним в Documents/Areas/regions.json, чтобы качать их один раз.
nonisolated enum RegionsFile {
    static var url: URL {
        URL.documentsDirectory.appending(path: "Areas/regions.json")
    }

    static func load() -> [Region]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Region].self, from: data)
    }

    static func save(_ regions: [Region]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(regions).write(to: url, options: .atomic)
    }
}

// MARK: - Сборка из ответа OSM

nonisolated enum RegionBuilder {
    /// Провинция, в которой лежит центр Болоньи, и все коммуны (8) и кварталы (10) в ней.
    static let query = """
    [out:json][timeout:180];
    is_in(44.4939,11.3426)->.here;
    area.here["boundary"="administrative"]["admin_level"="6"]->.province;
    (
      rel(pivot.province);
      rel["boundary"="administrative"]["admin_level"~"^(8|10)$"](area.province);
    );
    out geom;
    """

    static func build(from data: Data) throws -> [Region] {
        let answer = try JSONDecoder().decode(OverpassResult.self, from: data)
        if let remark = answer.remark, remark.contains("error") {
            throw OverpassError.server(remark)
        }

        // 1. Все отношения с названием, уровнем и хотя бы одним замкнутым контуром.
        var all: [Region] = []
        for element in answer.elements where element.type == "relation" {
            guard let tags = element.tags, let name = tags["name"],
                  let level = Int(tags["admin_level"] ?? "") else { continue }
            let ways = (element.members ?? []).filter { $0.type == "way" }.compactMap(\.geometry)
            let rings = assembleRings(ways)
            guard !rings.isEmpty else { continue }
            all.append(Region(id: element.id, name: name, level: level, parentID: nil, rings: rings))
        }

        // 2. Провинция и её коммуны. Соседние коммуны (общая граница) отсеиваем:
        //    оставляем коммуну, только если точка внутри неё лежит в провинции.
        guard let province = all.first(where: { $0.level == 6 }) else {
            throw OverpassError.server("Province not found in the OpenStreetMap answer.")
        }
        let provinceShape = RegionShape(rings: province.rings)
        var result = [province]
        var comuni: [(region: Region, shape: RegionShape)] = []
        for var region in all where region.level == 8 {
            let p = interiorPoint(of: region.rings)
            guard provinceShape.contains(latitude: p.latitude, longitude: p.longitude) else { continue }
            region.parentID = province.id
            comuni.append((region, RegionShape(rings: region.rings)))
            result.append(region)
        }

        // 3. Кварталы: родитель — коммуна, в которой лежит точка внутри квартала.
        for var region in all where region.level == 10 {
            let p = interiorPoint(of: region.rings)
            guard let parent = comuni.first(where: {
                $0.shape.contains(latitude: p.latitude, longitude: p.longitude)
            }) else { continue }
            region.parentID = parent.region.id
            result.append(region)
        }
        return result
    }

    /// Граница в OSM — куски линий в случайном порядке и направлении.
    /// Берём кусок и цепляем следующий, который начинается или кончается там, где кончился наш.
    static func assembleRings(_ ways: [[GeoPoint]]) -> [[GeoPoint]] {
        var pool = ways.filter { $0.count >= 2 }
        var rings: [[GeoPoint]] = []
        while var ring = pool.popLast() {
            while ring.first != ring.last, let end = ring.last,
                  let k = pool.firstIndex(where: { $0.first == end || $0.last == end }) {
                let next = pool.remove(at: k)
                let piece = next.first == end ? next : Array(next.reversed())
                ring.append(contentsOf: piece.dropFirst())
            }
            // Незамкнувшийся контур (дыра в данных OSM) выбрасываем.
            if ring.first == ring.last, ring.count >= 4 {
                rings.append(ring)
            }
        }
        return rings
    }

    /// Точка гарантированно внутри области: проводим горизонтальную линию через середину
    /// и берём середину самого широкого участка, который лежит внутри.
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

// MARK: - Линии границ для карты

nonisolated struct BorderLine: Sendable, Identifiable {
    let id: String
    let level: Int
    let points: [GeoPoint]

    /// Упрощаем до 15 м: все точки границ карта нарисовать не потянет.
    static func lines(for regions: [Region]) -> [BorderLine] {
        var lines: [BorderLine] = []
        for region in regions {
            for (index, ring) in region.rings.enumerated() {
                lines.append(BorderLine(id: "\(region.id)-\(index)", level: region.level,
                                        points: LineSimplifier.simplify(ring, tolerance: 15)))
            }
        }
        return lines
    }
}
