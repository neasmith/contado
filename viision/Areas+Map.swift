import MapKit
import SwiftUI

/// Цвета областей. Красного нет — он у контура выбранной области.
enum AreaPalette {
    static let colors: [Color] = [.yellow, .green, .cyan, .pink, .mint, .orange, .purple, .teal, .indigo, .brown]
    /// Посещённые места в Places и мои города в Cities.
    static let visited = Color.orange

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

extension Array where Element == Region {
    /// Общий прямоугольник нескольких областей (например, всех моих городов).
    var mapRect: MKMapRect {
        reduce(MKMapRect.null) { result, region in
            let rect = region.mapRect
            return rect.isNull ? result : result.union(rect)
        }
    }
}

/// Как раскрашивать части области на карте.
enum AreaMapStyle: Equatable {
    /// Places: посещённые — цветом, остальные — тонкой серой линией.
    case visited(Set<Int64>)
    /// Cities: у каждой части свой цвет.
    case palette
}

/// Слой карты для Places и Cities: выбранная область (красный контур)
/// и её части (заливка, свои границы, подписи).
struct AreasMapContent: MapContent {
    let focus: Region?
    let children: [Region]
    let outlines: [Int64: AreaOutline]
    let style: AreaMapStyle

    /// Скруглённые углы: на острых изгибах берега обычные углы вытягиваются в длинные шипы.
    private func line(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private func fill(_ index: Int, _ child: Region) -> Color {
        switch style {
        case .visited(let ids): return ids.contains(child.id) ? AreaPalette.visited.opacity(0.3) : .clear
        case .palette: return AreaPalette.color(index).opacity(0.15)
        }
    }

    private func border(_ index: Int, _ child: Region) -> Color {
        switch style {
        case .visited(let ids): return ids.contains(child.id) ? AreaPalette.visited : .gray.opacity(0.5)
        case .palette: return AreaPalette.color(index)
        }
    }

    var body: some MapContent {
        ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
            if let outline = outlines[child.id] {
                ForEach(outline.rings.indices, id: \.self) { ring in
                    MapPolygon(coordinates: outline.coordinates(ring))
                        .foregroundStyle(fill(index, child))
                        .stroke(border(index, child), style: line(1.5))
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
        if let focus, let outline = outlines[focus.id] {
            ForEach(outline.rings.indices, id: \.self) { ring in
                MapPolyline(coordinates: outline.coordinates(ring))
                    .stroke(.red, style: line(3))
            }
        }
    }
}
