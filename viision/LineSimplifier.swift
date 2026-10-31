//
//  LineSimplifier.swift
//  viision
//
//  Упрощение линии для карты (алгоритм Дугласа — Пекера).
//

import Foundation

nonisolated enum LineSimplifier {
    /// Оставляет только точки, которые отходят от прямой больше чем на `tolerance` метров.
    static func simplify(_ points: [TrackPoint], tolerance: Double) -> [TrackPoint] {
        guard points.count > 2 else { return points }

        // Переводим градусы в метры на плоскости. Для упрощения линии такой точности хватает.
        let metersPerDegree = 111_320.0
        let lonScale = cos(points[0].latitude * .pi / 180)
        let xs = points.map { $0.longitude * metersPerDegree * lonScale }
        let ys = points.map { $0.latitude * metersPerDegree }

        /// Расстояние от точки i до отрезка a—b в метрах.
        func distance(_ i: Int, toSegmentFrom a: Int, to b: Int) -> Double {
            let dx = xs[b] - xs[a], dy = ys[b] - ys[a]
            let px = xs[i] - xs[a], py = ys[i] - ys[a]
            let lengthSquared = dx * dx + dy * dy
            // Ближайшее к точке место на отрезке (t от 0 до 1) и расстояние до него.
            let t = lengthSquared == 0 ? 0 : max(0, min(1, (px * dx + py * dy) / lengthSquared))
            let ex = px - t * dx, ey = py - t * dy
            return (ex * ex + ey * ey).squareRoot()
        }

        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        // Отрезки, которые ещё надо проверить. Начинаем со всего трека от первой до последней точки.
        var toCheck: [(start: Int, end: Int)] = [(start: 0, end: points.count - 1)]
        while let range = toCheck.popLast() {
            let start = range.start, end = range.end
            guard end > start + 1 else { continue }

            // Ищем точку, которая дальше всех от прямой start—end.
            var farthest = start
            var maxDistance = 0.0
            for i in (start + 1)..<end {
                let d = distance(i, toSegmentFrom: start, to: end)
                if d > maxDistance {
                    maxDistance = d
                    farthest = i
                }
            }
            // Далеко — оставляем её и проверяем обе половины. Близко — всё между start и end выбрасываем.
            if maxDistance > tolerance {
                keep[farthest] = true
                toCheck.append((start: start, end: farthest))
                toCheck.append((start: farthest, end: end))
            }
        }

        return points.indices.filter { keep[$0] }.map { points[$0] }
    }
}
