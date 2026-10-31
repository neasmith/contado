//
//  Track+Map.swift
//  viision
//
//  Всё, что нужно карте: координаты, рамки для камеры, цвета и стиль линий.
//

import SwiftUI
import MapKit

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
    /// Рамка всей поездки.
    var mapRect: MKMapRect { Self.rect(around: points[...]) }

    /// Рамка одного куска.
    func mapRect(of segment: Segment) -> MKMapRect {
        Self.rect(around: points[segment.startIndex...segment.endIndex])
    }

    /// Прямоугольник вокруг точек, с запасом по краям.
    private static func rect(around points: ArraySlice<TrackPoint>) -> MKMapRect {
        var rect = MKMapRect.null
        for point in points {
            let p = MKMapPoint(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
            rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
        }
        let padding = max(rect.width, rect.height) * 0.15 + 2000   // +2000 ≈ 300 м, чтобы короткий кусок не был «в упор»
        return rect.insetBy(dx: -padding, dy: -padding)
    }
}

extension SegmentKind {
    var color: Color {
        switch self {
        case .bike: .blue
        case .walk: .orange
        case .vehicle, .transit: .purple
        case .stop: .gray
        case .gap: .gray.opacity(0.9)
        }
    }

    /// Там, где GPS не было и линия просто соединяет два конца, — тонкая линия без пунктира:
    /// издалека она почти исчезает и не превращается в «бусины».
    func lineStyle(width: CGFloat) -> StrokeStyle {
        switch self {
        case .transit, .gap:
            StrokeStyle(lineWidth: max(1.5, width * 0.4), lineCap: .butt, lineJoin: .round)
        default:
            StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        }
    }
}
