//
//  Track+Map.swift
//  viision
//
//  Всё, что нужно карте от трека: координаты линии и рамка для камеры.
//

import MapKit

extension Track {
    /// Упрощённая линия в виде, который понимает карта.
    var mapCoordinates: [CLLocationCoordinate2D] {
        mapPoints.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// Прямоугольник, в который помещается весь трек, с запасом по краям.
    var mapRect: MKMapRect {
        var rect = MKMapRect.null
        for point in mapPoints {
            let p = MKMapPoint(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
            rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
        }
        let padding = max(rect.width, rect.height) * 0.15 + 2000   // +2000 ≈ 300 м, чтобы короткий трек не был «в упор»
        return rect.insetBy(dx: -padding, dy: -padding)
    }
}
