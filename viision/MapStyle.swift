//
//  MapStyle.swift
//  viision
//
//  Вид карты — опыт (настройки → Design experiments → Map style), чтобы сравнить на телефоне:
//  • Standard — Liberty от OpenFreeMap, как есть;
//  • Relief — холмы и горы темнее с высотой (от светло-серого к тёмно-серому), вершины подписаны;
//  • Calm — меньше цвета: приглушённые леса, парки и вода, без значков заведений.
//  Relief и Calm — копия стиля Liberty с правками: файл в Caches, карта открывает его как обычный стиль.
//  Цвет по высоте — слой color-relief ядра MapLibre (есть с версии 6.24) из тех же высот AWS,
//  что и тени склонов.
//

import Foundation

/// Вид карты.
enum MapAppearance: String, CaseIterable, Identifiable {
    case standard, relief, calm

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .relief: return "Relief"
        case .calm: return "Calm"
        }
    }

    /// Насколько сильные тени склонов в этом виде.
    var shadeStrength: Double {
        switch self {
        case .standard: return 0.35
        case .relief: return 0.55
        case .calm: return 0.2
        }
    }

    static let key = "mapAppearance"     // в UserDefaults
}

/// Готовит адрес стиля для вида карты.
nonisolated enum MapStyleBuilder {
    static let libertyURL = URL(string: "https://tiles.openfreemap.org/styles/liberty")!
    /// Высоты (как у теней склонов в MapLayers): тот же источник, тот же номер — тайлы не качаются дважды.
    static let demSourceID = "v-relief-dem"
    static let demTiles = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
    static let colorReliefID = "v-color-relief"

    private static var folder: URL { URL.cachesDirectory.appending(path: "MapStyles") }

    /// Standard — адрес OpenFreeMap. Остальные — файл с поправленной копией Liberty;
    /// не вышло (нет сети и нет сохранённой копии) — Standard.
    static func url(for appearance: String) async -> URL {
        guard appearance != "standard", let liberty = await libertyJSON(),
              var style = (try? JSONSerialization.jsonObject(with: liberty)) as? [String: Any] else { return libertyURL }
        if appearance == "relief" { addRelief(to: &style) }
        if appearance == "calm" { calm(&style) }
        let file = folder.appending(path: "\(appearance).json")
        guard let data = try? JSONSerialization.data(withJSONObject: style) else { return libertyURL }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return libertyURL }
        return file
    }

    /// Стиль Liberty: свежий из сети (и сохраняем), а без сети — сохранённый.
    private static func libertyJSON() async -> Data? {
        let saved = folder.appending(path: "liberty-original.json")
        if let result = try? await URLSession.shared.data(from: libertyURL),
           (result.1 as? HTTPURLResponse)?.statusCode == 200 {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? result.0.write(to: saved, options: .atomic)
            return result.0
        }
        return try? Data(contentsOf: saved)
    }

    /// Номер первого слоя рек, дорог или домов: цвет по высоте кладём под них, над лесами и полями.
    private static func firstLineIndex(in layers: [[String: Any]]) -> Int {
        layers.firstIndex { ["waterway", "transportation", "building"].contains($0["source-layer"] as? String ?? "") }
            ?? layers.count
    }

    /// Relief: чем выше, тем темнее — от прозрачного у моря к тёмно-серому в горах; подписи вершин.
    private static func addRelief(to style: inout [String: Any]) {
        var sources = style["sources"] as? [String: Any] ?? [:]
        sources[demSourceID] = [
            "type": "raster-dem",
            "tiles": [demTiles],
            "tileSize": 256,
            "maxzoom": 15,
            "encoding": "terrarium",
            "attribution": "<a href=\"https://github.com/tilezen/joerd/blob/master/docs/attribution.md\">Terrain: Mapzen and its sources</a>",
        ] as [String: Any]
        style["sources"] = sources

        var layers = style["layers"] as? [[String: Any]] ?? []
        let colorRelief: [String: Any] = [
            "id": colorReliefID,
            "type": "color-relief",
            "source": demSourceID,
            "paint": [
                "color-relief-color": [
                    "interpolate", ["linear"], ["elevation"],
                    0, "rgba(90, 90, 90, 0)",
                    150, "rgba(90, 90, 90, 0.06)",
                    500, "rgba(80, 80, 80, 0.18)",
                    1000, "rgba(70, 70, 70, 0.32)",
                    1800, "rgba(55, 55, 55, 0.48)",
                    3000, "rgba(40, 40, 40, 0.62)",
                ] as [Any],
            ] as [String: Any],
        ]
        layers.insert(colorRelief, at: firstLineIndex(in: layers))

        // Вершины: название и высота, с 9-го приближения (если в стиле своих подписей вершин нет).
        if !layers.contains(where: { ($0["source-layer"] as? String) == "mountain_peak" }) {
            layers.append([
                "id": "v-peaks",
                "type": "symbol",
                "source": "openmaptiles",
                "source-layer": "mountain_peak",
                "minzoom": 9,
                "filter": ["has", "name"] as [Any],
                "layout": [
                    "text-field": ["case", ["has", "ele"],
                                   ["concat", ["get", "name"], "\n", ["to-string", ["get", "ele"]], " m"],
                                   ["get", "name"]] as [Any],
                    "text-font": ["Noto Sans Regular"],
                    "text-size": 11,
                ] as [String: Any],
                "paint": [
                    "text-color": "#2b2b2b",
                    "text-halo-color": "rgba(255, 255, 255, 0.9)",
                    "text-halo-width": 1.2,
                ] as [String: Any],
            ])
        }
        style["layers"] = layers
    }

    /// Calm: приглушённые леса и парки, серо-голубая вода, тёплый светлый фон, без значков заведений.
    private static func calm(_ style: inout [String: Any]) {
        guard var layers = style["layers"] as? [[String: Any]] else { return }
        for i in layers.indices {
            let type = layers[i]["type"] as? String ?? ""
            let sourceLayer = layers[i]["source-layer"] as? String ?? ""
            var paint = layers[i]["paint"] as? [String: Any] ?? [:]
            var layout = layers[i]["layout"] as? [String: Any] ?? [:]
            switch (type, sourceLayer) {
            case ("background", _):
                paint["background-color"] = "#f3f2ee"
            case ("fill", "landcover"), ("fill", "landuse"), ("fill", "park"):
                paint["fill-opacity"] = 0.25
            case ("fill", "water"):
                paint["fill-color"] = "#cbd5dc"
            case ("symbol", "poi"):
                layout["visibility"] = "none"
            default:
                continue
            }
            layers[i]["paint"] = paint
            layers[i]["layout"] = layout
        }
        style["layers"] = layers
    }
}
