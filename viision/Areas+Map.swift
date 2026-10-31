import MapKit
import SwiftUI

extension BorderLine {
    var coordinates: [CLLocationCoordinate2D] {
        points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// Провинция толще, кварталы тоньше.
    var lineWidth: CGFloat {
        switch level {
        case 6: return 3
        case 8: return 1.5
        default: return 1
        }
    }
}

extension Region {
    /// Прямоугольник вокруг области с небольшим запасом — для подлёта камеры.
    var mapRect: MKMapRect {
        let all = rings.joined()
        let lats = all.map(\.latitude)
        let lons = all.map(\.longitude)
        let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: lats.max() ?? 0, longitude: lons.min() ?? 0))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: lats.min() ?? 0, longitude: lons.max() ?? 0))
        let rect = MKMapRect(x: topLeft.x, y: topLeft.y,
                             width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
        let pad = max(rect.width, rect.height) * 0.1
        return rect.insetBy(dx: -pad, dy: -pad)
    }
}
