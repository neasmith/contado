//
//  StreetCoverage.swift
//  viision
//
//  Сколько улиц пройдено. Режем улицы на кусочки по 10 м. Каждую поездку привязываем к сети улиц
//  (MapMatching.swift) — получаем путь, по которому реально можно было проехать, — и отмечаем
//  кусочки на этом пути. Заодно считаем, сколько разных поездок прошло по каждому кусочку:
//  это тепловая карта в Activities (StreetHeat.swift).
//  Привязка каждой поездки запоминается (MatchFile): новая поездка привязывается один раз.
//

import Foundation

/// Итог по одной области.
nonisolated struct AreaCoverage: Codable, Sendable {
    var total = 0.0          // м: длина всех улиц области
    var covered = 0.0        // м: из них пройдено
    var streets = 0          // улиц с названием
    var streetsDone = 0      // из них пройдено от 75% длины

    var percent: Double { total > 0 ? covered / total * 100 : 0 }

    mutating func add(_ other: AreaCoverage) {
        total += other.total
        covered += other.covered
        streets += other.streets
        streetsDone += other.streetsDone
    }
}

// MARK: - Точки треков

nonisolated enum TrackSamples {
    static let spacing = 10.0      // м: точку ближе к предыдущей пропускаем — привязке она ничего не даёт

    /// Цепочки точек одной поездки около области — для привязки к улицам.
    /// Только велосипед и пешком. Цепочка рвётся на дырах в записи, на машине или поезде
    /// и там, где поездка уходит из области.
    static func chains(of track: Track, inside region: Region) -> [[GeoPoint]] {
        var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0
        for ring in region.rings {
            for p in ring {
                minLat = min(minLat, p.latitude)
                maxLat = max(maxLat, p.latitude)
                minLon = min(minLon, p.longitude)
                maxLon = max(maxLon, p.longitude)
            }
        }
        let margin = 0.002       // ≈ 200 м: точки чуть за границей помогают привязать начало и конец
        let ky = StreetCoverage.metersPerDegree
        let points = track.points

        var result: [[GeoPoint]] = []
        var chain: [GeoPoint] = []
        var last: TrackPoint?
        func finish() {
            if chain.count >= 2 { result.append(chain) }
            chain = []
            last = nil
        }
        for segment in track.analysis.segments {
            guard segment.kind == .bike || segment.kind == .walk, segment.endIndex > segment.startIndex else {
                finish()
                continue
            }
            for k in segment.startIndex...segment.endIndex {
                let p = points[k]
                guard p.latitude >= minLat - margin, p.latitude <= maxLat + margin,
                      p.longitude >= minLon - margin, p.longitude <= maxLon + margin else {
                    finish()
                    continue
                }
                if let previous = last {
                    if p.time.timeIntervalSince(previous.time) > Thresholds.gap {
                        finish()        // дыра в записи: как двигался — неизвестно
                    } else {
                        let kx = ky * cos(p.latitude * .pi / 180)
                        let dx = (p.longitude - previous.longitude) * kx
                        let dy = (p.latitude - previous.latitude) * ky
                        if (dx * dx + dy * dy).squareRoot() < spacing { continue }
                    }
                }
                chain.append(GeoPoint(latitude: p.latitude, longitude: p.longitude))
                last = p
            }
        }
        finish()
        return result
    }
}

// MARK: - Подсчёт

nonisolated enum StreetCoverage {
    static let metersPerDegree = 6_371_000.0 * .pi / 180   // ≈ 111 км на градус широты
    static let pieceLength = 10.0      // м: на такие кусочки режем улицы
    static let cellSize = 25.0         // м: клетка сетки для быстрого поиска кусочков
    static let doneShare = 0.75        // улица пройдена, если пройдено 75% её длины
    // Параллельные линии одной улицы (см. шаг 3) — для процентов:
    static let mergeAngle = 20.0       // градусов: линии идут рядом в одну сторону
    static let mergeSameName = 30.0    // м: две половины проезжей части с одним названием
    static let mergeAlongside = 25.0   // м: велодорожка, дорожка, проезд или линия без названия вдоль улицы
    static let minStretch = 25.0       // м: короче — перемычка-дорожка у перекрёстка, её не считаем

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

    /// Поездка для подсчёта: уже привязанная раньше (known — номера пройденных кусочков)
    /// или цепочки точек, которые надо привязать.
    nonisolated struct RideInput: Sendable {
        let id: String
        let chains: [[GeoPoint]]
        let known: [Int32]?
    }

    /// Итог подсчёта по городу: проценты города и кварталов и пройденные куски улиц для карты.
    nonisolated struct Result: Sendable {
        let areas: [Int64: AreaCoverage]    // номер области → итог
        let covered: [[GeoPoint]]           // пройденные куски: линии из точек
        let counts: [Int]                   // сколько поездок прошло по каждому куску (тот же порядок)
        let matched: [String: [Int32]]      // поездка → пройденные кусочки (чтобы запомнить)
    }

    /// Покрытие одной коммуны и её кварталов.
    static func compute(comune: Region, districts: [Region],
                        ways: [StreetWay], rides: [RideInput]) -> Result {
        let shape = RegionShape(rings: comune.rings)
        let districtShapes = districts.map { RegionShape(rings: $0.rings) }

        // Плоские координаты в метрах вокруг центра коммуны: на таком масштабе Земля почти плоская.
        let lat0 = (shape.minLat + shape.maxLat) / 2
        let lon0 = (shape.minLon + shape.maxLon) / 2
        let ky = metersPerDegree
        let kx = ky * cos(lat0 * .pi / 180)

        // 1. Сеть улиц и кусочки. Каждый отрезок линии (между соседними точками) — ребро сети;
        //    одинаковые точки разных линий — один узел, так линии соединяются на перекрёстках.
        //    Отрезок режем на кусочки ≤ 10 м. Кусочек относится к коммуне (и кварталу),
        //    если его середина внутри, — так улицы на границе делятся между соседями.
        var pieces: [Piece] = []
        var streetNames: [String] = []          // название улицы или «#номер» у безымянной линии
        var streetNumber: [String: Int32] = [:]
        let wayIsRoad = ways.map { roadKinds.contains($0.kind) }
        var wayLength = [Double](repeating: 0, count: ways.count)
        var nodeNumber: [Int64: Int32] = [:]
        var edges: [StreetEdge] = []
        var edgeFirstSlot: [Int32] = []          // кусочки отрезка e: slotPiece[edgeFirstSlot[e] ..< + edgeSlots[e]]
        var edgeSlots: [Int32] = []
        var slotPiece: [Int32] = []              // номер кусочка или −1, если он вне коммуны
        func node(_ lat: Double, _ lon: Double) -> Int32 {
            // Координаты в файле — миллионные доли градуса, поэтому одна и та же точка OSM
            // в разных линиях даёт ровно одинаковый ключ.
            let key = Int64((lat * 1_000_000).rounded()) &* 1_000_000_000 &+ Int64((lon * 1_000_000).rounded())
            if let known = nodeNumber[key] { return known }
            let number = Int32(nodeNumber.count)
            nodeNumber[key] = number
            return number
        }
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

                edges.append(StreetEdge(a: node(lat1, lon1), b: node(lat2, lon2),
                                        ax: x1, ay: y1, bx: x2, by: y2, length: length, way: Int32(wayIndex)))
                edgeFirstSlot.append(Int32(slotPiece.count))
                edgeSlots.append(Int32(n))

                for j in 0..<n {
                    let f1 = Double(j) / Double(n)
                    let f2 = Double(j + 1) / Double(n)
                    let fm = (f1 + f2) / 2
                    let midLat = lat1 + (lat2 - lat1) * fm
                    let midLon = lon1 + (lon2 - lon1) * fm
                    guard shape.contains(latitude: midLat, longitude: midLon) else {
                        slotPiece.append(-1)
                        continue
                    }
                    let district = districtShapes.firstIndex(where: {
                        $0.contains(latitude: midLat, longitude: midLon)
                    }) ?? -1
                    slotPiece.append(Int32(pieces.count))
                    pieces.append(Piece(ax: x1 + (x2 - x1) * f1, ay: y1 + (y2 - y1) * f1,
                                        bx: x1 + (x2 - x1) * f2, by: y1 + (y2 - y1) * f2,
                                        length: length / Double(n), bearing: bearing,
                                        street: street, district: Int16(district), way: Int32(wayIndex)))
                    wayLength[wayIndex] += length / Double(n)
                }
            }
        }

        // 2. Сетка кусочков: для каждой клетки 25×25 м — какие кусочки её задевают.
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

        // 3. Параллельные линии одной улицы — одна улица: две половины проезжей части,
        //    велодорожка и дорожки вдоль неё, боковой проезд. Кусочек «прячется» за ближайшим
        //    параллельным кусочком более главной линии: во «всего» не входит, на карте не рисуется,
        //    а проезд по нему засчитывается главному. Так у улицы и в процентах, и на карте одна линия.
        //    Параллельный — значит стоит сбоку, а не продолжает улицу.
        //    Две разные улицы с названиями не склеиваем, даже если они рядом.
        //
        //    Какая линия главнее: улица главнее дорожки. Из двух половин бульвара — всегда та,
        //    что идёт на восток (или ровно на север): так главная половина одна и та же по всей улице,
        //    и линия на карте не прыгает с одной стороны на другую на каждом перекрёстке.
        //    Дальше — длинная линия главнее короткой.
        func eastward(_ p: Piece) -> Bool { p.bearing > -90 && p.bearing <= 90 }
        func outranks(_ q: Piece, _ p: Piece) -> Bool {      // кусочек q на более главной линии, чем p
            let a = Int(q.way), b = Int(p.way)
            if wayIsRoad[a] != wayIsRoad[b] { return wayIsRoad[a] }
            if eastward(q) != eastward(p) { return eastward(q) }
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
                        guard qWay != pWay, outranks(q, p),
                              angleDifference(p.bearing, q.bearing) <= mergeAngle else { continue }
                        let limit: Double
                        if pNamed && q.street == p.street {
                            limit = mergeSameName
                        } else if !wayIsRoad[pWay] || !wayIsRoad[qWay] || !pNamed || !isNamed(q) {
                            limit = mergeAlongside
                        } else {
                            continue
                        }
                        // Сбоку: середина кусочка p падает на кусочек q, а не впереди или позади него.
                        let dx = q.bx - q.ax, dy = q.by - q.ay
                        let length2 = dx * dx + dy * dy
                        guard length2 > 0 else { continue }
                        let t = ((mx - q.ax) * dx + (my - q.ay) * dy) / length2
                        guard t >= 0, t <= 1 else { continue }
                        let d = abs(dx * (my - q.ay) - dy * (mx - q.ax)) / length2.squareRoot()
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
        // Цепочка не может замкнуться: каждый следующий кусочек главнее предыдущего.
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
        // Сколько от каждой линии осталось видно: линия, спрятанная почти целиком, — «побочная»
        // (вторая половина бульвара, велодорожка, тротуар).
        var shownLength = [Double](repeating: 0, count: ways.count)
        for (index, p) in pieces.enumerated() where Int(root[index]) == index {
            shownLength[Int(p.way)] += p.length
        }

        // 4. Привязка поездок к сети улиц. Уже привязанные берём как есть.
        let network = StreetNetwork(edges: edges, nodeCount: nodeNumber.count,
                                    minX: minX - 1000, minY: minY - 1000, maxX: maxX + 1000, maxY: maxY + 1000)
        var matched: [String: [Int32]] = [:]
        for ride in rides {
            if let known = ride.known {
                matched[ride.id] = known
                continue
            }
            var found = Set<Int32>()
            for chain in ride.chains {
                let points = chain.map { (x: ($0.longitude - lon0) * kx, y: ($0.latitude - lat0) * ky) }
                for stretch in network.match(points) {
                    // Кусочки отрезка, середина которых на пройденном куске.
                    let first = Int(edgeFirstSlot[stretch.edge])
                    let n = Int(edgeSlots[stretch.edge])
                    let low = min(stretch.from, stretch.to), high = max(stretch.from, stretch.to)
                    for j in 0..<n {
                        let middle = (Double(j) + 0.5) / Double(n)
                        guard middle >= low, middle <= high else { continue }
                        let piece = slotPiece[first + j]
                        if piece >= 0 { found.insert(piece) }
                    }
                }
            }
            matched[ride.id] = found.sorted()
        }

        // 5. Сколько разных поездок прошло по каждому главному кусочку. Поездка засчитывается
        //    главному кусочку один раз, по какой бы из параллельных линий она ни шла.
        //    Короткие хвостики (меньше 25 м за поездку) на дорожках и на «побочных» линиях не считаем:
        //    это перемычки у перекрёстков и места, где вторая половина бульвара отходит в сторону.
        var rideCount = [Int32](repeating: 0, count: pieces.count)
        for ride in rides {
            guard let list = matched[ride.id] else { continue }
            var credited = Set<Int>()
            for i in list where Int(i) < pieces.count {
                credited.insert(Int(root[Int(i)]))
            }
            var doneByWay: [Int32: Double] = [:]
            for r in credited {
                doneByWay[pieces[r].way, default: 0] += pieces[r].length
            }
            for r in credited {
                let way = Int(pieces[r].way)
                let minor = !wayIsRoad[way] || shownLength[way] < wayLength[way] / 2
                if minor && (doneByWay[pieces[r].way] ?? 0) < minStretch { continue }
                rideCount[r] += 1
            }
        }

        // 6. Итоги: коммуна, кварталы, улицы (пройдена — от 75% длины). Только главные кусочки:
        //    улица с велодорожкой и тротуарами входит во «всего» один раз.
        var comuneResult = AreaCoverage()
        var districtResults = [AreaCoverage](repeating: AreaCoverage(), count: districts.count)
        var streetTotal = [Double](repeating: 0, count: streetNames.count)
        var streetCovered = [Double](repeating: 0, count: streetNames.count)
        // Улица внутри квартала: ключ = номер квартала × число улиц + номер улицы.
        var districtStreetTotal: [Int: Double] = [:]
        var districtStreetCovered: [Int: Double] = [:]
        for (index, piece) in pieces.enumerated() where Int(root[index]) == index {
            let done = rideCount[index] > 0 ? piece.length : 0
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

        // 7. Пройденные куски для карты — одна линия на улицу. Соседние кусочки, у которых конец
        //    одного — начало другого и одинаковое число поездок, склеиваем в одну линию;
        //    лишние точки на прямых убираем.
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
            let count = Int(rideCount[index])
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

        return Result(areas: result, covered: lines, counts: counts, matched: matched)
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
    /// 3 — склеиваются только линии сбоку (не продолжение улицы), бульвар — линией посередине.
    /// 4 — поездки привязываются к сети улиц (MapMatching), улица пройдена от 75%.
    /// 5 — на карте одна линия на улицу; главная половина бульвара — та, что идёт на восток.
    static let currentVersion = 5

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

/// Привязка поездок к улицам одного города: Documents/Areas/matched-<номер>.json.
/// Поездка → номера пройденных кусочков. Новая поездка привязывается один раз, остальные
/// берутся отсюда. Годится, пока те же данные улиц и то же правило подсчёта.
nonisolated struct MatchFile: Codable, Sendable {
    let dataVersion: String
    let rule: Int
    let rides: [String: [Int32]]

    /// Правило привязки. Меняется, только когда меняется сама привязка (MapMatching),
    /// а не подсчёт поверх неё, — тогда поездки привязываются заново.
    static let currentRule = 4

    static func url(city: Int64) -> URL {
        URL.documentsDirectory.appending(path: "Areas/matched-\(city).json")
    }

    /// Запомненная привязка, если она для этих данных и этого правила; иначе пусто.
    static func load(city: Int64, dataVersion: String) -> [String: [Int32]] {
        guard let data = try? Data(contentsOf: url(city: city)),
              let file = try? JSONDecoder().decode(MatchFile.self, from: data),
              file.dataVersion == dataVersion, file.rule == currentRule else { return [:] }
        return file.rides
    }

    func save(city: Int64) {
        let target = Self.url(city: city)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: target, options: .atomic)
    }
}
