//
//  Track+Map.swift
//  viision
//
//  Всё, что нужно карте от поездок: координаты, рамки для камеры, цвета и толщина линий.
//

import SwiftUI
import UIKit
import CoreLocation

// MARK: - Рамка для камеры

/// Прямоугольник на карте в градусах: вокруг поездки, куска, области.
nonisolated struct GeoBox: Equatable, Sendable {
    var minLatitude: Double
    var maxLatitude: Double
    var minLongitude: Double
    var maxLongitude: Double

    /// Рамка вокруг точек. Нет точек — нет рамки.
    init?<S: Sequence>(around points: S) where S.Element: LatLon {
        var iterator = points.makeIterator()
        guard let first = iterator.next() else { return nil }
        minLatitude = first.latitude
        maxLatitude = first.latitude
        minLongitude = first.longitude
        maxLongitude = first.longitude
        while let p = iterator.next() {
            minLatitude = min(minLatitude, p.latitude)
            maxLatitude = max(maxLatitude, p.latitude)
            minLongitude = min(minLongitude, p.longitude)
            maxLongitude = max(maxLongitude, p.longitude)
        }
    }

    /// Общая рамка двух рамок.
    func union(_ other: GeoBox) -> GeoBox {
        var box = self
        box.minLatitude = min(minLatitude, other.minLatitude)
        box.maxLatitude = max(maxLatitude, other.maxLatitude)
        box.minLongitude = min(minLongitude, other.minLongitude)
        box.maxLongitude = max(maxLongitude, other.maxLongitude)
        return box
    }

    /// С запасом по краям: доля размера плюс сколько-то метров,
    /// чтобы короткий кусок не оказался «в упор».
    func padded(fraction: Double, meters: Double) -> GeoBox {
        let metersPerDegree = 111_320.0
        let latPad = (maxLatitude - minLatitude) * fraction + meters / metersPerDegree
        let lonScale = max(0.1, cos((minLatitude + maxLatitude) / 2 * .pi / 180))
        let lonPad = (maxLongitude - minLongitude) * fraction + meters / (metersPerDegree * lonScale)
        var box = self
        box.minLatitude -= latPad
        box.maxLatitude += latPad
        box.minLongitude -= lonPad
        box.maxLongitude += lonPad
        return box
    }

    /// Общая рамка нескольких рамок (например, всех поездок).
    static func combined(_ boxes: [GeoBox]) -> GeoBox? {
        guard var result = boxes.first else { return nil }
        for box in boxes.dropFirst() { result = result.union(box) }
        return result
    }

    /// Где катаешься чаще всего: «середина» поездок (медиана их центров) и поездки вокруг неё,
    /// без 20% самых далёких — одиночная поездка на другой конец страны не отодвигает камеру.
    static func mainArea(_ boxes: [GeoBox]) -> GeoBox? {
        guard boxes.count >= 5 else { return combined(boxes) }
        let latitudes = boxes.map { ($0.minLatitude + $0.maxLatitude) / 2 }
        let longitudes = boxes.map { ($0.minLongitude + $0.maxLongitude) / 2 }
        let middleLatitude = latitudes.sorted()[boxes.count / 2]
        let middleLongitude = longitudes.sorted()[boxes.count / 2]
        let scale = cos(middleLatitude * .pi / 180)        // градус долготы короче градуса широты
        let distances = boxes.indices.map { i -> Double in
            let dy = latitudes[i] - middleLatitude
            let dx = (longitudes[i] - middleLongitude) * scale
            return dx * dx + dy * dy
        }
        let limit = distances.sorted()[Int(Double(boxes.count - 1) * 0.8)]
        return combined(boxes.indices.filter { distances[$0] <= limit }.map { boxes[$0] })
    }
}

// MARK: - Поездки

extension MapPiece {
    /// Точки куска в виде, который понимает карта.
    var coordinates: [CLLocationCoordinate2D] {
        points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }
}

extension StopPoint {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

extension Track {
    /// Рамка всей поездки, вместе с восстановленными пропусками (путь может уходить в сторону).
    var box: GeoBox {
        let recorded = Self.box(around: points[...])
        guard let detours = GeoBox(around: restored.flatMap(\.points)) else { return recorded }
        return recorded.union(detours.padded(fraction: 0.05, meters: 150))
    }

    /// Рамка одного куска.
    func box(of segment: Segment) -> GeoBox {
        Self.box(around: points[segment.startIndex...segment.endIndex])
    }

    private static func box(around points: ArraySlice<TrackPoint>) -> GeoBox {
        let box = GeoBox(around: points)
            ?? GeoBox(around: [GeoPoint(latitude: 0, longitude: 0)])!
        return box.padded(fraction: 0.05, meters: 150)
    }
}

// MARK: - Цвета и линии

extension SegmentKind {
    /// Насыщенные цвета: на карте поездки должны читаться на любой подложке.
    var color: Color {
        switch self {
        case .bike: Color(red: 0.0, green: 0.43, blue: 1.0)          // синий
        case .walk: Color(red: 1.0, green: 0.45, blue: 0.0)          // оранжевый
        case .vehicle, .transit: Color(red: 0.58, green: 0.27, blue: 0.9)   // фиолетовый
        case .stop: .gray
        case .gap: .gray.opacity(0.9)
        }
    }

    /// Там, где GPS не было и линия просто соединяет два конца, — тонкая линия:
    /// издалека она почти исчезает и не спорит с настоящими треками.
    var isThinOnMap: Bool { self == .transit || self == .gap }
}

extension Color {
    /// Цвет строкой, как его понимает карта MapLibre: «rgba(0, 122, 255, 1.000)».
    func mapString(opacity: Double = 1) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "rgba(%ld, %ld, %ld, %.3f)",
                      byte(red), byte(green), byte(blue), Double(min(1, max(0, alpha))) * opacity)
    }
}
