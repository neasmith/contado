//
//  MapMatching.swift
//  viision
//
//  Привязка поездки к улицам (map matching): по точкам GPS восстанавливаем путь по сети улиц,
//  по которому реально можно было проехать. Так работают навигаторы и Strava.
//
//  Сеть улиц — те же линии OSM, что и для процентов. На перекрёстке линии сходятся в одной
//  и той же точке — это и есть соединение. Мост над улицей общей точки с ней не имеет,
//  поэтому «спрыгнуть» с моста на улицу под ним нельзя.
//
//  Как выбирается путь (скрытая марковская модель, как у Newson и Krumm, 2009):
//  для каждой точки GPS берём ближайшие линии (кандидаты). Хорошая цепочка кандидатов — та,
//  где каждая точка близко к своей линии, а путь по сети между соседними кандидатами примерно
//  равен расстоянию между точками GPS. Лучшую цепочку находит алгоритм Витерби.
//  Где линий рядом нет или доехать по сети нельзя (двор, парковка, внутри здания), цепочка
//  рвётся, и этот кусок поездки ни к чему не привязывается: лучше недосчитать, чем приписать лишнее.
//

import Foundation

/// Отрезок линии улицы между двумя её соседними точками. Координаты — в метрах.
nonisolated struct StreetEdge: Sendable {
    let a: Int32, b: Int32          // узлы на концах
    let ax, ay, bx, by: Double
    let length: Double
    let way: Int32                  // номер линии OSM в списке линий города
}

/// Пройденный кусок отрезка: от доли from до доли to его длины (0 — конец a, 1 — конец b).
nonisolated struct EdgeStretch: Sendable {
    let edge: Int
    let from: Double
    let to: Double
}

/// Сеть улиц города и поиск путей по ней. Не Sendable: внутри — буферы поиска,
/// поэтому один объект используется в одной задаче.
nonisolated final class StreetNetwork {
    static let searchRadius = 35.0     // м: линии дальше от точки GPS не рассматриваем
    static let maxCandidates = 8       // столько ближайших линий на одну точку
    static let gpsError = 10.0         // м: насколько обычно ошибается GPS
    static let detourScale = 10.0      // м: насколько путь по сети обычно отличается от прямой
    static let cellSize = 50.0         // м: клетка сетки для быстрого поиска отрезков

    /// Кандидат: ближайшая точка на отрезке для одной точки GPS.
    nonisolated struct Candidate {
        let edge: Int
        let t: Double                  // где на отрезке: доля от конца a
        let distance: Double           // м до точки GPS
    }

    let edges: [StreetEdge]
    private let nodeStart: [Int32]     // отрезки узла n: nodeEdges[nodeStart[n] ..< nodeStart[n + 1]]
    private let nodeEdges: [Int32]
    private let minX: Double, minY: Double
    private let columns: Int, rows: Int
    private let cellStart: [Int32]     // отрезки клетки c: cellEdges[cellStart[c] ..< cellStart[c + 1]]
    private let cellEdges: [Int32]

    // Буферы поиска. Чтобы не заводить массивы заново на каждый поиск, узлы помечаются
    // номером поиска: всё, что помечено другим номером, считается непосещённым.
    private var cost: [Double]
    private var prevEdge: [Int32]      // каким отрезком пришли в узел; −1 — с него начали
    private var stamp: [Int32]
    private var search: Int32 = 0
    private var heap: [(cost: Double, node: Int32)] = []
    private var seenWay: [Int32: Int] = [:]

    /// edges — отрезки, у которых концы a и b — номера узлов от 0 до nodeCount − 1.
    /// minX…maxY — область, где искать отрезки (то, что дальше, прижимается к краю сетки).
    init(edges: [StreetEdge], nodeCount: Int, minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.edges = edges

        // Узел → его отрезки.
        var start = [Int32](repeating: 0, count: nodeCount + 1)
        for e in edges {
            start[Int(e.a) + 1] += 1
            start[Int(e.b) + 1] += 1
        }
        for n in 0..<nodeCount {
            start[n + 1] += start[n]
        }
        var next = start
        var list = [Int32](repeating: 0, count: Int(start[nodeCount]))
        for (index, e) in edges.enumerated() {
            list[Int(next[Int(e.a)])] = Int32(index)
            next[Int(e.a)] += 1
            list[Int(next[Int(e.b)])] = Int32(index)
            next[Int(e.b)] += 1
        }
        nodeStart = start
        nodeEdges = list

        // Сетка: для каждой клетки — какие отрезки её задевают.
        let size = StreetNetwork.cellSize
        let columns = max(1, Int((maxX - minX) / size) + 1)
        let rows = max(1, Int((maxY - minY) / size) + 1)
        var cells = [Int32](repeating: 0, count: columns * rows + 1)
        for e in edges {
            for cx in StreetNetwork.cell(min(e.ax, e.bx), minX, columns)...StreetNetwork.cell(max(e.ax, e.bx), minX, columns) {
                for cy in StreetNetwork.cell(min(e.ay, e.by), minY, rows)...StreetNetwork.cell(max(e.ay, e.by), minY, rows) {
                    cells[cy * columns + cx + 1] += 1
                }
            }
        }
        for c in 0..<(columns * rows) {
            cells[c + 1] += cells[c]
        }
        var cellNext = cells
        var cellList = [Int32](repeating: 0, count: Int(cells[columns * rows]))
        for (index, e) in edges.enumerated() {
            for cx in StreetNetwork.cell(min(e.ax, e.bx), minX, columns)...StreetNetwork.cell(max(e.ax, e.bx), minX, columns) {
                for cy in StreetNetwork.cell(min(e.ay, e.by), minY, rows)...StreetNetwork.cell(max(e.ay, e.by), minY, rows) {
                    let c = cy * columns + cx
                    cellList[Int(cellNext[c])] = Int32(index)
                    cellNext[c] += 1
                }
            }
        }
        self.minX = minX
        self.minY = minY
        self.columns = columns
        self.rows = rows
        cellStart = cells
        cellEdges = cellList

        cost = [Double](repeating: 0, count: nodeCount)
        prevEdge = [Int32](repeating: -1, count: nodeCount)
        stamp = [Int32](repeating: 0, count: nodeCount)
    }

    private static func cell(_ value: Double, _ origin: Double, _ count: Int) -> Int {
        let raw = (value - origin) / cellSize
        guard raw.isFinite else { return 0 }
        return min(count - 1, max(0, Int(max(-1, min(Double(count), raw)))))
    }

    // MARK: - Привязка

    /// Привязка одной цепочки точек (в метрах, по порядку). Возвращает пройденные куски отрезков.
    func match(_ points: [(x: Double, y: Double)]) -> [EdgeStretch] {
        var result: [EdgeStretch] = []
        // Текущая цепочка: кандидаты на каждом шаге, стрелка на лучшего предыдущего,
        // очки кандидатов последнего шага и предел пути для перехода на каждый шаг.
        var layers: [[Candidate]] = []
        var back: [[Int]] = []
        var score: [Double] = []
        var limits: [Double] = []
        var lastPoint: (x: Double, y: Double)?

        // Цепочка закончилась: идём по стрелкам назад от лучшего кандидата
        // и записываем путь между выбранными кандидатами.
        func closeChain() {
            defer {
                layers = []
                back = []
                score = []
                limits = []
            }
            guard layers.count >= 2,
                  let best = score.indices.max(by: { score[$0] < score[$1] }) else { return }
            var chosen = [Int](repeating: 0, count: layers.count)
            chosen[layers.count - 1] = best
            var step = layers.count - 1
            while step > 0 {
                chosen[step - 1] = back[step][chosen[step]]
                step -= 1
            }
            for s in 1..<layers.count {
                let p = layers[s - 1][chosen[s - 1]]
                let c = layers[s][chosen[s]]
                addPath(from: p, to: c, limit: limits[s], into: &result)
            }
        }

        func startChain(with found: [Candidate], emission: [Double]) {
            layers = [found]
            back = [[Int](repeating: -1, count: found.count)]
            score = emission
            limits = [0]
        }

        for point in points {
            let found = candidates(x: point.x, y: point.y)
            guard !found.isEmpty else {
                // Улиц рядом нет — цепочка рвётся.
                closeChain()
                lastPoint = nil
                continue
            }
            let emission = found.map { -0.5 * ($0.distance / Self.gpsError) * ($0.distance / Self.gpsError) }
            guard let previous = lastPoint, !layers.isEmpty else {
                closeChain()
                startChain(with: found, emission: emission)
                lastPoint = point
                continue
            }

            let straight = ((point.x - previous.x) * (point.x - previous.x)
                            + (point.y - previous.y) * (point.y - previous.y)).squareRoot()
            // Дальше этого по сети не ищем: такой крюк — уже не тот путь.
            let limit = straight * 2 + 50
            var next = [Double](repeating: -.infinity, count: found.count)
            var from = [Int](repeating: -1, count: found.count)
            let previousLayer = layers[layers.count - 1]
            for (i, p) in previousLayer.enumerated() where score[i] > -.infinity {
                explore(from: p, limit: limit)
                for (j, c) in found.enumerated() {
                    var route = routeLength(to: c)
                    if p.edge == c.edge {
                        route = min(route, abs(c.t - p.t) * edges[c.edge].length)
                    }
                    guard route <= limit else { continue }
                    let value = score[i] - abs(route - straight) / Self.detourScale + emission[j]
                    if value > next[j] {
                        next[j] = value
                        from[j] = i
                    }
                }
            }

            if let top = next.max(), top > -.infinity {
                // Чтобы числа не уходили в бесконечный минус на длинных поездках.
                layers.append(found)
                back.append(from)
                score = next.map { $0 - top }
                limits.append(limit)
            } else {
                // Доехать по сети нельзя — начинаем новую цепочку с этой точки.
                closeChain()
                startChain(with: found, emission: emission)
            }
            lastPoint = point
        }
        closeChain()
        return result
    }

    /// Ближайшие линии к точке: от каждой линии OSM — один ближайший отрезок.
    private func candidates(x: Double, y: Double) -> [Candidate] {
        seenWay.removeAll(keepingCapacity: true)
        var found: [Candidate] = []
        let cx = Self.cell(x, minX, columns), cy = Self.cell(y, minY, rows)
        // Радиус поиска меньше клетки, поэтому хватает своей клетки и соседних.
        for gx in max(0, cx - 1)...min(columns - 1, cx + 1) {
            for gy in max(0, cy - 1)...min(rows - 1, cy + 1) {
                let c = gy * columns + gx
                for k in Int(cellStart[c])..<Int(cellStart[c + 1]) {
                    let index = Int(cellEdges[k])
                    let e = edges[index]
                    let dx = e.bx - e.ax, dy = e.by - e.ay
                    let length2 = dx * dx + dy * dy
                    let t = length2 > 0 ? max(0, min(1, ((x - e.ax) * dx + (y - e.ay) * dy) / length2)) : 0
                    let px = e.ax + t * dx - x, py = e.ay + t * dy - y
                    let d = (px * px + py * py).squareRoot()
                    guard d <= Self.searchRadius else { continue }
                    let candidate = Candidate(edge: index, t: t, distance: d)
                    if let known = seenWay[e.way] {
                        if d < found[known].distance { found[known] = candidate }
                    } else {
                        seenWay[e.way] = found.count
                        found.append(candidate)
                    }
                }
            }
        }
        if found.count > Self.maxCandidates {
            found.sort { $0.distance < $1.distance }
            found.removeLast(found.count - Self.maxCandidates)
        }
        return found
    }

    // MARK: - Пути по сети

    /// Кратчайшие пути по сети от точки на отрезке до всех узлов не дальше limit метров (Дейкстра).
    private func explore(from c: Candidate, limit: Double) {
        search &+= 1
        heap.removeAll(keepingCapacity: true)
        let e = edges[c.edge]
        reach(e.a, c.t * e.length, via: -1)
        reach(e.b, (1 - c.t) * e.length, via: -1)
        while let item = pop() {
            let n = Int(item.node)
            // Устаревшая запись (узел уже достигнут короче) или дальше предела.
            guard item.cost <= cost[n], item.cost <= limit else { continue }
            for k in Int(nodeStart[n])..<Int(nodeStart[n + 1]) {
                let index = nodeEdges[k]
                let edge = edges[Int(index)]
                let other = edge.a == item.node ? edge.b : edge.a
                reach(other, item.cost + edge.length, via: index)
            }
        }
    }

    private func reach(_ node: Int32, _ value: Double, via edge: Int32) {
        let n = Int(node)
        if stamp[n] == search && cost[n] <= value { return }
        stamp[n] = search
        cost[n] = value
        prevEdge[n] = edge
        push(value, node)
    }

    /// Длина пути до кандидата после explore; .infinity — не дошли.
    private func routeLength(to c: Candidate) -> Double {
        let e = edges[c.edge]
        let a = Int(e.a), b = Int(e.b)
        var best = Double.infinity
        if stamp[a] == search { best = min(best, cost[a] + c.t * e.length) }
        if stamp[b] == search { best = min(best, cost[b] + (1 - c.t) * e.length) }
        return best
    }

    /// Путь между двумя выбранными кандидатами — куски отрезков, по которым он проходит.
    private func addPath(from p: Candidate, to c: Candidate, limit: Double, into result: inout [EdgeStretch]) {
        explore(from: p, limit: limit)
        let route = routeLength(to: c)
        if p.edge == c.edge && abs(c.t - p.t) * edges[c.edge].length <= route {
            // Не уходили с отрезка.
            result.append(EdgeStretch(edge: c.edge, from: min(p.t, c.t), to: max(p.t, c.t)))
            return
        }
        guard route.isFinite else { return }

        // Через какой конец въехали на последний отрезок.
        let last = edges[c.edge]
        let viaA = stamp[Int(last.a)] == search ? cost[Int(last.a)] + c.t * last.length : .infinity
        let viaB = stamp[Int(last.b)] == search ? cost[Int(last.b)] + (1 - c.t) * last.length : .infinity
        var node: Int32
        if viaA <= viaB {
            result.append(EdgeStretch(edge: c.edge, from: 0, to: c.t))
            node = last.a
        } else {
            result.append(EdgeStretch(edge: c.edge, from: c.t, to: 1))
            node = last.b
        }

        // Назад по отрезкам до начала пути.
        var steps = 0
        while prevEdge[Int(node)] >= 0 && steps < 100_000 {
            let index = Int(prevEdge[Int(node)])
            result.append(EdgeStretch(edge: index, from: 0, to: 1))
            let edge = edges[index]
            node = edge.a == node ? edge.b : edge.a
            steps += 1
        }

        // С какого конца первого отрезка ушли.
        let first = edges[p.edge]
        if node == first.a {
            result.append(EdgeStretch(edge: p.edge, from: 0, to: p.t))
        } else {
            result.append(EdgeStretch(edge: p.edge, from: p.t, to: 1))
        }
    }

    // MARK: - Очередь с приоритетом (двоичная куча)

    private func push(_ value: Double, _ node: Int32) {
        heap.append((cost: value, node: node))
        var i = heap.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard heap[parent].cost > heap[i].cost else { break }
            heap.swapAt(parent, i)
            i = parent
        }
    }

    private func pop() -> (cost: Double, node: Int32)? {
        guard let first = heap.first else { return nil }
        let last = heap.removeLast()
        if !heap.isEmpty {
            heap[0] = last
            var i = 0
            while true {
                let left = 2 * i + 1, right = left + 1
                var smallest = i
                if left < heap.count && heap[left].cost < heap[smallest].cost { smallest = left }
                if right < heap.count && heap[right].cost < heap[smallest].cost { smallest = right }
                if smallest == i { break }
                heap.swapAt(i, smallest)
                i = smallest
            }
        }
        return first
    }
}
