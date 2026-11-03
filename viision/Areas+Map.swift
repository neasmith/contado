import MapKit
import SwiftUI

/// Цвета частей области. Красного нет — он у контура выбранной области.
enum AreaPalette {
    static let colors: [Color] = [.yellow, .green, .cyan, .pink, .mint, .orange, .purple, .teal, .indigo, .brown]

    static func color(_ index: Int) -> Color { colors[index % colors.count] }
}

extension AreaOutline {
    func coordinates(_ ring: Int) -> [CLLocationCoordinate2D] {
        rings[ring].map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    var labelCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: label.latitude, longitude: label.longitude)
    }
}

extension Region {
    /// Прямоугольник вокруг области с небольшим запасом — для подлёта камеры.
    /// У области без контура — пустой (.null).
    var mapRect: MKMapRect {
        guard hasShape else { return .null }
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

/// Слой карты в режиме Streets: выбранная область (красный контур)
/// и её части (цветная заливка, свои границы, подписи).
struct AreasMapContent: MapContent {
    let focus: Region
    let children: [Region]
    let outlines: [Int64: AreaOutline]

    var body: some MapContent {
        ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
            if let outline = outlines[child.id] {
                ForEach(outline.rings.indices, id: \.self) { ring in
                    MapPolygon(coordinates: outline.coordinates(ring))
                        .foregroundStyle(AreaPalette.color(index).opacity(0.15))
                        // Скруглённые углы: на острых изгибах берега обычные углы вытягиваются в длинные шипы.
                        .stroke(AreaPalette.color(index), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                // 55 подписей коммун на всю провинцию налезут друг на друга — там их не ставим.
                // 20 регионов Италии ещё читаются.
                if children.count <= 25 {
                    Annotation("", coordinate: outline.labelCoordinate, anchor: .center) {
                        Text(child.name)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.thinMaterial, in: Capsule())
                    }
                }
            }
        }
        if let outline = outlines[focus.id] {
            ForEach(outline.rings.indices, id: \.self) { ring in
                MapPolyline(coordinates: outline.coordinates(ring))
                    .stroke(.red, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
