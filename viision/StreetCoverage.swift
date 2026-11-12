//
//  StreetCoverage.swift
//  viision
//
//  Сколько улиц пройдено. Режем улицы на кусочки по 10 м и смотрим,
//  проходил ли рядом трек и в ту же сторону. Правила — как в прототипе на Python.
//  Заодно считаем, сколько разных поездок прошло по каждому кусочку, — это тепловая карта
//  в Activities (StreetHeat.swift).
//

import Foundation

/// Итог по одной области.
nonisolated struct AreaCoverage: Codable, Sendable {
    var total = 0.0          // м: длина всех улиц области
    var covered = 0.0        // м: из них пройдено
    var streets = 0          // улиц с названием
    var streetsDone = 0      // из них пройдено от 90% длины

    var percent: Double { total > 0 ? covered / total * 100 : 0 }

    mutating func add(_ other: AreaCoverage) {
        total += other.total
        covered += other.covered
        streets += other.streets
        streetsDone += other.streetsDone
    }
}

// MARK: - Точки треков

/// Точка трека для подсчёта: где была и куда двигалась.
nonisolated struct TrackSample: Sendable {
    let latitude: Double
    let longitude: Double
    let bearing: Double      // направление движения в градусах
    let ride: Int32          // номер поездки в списке: точки одной поездки идут подряд
}

nonisolated enum TrackSamples {
    /// Точки треков (только велосипед и пешком) каждые 5 м внутри прямоугольника области.
    /// В Komoot точки идут примерно через 10 м, поэтому добавляем промежуточные.
    static func make(from tracks: [Track], inside region: Region) -> [TrackSample] {
        let shape = RegionShape(rings: region.rings)
        let margin = 0.001   // ≈ 100 м: точки чуть за границей тоже пригодятся
        var samples: [TrackSample] = []
        for (ride, track) in tracks.enumerated() {
            let points = track.points
            for segment in track.analysis.segments where segment.kind == .bike || segment.kind == .walk {
                guard segment.endIndex > segment.startIndex else { continue }
                for k in segment.startIndex..<segment.endIndex {
                    let a = points[k], b = points[k + 1]
                    // Дыра в записи: как двигался между этими точками — неизвестно.
                    guard b.time.timeIntervalSince(a.time) <= Thresholds.gap else { continue }
                    guard a.latitude >= shape.minLat - margin, a.latitude <= shape.maxLat + margin,
                          a.longitude >= shape.minLon - margin, a.longitude <= shape.maxLon + margin
                    else { continue }

                    let ky = StreetCoverage.metersPerDegree
                    let kx = ky * cos(a.latitude * .pi / 180)
                    let dx = (b.longitude - a.longitude) * kx
                    let dy = (b.latitude - a.latitude) * ky
                    let length = (dx * dx + dy * dy).squareRoot()
                    guard length > 0 else { continue }
                    let bearing = atan2(dy, dx) * 180 / .pi
                    let n = max(1, Int((length / StreetCoverage.sampleSpacing).rounded(.up)))
                    for i in 0..<n {
                        let f = Double(i) / Double(n)
                        samples.append(TrackSample(latitude: a.latitude + (b.latitude - a.latitude) * f,
                                                   longitude: a.longitude + (b.longitude - a.longitude) * f,
                                                   bearing: bearing, ride: Int32(ride)))
                    }
                }
            }
        }
        return samples
    }
}

// MARK: - Подсчёт

nonisolated enum StreetCoverage {
    static let metersPerDegree = 6_371_000.0 * .pi / 180   // ≈ 111 км на градус широты
    static let pieceLength = 10.0      // м: на такие кусочки режем улицы
    static let sampleSpacing = 5.0     // м: шаг точек трека
    static let tolerance = 15.0        // м: насколько далеко от улицы может быть точка
    static let maxAngle = 30.0         // градусов: двигался вдоль улицы, а не поперёк
    static let cellSize = 25.0         // м: клетка сетки для быстрого поиска
    static let doneShare = 0.9         // улица пройдена, если пройдено 90% её длины
    // Параллельные линии одной улицы (см. шаг 3):
    static let mergeAngle = 20.0       // градусов: линии идут рядом в одну сторону
    static let mergeSameName = 30.0    // м: две половины проезжей части с одним названием
    static let mergeAlongside = 20.0   // м: велодорожка, дорожка, проезд или линия без названия вдоль улицы
    static let minStretch = 25.0       // м: меньше по длинной линии — обрывок на повороте, а не проезд

    /// Настоящие улицы. Остальные типы (service, footway, cycleway, path, track) — дорожки и проезды:
    /// если они идут вдоль улицы, они часть этой улицы.
    static let roadKinds: Set<String> = [
        "residential", "living_street", "pedestrian", "unclassified", "road",
        "tertiary", "tertiary_link", "secondary", "secondary_link", "primary", "primary_link",
    ]

    /// Кусочек улицы в плоских координатах (метры от центра коммуны).
    nonisolated struct Piece: Sendable {
        let ax, ay, bx, by: Double
        let length: Double
        let bearing: Double
        let street: Int32       // номер улицы в списке названий
        let district: Int16     // номер квартала или −1
        let way: Int32          // номер линии в списке ways
    }

    /// Итог подсчёта по городу: проценты города и кварталов и пройденные куски улиц для карты.
    nonisolated struct Result: Sendable {
        let areas: [Int64: AreaCoverage]    // номер области → итог
        let covered: [[GeoPoint]]           // пройденные куски: линии из точек
        let counts: [Int]                   // сколько поездок прошло по каждому куску (тот же порядок)
    }

    /// Покрытие одной коммуны и её кварталов.
    static func compute(comune: Region, districts: [Region],
                        ways: [StreetWay], samples: [TrackSample]) -> Result {
        let shape = RegionShape(rings: comune.rings)
        let districtShapes = districts.map { RegionShape(rings: $0.rings) }

        // Плоские координаты в метрах вокруг центра коммуны: на таком масштабе Земля почти плоская.
        let lat0 = (shape.minLat + shape.maxLat) / 2
        let lon0 = (shape.minLon + shape.maxLon) / 2
        let ky = metersPerDegree
        let kx = ky * cos(lat0 * .pi / 180)

        // 1. Режем улицы на кусочки ≤ 10 м. Кусочек относится к коммуне (и кварталу),
        //    если его середина внутри, — так улицы на границе делятся между соседями.
        var pieces: [Piece] = []
        var streetNames: [String] = []          // название улицы или «#номер» у безымянной линии
        var streetNumber: [String: Int32] = [:]
        let wayIsRoad = ways.map { roadKinds.contains($0.kind) }
        var wayLength = [Double](repeating: 0, count: ways.count)
        for (wayIndex, way) in ways.enumerated() {
            let key = way.name ?? "#\(way.id)"
            let street: Int32
            if let known = streetNumber[key] {
                street = known
            } else {
                street = Int32(streetNames.count)
                streetNumber[key] = street
                streetNames.append(key)
            }
            let count = way.coords.count / 2
            guard count >= 2 else { continue }
            for i in 0..<(count - 1) {
                let lat1 = way.coords[2 * i], lon1 = way.coords[2 * i + 1]
                let lat2 = way.coords[2 * i + 2], lon2 = way.coords[2 * i + 3]
                let x1 = (lon1 - lon0) * kx, y1 = (lat1 - lat0) * ky
                let x2 = (lon2 - lon0) * kx, y2 = (lat2 - lat0) * ky
                let length = hypot(x2 - x1, y2 - y1)
                guard length > 0 else { continue }
                let bearing = atan2(y2 - y1, x2 - x1) * 180 / .pi
                let n = max(1, Int((length / pieceLength).rounded(.up)))
                for j in 0..<n {
                    let f1 = Double(j) / Double(n)
                    let f2 = Double(j + 1) / Double(n)
                    let fm = (f1 + f2) / 2
                    let midLat = lat1 + (lat2 - lat1) * fm
                    let midLon = lon1 + (lon2 - lon1) * fm
                    guard shape.contains(latitude: midLat, longitude: midLon) else { continue }
                    let district = districtShapes.firstIndex(where: {
                        $0.contains(latitude: midLat, longitude: midLon)
                    }) ?? -1
                    pieces.append(Piece(ax: x1 + (x2 - x1) * f1, ay: y1 + (y2 - y1) * f1,
                                        bx: x1 + (x2 - x1) * f2, by: y1 + (y2 - y1) * f2,
                                        length: length / Double(n), bearing: bearing,
                                        street: street, district: Int16(district), way: Int32(wayIndex)))
                    wayLength[wayIndex] += length / Double(n)
                }
            }
        }

        // 2. Сетка: для каждой клетки 25×25 м — какие кусочки её задевают.
        //    Тогда для точки трека проверяем только кусочки из соседних клеток, а не все.
        let minX = (shape.minLon - lon0) * kx - cellSize
        let minY = (shape.minLat - lat0) * ky - cellSize
        let maxX = (shape.maxLon - lon0) * kx + cellSize
        let maxY = (shape.maxLat - lat0) * ky + cellSize
        let columns = Int((maxX - minX) / cellSize) + 1
        let rows = Int((maxY - minY) / cellSize) + 1
        func column(_ x: Double) -> Int { min(columns - 1, max(0, Int((x - minX) / cellSize))) }
        func row(_ y: Double) -> Int { min(rows - 1, max(0, Int((y - minY) / cellSize))) }

        // Сначала считаем, сколько кусочков в каждой клетке, потом раскладываем их подряд в один массив:
        // кусочки клетки c лежат в cellPieces[cellStart[c] ..< cellStart[c + 1]].
        var cellStart = [Int](repeating: 0, count: columns * rows + 1)
        for p in pieces {
            for cx in column(min(p.ax, p.bx))...column(max(p.ax, p.bx)) {
                for cy in row(min(p.ay, p.by))...row(max(p.ay, p.by)) {
                    cellStart[cy * columns + cx + 1] += 1
                }
            }
        }
        for c in 0..<(columns * rows) {
            cellStart[c + 1] += cellStart[c]
        }
        var cellNext = cellStart
        var cellPieces = [Int32](repeating: 0, count: cellStart[columns * rows])
        for (index, p) in pieces.enumerated() {
            for cx in column(min(p.ax, p.bx))...column(max(p.ax, p.bx)) {
                for cy in row(min(p.ay, p.by))...row(max(p.ay, p.by)) {
                    let c = cy * columns + cx
                    cellPieces[cellNext[c]] = Int32(index)
                    cellNext[c] += 1
                }
            }
        }

        // 3. Параллельные линии одной улицы склеиваем в одну: две половины проезжей части,
        //    велодорожка и дорожки вдоль неё, боковой проезд — это одна улица.
        //    Кусочек «прячется» за ближайшим параллельным кусочком более главной линии
        //    (улица главнее дорожки, длинная линия — короткой). Спрятанные не входят во «всего»
        //    и не рисуются, а поездка по ним засчитывается главному кусочку.
        //    Две разные улицы с названиями не склеиваем, даже если они рядом.
        func outranks(_ a: Int, _ b: Int) -> Bool {      // линия a главнее линии b
            if wayIsRoad[a] != wayIsRoad[b] { return wayIsRoad[a] }
            if wayLength[a] != wayLength[b] { return wayLength[a] > wayLength[b] }
            return a < b
        }
        func isNamed(_ p: Piece) -> Bool { !streetNames[Int(p.street)].hasPrefix("#") }
        var parent = [Int32](repeating: -1, count: pieces.count)     // −1 — кусочек главный
        for (index, p) in pieces.enumerated() {
            let mx = (p.ax + p.bx) / 2, my = (p.ay + p.by) / 2
            let pWay = Int(p.way)
            let pNamed = isNamed(p)
            let cx = column(mx), cy = row(my)
            var best = -1
            var bestDistance = Double.infinity
            // 30 м больше клетки, поэтому смотрим на две клетки в каждую сторону.
            for gx in max(0, cx - 2)...min(columns - 1, cx + 2) {
                for gy in max(0, cy - 2)...min(rows - 1, cy + 2) {
                    let c = gy * columns + gx
                    for k in cellStart[c]..<cellStart[c + 1] {
                        let other = Int(cellPieces[k])
                        let q = pieces[other]
                        let qWay = Int(q.way)
                        guard qWay != pWay, outranks(qWay, pWay),
                              angleDifference(p.bearing, q.bearing) <= mergeAngle else { continue }
                        let limit: Double
                        if pNamed && q.street == p.street {
                            limit = mergeSameName
                        } else if !wayIsRoad[pWay] || !wayIsRoad[qWay] || !pNamed || !isNamed(q) {
                            limit = mergeAlongside
                        } else {
                            continue
                        }
                        let d = distance(mx, my, to: q)
                        if d <= limit && d < bestDistance {
                            best = other
                            bestDistance = d
                        }
                    }
                }
            }
            parent[index] = Int32(best)
        }
        // Главный кусочек для каждого: идём по цепочке «прячется за» до конца.
        // Цепочка не может замкнуться: каждый следующий кусочек — на более главной линии.
        var root = [Int32](repeating: 0, count: pieces.count)
        for index in pieces.indices {
            var r = index
            var steps = 0
            while parent[r] >= 0 && steps < 100 {
                r = Int(parent[r])
                steps += 1
            }
            root[index] = Int32(r)
        }
        // Длина видимой (главной) части каждой линии — для отсева обрывков.
        var shownLength = [Double](repeating: 0, count: ways.count)
        for (index, p) in pieces.enumerated() where Int(root[index]) == index {
            shownLength[Int(p.way)] += p.length
        }

        // 4. Точки треков. Кусочек пройден, если точка ближе 15 м
        //    и двигался вдоль него (разница направлений до 30°, в любую сторону).
        //    Засчитываем главному кусочку и считаем разные поездки: точки одной поездки идут подряд,
        //    поэтому достаточно помнить, какая поездка засчитала кусочек последней.
        var rides = [Int32](repeating: 0, count: pieces.count)
        var lastRide = [Int32](repeating: -1, count: pieces.count)
        var currentRide: Int32 = -1
        var matched: [Int] = []              // главные кусочки, засчитанные текущей поездке
        // Поездка закончилась: убираем обрывки. Если по длинной линии проехали меньше 25 м,
        // это поворот или шум GPS у перекрёстка, а не проезд по улице.
        // Короткую линию (переулок в 20 м), пройденную целиком, оставляем.
        func finishRide() {
            var doneByWay: [Int32: Double] = [:]
            for i in matched {
                doneByWay[pieces[i].way, default: 0] += pieces[i].length
            }
            for i in matched {
                let way = pieces[i].way
                let done = doneByWay[way] ?? 0
                if done < minStretch && done < shownLength[Int(way)] - pieceLength / 2 {
                    rides[i] -= 1
                }
            }
            matched.removeAll(keepingCapacity: true)
        }
        for sample in samples {
            if sample.ride != currentRide {
                finishRide()
                currentRide = sample.ride
            }
            let x = (sample.longitude - lon0) * kx
            let y = (sample.latitude - lat0) * ky
            guard x >= minX, x <= maxX, y >= minY, y <= maxY else { continue }
            let cx = column(x), cy = row(y)
            // 15 м меньше клетки, поэтому хватает своей клетки и соседних.
            for gx in max(0, cx - 1)...min(columns - 1, cx + 1) {
                for gy in max(0, cy - 1)...min(rows - 1, cy + 1) {
                    let c = gy * columns + gx
                    for k in cellStart[c]..<cellStart[c + 1] {
                        let index = Int(cellPieces[k])
                        let target = Int(root[index])
                        guard lastRide[target] != sample.ride else { continue }
                        let piece = pieces[index]
                        guard distance(x, y, to: piece) <= tolerance,
                              angleDifference(sample.bearing, piece.bearing) <= maxAngle else { continue }
                        lastRide[target] = sample.ride
                        rides[target] += 1
                        matched.append(target)
                    }
                }
            }
        }
        finishRide()

        // 5. Итоги: коммуна, кварталы, улицы (пройдена — от 90% длины). Только главные кусочки:
        //    улица с велодорожкой и тротуарами входит во «всего» один раз.
        var comuneResult = AreaCoverage()
        var districtResults = [AreaCoverage](repeating: AreaCoverage(), count: districts.count)
        var streetTotal = [Double](repeating: 0, count: streetNames.count)
        var streetCovered = [Double](repeating: 0, count: streetNames.count)
        // Улица внутри квартала: ключ = номер квартала × число улиц + номер улицы.
        var districtStreetTotal: [Int: Double] = [:]
        var districtStreetCovered: [Int: Double] = [:]
        for (index, piece) in pieces.enumerated() where Int(root[index]) == index {
            let done = rides[index] > 0 ? piece.length : 0
            let s = Int(piece.street)
            comuneResult.total += piece.length
            comuneResult.covered += done
            streetTotal[s] += piece.length
            streetCovered[s] += done
            if piece.district >= 0 {
                let d = Int(piece.district)
                districtResults[d].total += piece.length
                districtResults[d].covered += done
                let key = d * streetNames.count + s
                districtStreetTotal[key, default: 0] += piece.length
                districtStreetCovered[key, default: 0] += done
            }
        }
        // Улицами считаем только линии с названием: безымянная дорожка в парке — не «улица».
        for s in streetNames.indices where streetTotal[s] > 0 && !streetNames[s].hasPrefix("#") {
            comuneResult.streets += 1
            if streetCovered[s] >= streetTotal[s] * doneShare { comuneResult.streetsDone += 1 }
        }
        for (key, total) in districtStreetTotal where !streetNames[key % streetNames.count].hasPrefix("#") {
            let d = key / streetNames.count
            districtResults[d].streets += 1
            if (districtStreetCovered[key] ?? 0) >= total * doneShare { districtResults[d].streetsDone += 1 }
        }

        var result: [Int64: AreaCoverage] = [comune.id: comuneResult]
        for (d, district) in districts.enumerated() {
            result[district.id] = districtResults[d]
        }

        // 6. Пройденные куски для карты. Соседние пройденные кусочки, у которых конец одного —
        //    начало другого и одинаковое число поездок, склеиваем в одну линию;
        //    лишние точки на прямых убираем. Спрятанные (параллельные) кусочки не рисуем.
        var lines: [[GeoPoint]] = []
        var counts: [Int] = []
        var run: [GeoPoint] = []
        var runCount = 0
        var last: Piece?
        func point(_ x: Double, _ y: Double) -> GeoPoint {
            GeoPoint(latitude: y / ky + lat0, longitude: x / kx + lon0)
        }
        func finish() {
            if run.count >= 2 {
                lines.append(LineSimplifier.simplify(run, tolerance: 1))
                counts.append(runCount)
            }
            run = []
        }
        for (index, piece) in pieces.enumerated() {
            let count = Int(root[index]) == index ? Int(rides[index]) : 0
            guard count > 0 else {
                finish()
                last = nil
                continue
            }
            if let previous = last, count == runCount,
               abs(previous.bx - piece.ax) < 0.01, abs(previous.by - piece.ay) < 0.01 {
                run.append(point(piece.bx, piece.by))
            } else {
                finish()
                run = [point(piece.ax, piece.ay), point(piece.bx, piece.by)]
                runCount = count
            }
            last = piece
        }
        finish()

        return Result(areas: result, covered: lines, counts: counts)
    }

    /// Расстояние от точки до кусочка (до ближайшей точки отрезка), м.
    static func distance(_ x: Double, _ y: Double, to p: Piece) -> Double {
        let dx = p.bx - p.ax, dy = p.by - p.ay
        let length2 = dx * dx + dy * dy
        let t = length2 > 0 ? max(0, min(1, ((x - p.ax) * dx + (y - p.ay) * dy) / length2)) : 0
        let qx = p.ax + t * dx - x, qy = p.ay + t * dy - y
        return (qx * qx + qy * qy).squareRoot()
    }

    /// Разница направлений без учёта стороны: 0…90°. Туда и обратно — одно и то же.
    static func angleDifference(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 180)
        return min(d, 180 - d)
    }
}

// MARK: - Файл с результатами

/// Посчитанные проценты: для каких поездок и по каким данным улиц.
/// Если и поездки, и данные те же — при запуске ничего не считаем.
nonisolated struct CoverageCache: Codable, Sendable {
    let trackIDs: [String]
    let dataVersion: String
    let areas: [Int64: AreaCoverage]
}

/// Пройденные куски улиц одного города: Documents/Areas/covered-<номер>.json.
/// Как и проценты, помнит, для каких поездок и каких данных посчитаны.
/// Для тепловой карты в Activities — ещё число поездок по каждому куску и граница города.
nonisolated struct CoveredFile: Codable, Sendable {
    let trackIDs: [String]
    let dataVersion: String
    let lines: [[GeoPoint]]
    let counts: [Int]?              // нет в файлах старых версий — тогда считаем заново
    let border: [[GeoPoint]]?       // граница города, упрощённая до 10 м
    let version: Int?               // по какому правилу посчитано (currentVersion)

    /// Правило подсчёта. Поменялось — все города считаются заново.
    /// 2 — параллельные линии одной улицы склеены, обрывки на поворотах убраны.
    static let currentVersion = 2

    static func url(city: Int64) -> URL {
        URL.documentsDirectory.appending(path: "Areas/covered-\(city).json")
    }

    static func load(city: Int64) -> CoveredFile? {
        guard let data = try? Data(contentsOf: url(city: city)) else { return nil }
        return try? JSONDecoder().decode(CoveredFile.self, from: data)
    }

    func save(city: Int64) {
        let target = Self.url(city: city)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: target, options: .atomic)
    }

    /// Есть ли свежий файл для этих поездок и этих данных.
    static func isFresh(city: Int64, trackIDs: [String], dataVersion: String) -> Bool {
        guard let file = load(city: city), file.counts != nil, file.border != nil,
              file.version == currentVersion else { return false }
        return file.trackIDs == trackIDs && file.dataVersion == dataVersion
    }
}

nonisolated enum CoverageFile {
    static var url: URL {
        URL.documentsDirectory.appending(path: "Areas/coverage.json")
    }

    static func load() -> CoverageCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CoverageCache.self, from: data)
    }

    static func save(_ cache: CoverageCache) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(cache).write(to: url, options: .atomic)
    }
}
