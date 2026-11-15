import Foundation

/// Точка на карте. Ключи lat/lon — короткие, так файлы меньше.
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
    /// Пусто — контур пока неизвестен (коммуна в нескачанном регионе).
    let rings: [[GeoPoint]]

    var hasShape: Bool { !rings.isEmpty }
}

// MARK: - Точка внутри области

nonisolated enum RegionGeometry {
    /// Точка гарантированно внутри области: проводим горизонтальную линию через середину
    /// и берём середину самого широкого участка, который лежит внутри. Нужна для подписи на карте.
    static func interiorPoint(of rings: [[GeoPoint]]) -> GeoPoint {
        // Самое высокое кольцо (по широте). Размах каждого кольца считаем один раз:
        // у Италии больше тысячи островков, и пересчитывать каждый раз — заметно долго.
        var main: [GeoPoint] = []
        var mainLow = 0.0, mainHigh = 0.0
        var bestSpan = -1.0
        for ring in rings where !ring.isEmpty {
            var low = Double.infinity, high = -Double.infinity
            for point in ring {
                low = min(low, point.latitude)
                high = max(high, point.latitude)
            }
            if high - low > bestSpan {
                bestSpan = high - low
                main = ring
                mainLow = low
                mainHigh = high
            }
        }
        // Крошечный сдвиг, чтобы линия не прошла ровно через вершину.
        let lat = (mainLow + mainHigh) / 2 + 1e-9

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
        var result: [Int64: Int] = [:]
        for ids in perTrack(tracks: tracks, regions: regions).values {
            for id in ids { result[id, default: 0] += 1 }
        }
        return result
    }

    /// Через какие области прошла каждая поездка: признак поездки (visitKey) → номера областей
    /// (у поездки без велосипеда и пешком — пустой список, но она всё равно в ответе).
    /// Считаем куски на велосипеде и пешком и восстановленные пропуски.
    /// Областей тысячи, поэтому: 1) берём только те, чья рамка задевает рамку поездок;
    /// 2) раскладываем их по клеткам 0,1° × 0,1° — для точки трека проверяем только области своей клетки.
    static func perTrack(tracks: [Track], regions: [Region]) -> [String: [Int64]] {
        // Рамка всех точек, которые считаем.
        var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0
        for track in tracks {
            for point in countedPoints(of: track) {
                minLat = min(minLat, point.latitude)
                maxLat = max(maxLat, point.latitude)
                minLon = min(minLon, point.longitude)
                maxLon = max(maxLon, point.longitude)
            }
        }
        var result: [String: [Int64]] = [:]
        for track in tracks { result[track.visitKey] = [] }
        guard minLat <= maxLat else { return result }

        // Только области, которые могут задеть поездки.
        var shaped: [Region] = []
        for region in regions where region.hasShape {
            var rLat0 = 90.0, rLat1 = -90.0, rLon0 = 180.0, rLon1 = -180.0
            for ring in region.rings {
                for p in ring {
                    rLat0 = min(rLat0, p.latitude)
                    rLat1 = max(rLat1, p.latitude)
                    rLon0 = min(rLon0, p.longitude)
                    rLon1 = max(rLon1, p.longitude)
                }
            }
            if rLat1 >= minLat && rLat0 <= maxLat && rLon1 >= minLon && rLon0 <= maxLon {
                shaped.append(region)
            }
        }
        let shapes = shaped.map { RegionShape(rings: $0.rings) }

        let cell = 0.1
        func key(_ row: Int, _ column: Int) -> Int64 { Int64(row) << 32 | Int64(UInt32(bitPattern: Int32(column))) }
        var grid: [Int64: [Int]] = [:]
        for (index, shape) in shapes.enumerated() {
            for row in Int((shape.minLat / cell).rounded(.down))...Int((shape.maxLat / cell).rounded(.down)) {
                for column in Int((shape.minLon / cell).rounded(.down))...Int((shape.maxLon / cell).rounded(.down)) {
                    grid[key(row, column), default: []].append(index)
                }
            }
        }

        for track in tracks {
            var visited = Set<Int>()   // индексы областей, где поездка уже была
            for point in countedPoints(of: track) {
                let row = Int((point.latitude / cell).rounded(.down))
                let column = Int((point.longitude / cell).rounded(.down))
                for index in grid[key(row, column)] ?? [] where !visited.contains(index) {
                    if shapes[index].contains(latitude: point.latitude, longitude: point.longitude) {
                        visited.insert(index)
                    }
                }
            }
            result[track.visitKey] = visited.map { shaped[$0].id }.sorted()
        }
        return result
    }

    /// Точки поездки, которые считаем: на велосипеде, пешком и восстановленные пропуски.
    private static func countedPoints(of track: Track) -> [GeoPoint] {
        var result: [GeoPoint] = []
        for segment in track.analysis.segments where segment.kind == .bike || segment.kind == .walk {
            for k in segment.startIndex...segment.endIndex {
                result.append(GeoPoint(latitude: track.points[k].latitude, longitude: track.points[k].longitude))
            }
        }
        for gap in track.restored {
            result += gap.points
        }
        return result
    }
}

/// Через какие коммуны и области выше прошла каждая поездка: Documents/Areas/visits.json.
/// Считается один раз на поездку; заново — только когда обновились данные карты.
nonisolated struct VisitsFile: Codable, Sendable {
    var dataVersion: String
    var rides: [String: [Int64]]

    static var url: URL { URL.documentsDirectory.appending(path: "Areas/visits.json") }

    /// Сохранённые поездки, если файл для этих же данных карты.
    static func load(dataVersion: String) -> [String: [Int64]] {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(VisitsFile.self, from: data),
              file.dataVersion == dataVersion else { return [:] }
        return file.rides
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

// MARK: - Контуры для карты

/// Упрощённые контуры области и точка для подписи. Чем крупнее область, тем грубее контур:
/// регион смотрят издалека, там 300 м не видно, а точек в разы меньше — карта не тормозит.
nonisolated struct AreaOutline: Sendable {
    let id: Int64
    let rings: [[GeoPoint]]
    let label: GeoPoint

    static func tolerance(for level: Int) -> Double {
        switch level {
        case ...4: return 300     // страна и регионы
        case 6: return 100        // провинции
        default: return 15        // коммуны и кварталы
        }
    }

    /// Острова меньше этого (м) на карте не рисуем: у Сардинии их сотни, у всей Италии — больше
    /// тысячи, и каждый — отдельная фигура на карте. Издалека их всё равно не видно.
    static func minimumRingSize(for level: Int) -> Double {
        switch level {
        case ...4: return 2000    // страна и регионы
        case 6: return 1000       // провинции
        default: return 0         // коммуны и кварталы — всё
        }
    }

    /// Размер кольца: диагональ прямоугольника вокруг него, м.
    static func size(of ring: [GeoPoint]) -> Double {
        guard let first = ring.first else { return 0 }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for p in ring {
            minLat = min(minLat, p.latitude)
            maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude)
            maxLon = max(maxLon, p.longitude)
        }
        let ky = 111_320.0
        let kx = ky * cos(minLat * .pi / 180)
        return (((maxLat - minLat) * ky) * ((maxLat - minLat) * ky)
                + ((maxLon - minLon) * kx) * ((maxLon - minLon) * kx)).squareRoot()
    }

    static func outlines(for regions: [Region]) -> [Int64: AreaOutline] {
        var result: [Int64: AreaOutline] = [:]
        for region in regions where region.hasShape {
            let tolerance = tolerance(for: region.level)
            let minimum = minimumRingSize(for: region.level)
            var rings: [[GeoPoint]] = []
            var largest: [GeoPoint] = []
            var largestSize = -1.0
            for ring in region.rings {
                let ringSize = size(of: ring)
                if ringSize > largestSize {
                    largestSize = ringSize
                    largest = ring
                }
                guard ringSize >= minimum else { continue }
                let simple = LineSimplifier.simplify(ring, tolerance: tolerance)
                if simple.count >= 4 { rings.append(simple) }   // меньше 4 точек — уже не фигура
            }
            // Совсем маленькая область (одни островки) — оставляем её самое большое кольцо как есть.
            if rings.isEmpty, !largest.isEmpty { rings = [largest] }
            result[region.id] = AreaOutline(id: region.id, rings: rings,
                                            label: RegionGeometry.interiorPoint(of: region.rings))
        }
        return result
    }
}
