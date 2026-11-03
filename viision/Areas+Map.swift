import SwiftUI
import CoreLocation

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
    /// Рамка вокруг области с небольшим запасом — для подлёта камеры.
    /// У области без контура рамки нет.
    var box: GeoBox? {
        GeoBox(around: rings.joined())?.padded(fraction: 0.05, meters: 0)
    }
}

extension Array where Element == Region {
    /// Общая рамка нескольких областей (например, всех моих городов).
    var box: GeoBox? { GeoBox.combined(compactMap(\.box)) }
}

/// Как раскрашивать части области на карте.
enum AreaMapStyle: Equatable {
    /// Places: посещённые — цветом, остальные — тонкой серой линией.
    case visited(Set<Int64>)
    /// Cities: у каждой части свой цвет.
    case palette
}

/// Цвета одной части области на карте.
struct AreaLook {
    let fill: Color
    let fillOpacity: Double     // 0 — без заливки
    let border: Color
    let borderOpacity: Double

    static func of(_ child: Region, index: Int, style: AreaMapStyle) -> AreaLook {
        switch style {
        case .visited(let ids):
            return ids.contains(child.id)
                ? AreaLook(fill: AreaPalette.visited, fillOpacity: 0.3, border: AreaPalette.visited, borderOpacity: 1)
                : AreaLook(fill: .clear, fillOpacity: 0, border: .gray, borderOpacity: 0.5)
        case .palette:
            let color = AreaPalette.color(index)
            return AreaLook(fill: color, fillOpacity: 0.15, border: color, borderOpacity: 1)
        }
    }
}
