import Foundation

/// Всё, у чего есть широта и долгота: точки трека, точки границ.
nonisolated protocol LatLon {
    var latitude: Double { get }
    var longitude: Double { get }
}

/// Упрощение линии (Дуглас — Пекер): выкидываем точки, которые отходят
/// от прямой между оставленными точками меньше чем на tolerance метров.
nonisolated enum LineSimplifier {
    static func simplify<P: LatLon>(_ points: [P], tolerance: Double) -> [P] {
        guard points.count > 2 else { return points }

        // Плоские координаты в метрах: на масштабе города Земля почти плоская.
        let metersPerDegree = 111_320.0
        let kx = metersPerDegree * cos(points[0].latitude * .pi / 180)
        let xs = points.map { $0.longitude * kx }
        let ys = points.map { $0.latitude * metersPerDegree }

        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        // Вместо рекурсии свой стек отрезков: на длинных треках рекурсия может переполниться.
        var stack = [(start: 0, end: points.count - 1)]
        while let range = stack.popLast() {
            let (start, end) = range
            guard end > start + 1 else { continue }
            let ax = xs[start], ay = ys[start]
            let dx = xs[end] - ax, dy = ys[end] - ay
            let length2 = dx * dx + dy * dy

            var farthest = start
            var maxDistance = 0.0
            for i in (start + 1)..<end {
                let px = xs[i] - ax, py = ys[i] - ay
                // Проекция точки на отрезок (t от 0 до 1), потом расстояние до неё.
                let t = length2 > 0 ? max(0, min(1, (px * dx + py * dy) / length2)) : 0
                let qx = px - t * dx, qy = py - t * dy
                let distance = (qx * qx + qy * qy).squareRoot()
                if distance > maxDistance {
                    maxDistance = distance
                    farthest = i
                }
            }
            if maxDistance > tolerance {
                keep[farthest] = true
                stack.append((start: farthest, end: end))
                stack.append((start: start, end: farthest))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }
}
