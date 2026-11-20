//
//  Elevation.swift
//  Contado
//
//  Высота: сколько набрал и сколько потерял за поездку, и профиль высоты для графика.
//  Высоты в GPX немного «дрожат», поэтому подъём засчитываем порогом: только когда высота
//  ушла от последней опорной больше чем на 3 м (иначе мелкий шум складывается в сотни метров).
//  Транспорт и метро не считаем — это не твой подъём.
//

import Foundation

nonisolated enum Elevation {
    static let threshold = 3.0      // м: меньше — шум

    /// Набор и сброс высоты, м.
    static func climb(points: [TrackPoint], segments: [Segment]) -> (up: Double, down: Double) {
        var up = 0.0
        var down = 0.0
        var reference: Double?      // последняя опорная высота
        for segment in segments {
            if segment.kind == .vehicle || segment.kind == .transit {
                // После транспорта считаем заново — с высоты, где вышел.
                reference = points[segment.endIndex].elevation ?? reference
                continue
            }
            for k in segment.startIndex...segment.endIndex {
                guard let height = points[k].elevation else { continue }
                guard let base = reference else {
                    reference = height
                    continue
                }
                if height - base >= threshold {
                    up += height - base
                    reference = height
                } else if base - height >= threshold {
                    down += base - height
                    reference = height
                }
            }
        }
        return (up, down)
    }

    /// Точка профиля: сколько проехал от старта и на какой высоте.
    nonisolated struct ProfilePoint: Identifiable, Sendable {
        let id: Int
        let km: Double
        let meters: Double
    }

    /// Профиль высоты: не больше samples точек, равномерно по расстоянию (для графика больше не нужно).
    static func profile(points: [TrackPoint], samples: Int = 300) -> [ProfilePoint] {
        var total = 0.0
        var distances = [Double](repeating: 0, count: points.count)
        for i in points.indices.dropFirst() {
            total += points[i - 1].distance(to: points[i])
            distances[i] = total
        }
        guard total > 0 else { return [] }
        let step = total / Double(max(samples, 2))
        var result: [ProfilePoint] = []
        var next = 0.0
        for i in points.indices {
            guard let height = points[i].elevation, distances[i] >= next || i == points.count - 1 else { continue }
            result.append(ProfilePoint(id: result.count, km: distances[i] / 1000, meters: height))
            next = distances[i] + step
        }
        return result
    }
}
