//
//  MapStyle.swift
//  viision
//
//  Вид карты (настройки → Map style):
//  • Standard — Liberty от OpenFreeMap, как есть;
//  • Relief — копия Liberty с правками: карта в целом темнее (меньше яркого белого), холмы и горы
//    темнеют с высотой (от светло-серого к тёмно-серому) и рисуются резче, вершины подписаны,
//    дороги темнее — автострады тёмно-оранжевые, обычные дороги — охристые, чтобы их не путать.
//  Копия — файл в Caches, карта открывает его как обычный стиль. Цвет по высоте — слой color-relief,
//  резкие склоны — способ «igor» у теней склонов (оба есть в ядре MapLibre с версии 6.24),
//  высоты — те же тайлы AWS, что и у теней склонов в Standard.
//

import Foundation

/// Вид карты.
enum MapAppearance: String, CaseIterable, Identifiable {
    case standard, relief

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .relief: return "Relief"
        }
    }

    /// Насколько сильные тени склонов в этом виде.
    var shadeStrength: Double {
        switch self {
        case .standard: return 0.35
        case .relief: return 0.8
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
    static let hillshadeID = "v-relief"                 // тот же номер, что у теней склонов в MapLayers

    private static var folder: URL { URL.cachesDirectory.appending(path: "MapStyles") }

    /// Standard — адрес OpenFreeMap. Остальные — файл с поправленной копией Liberty;
    /// не вышло (нет сети и нет сохранённой копии) — Standard.
    static func url(for appearance: String) async -> URL {
        guard appearance != "standard", let liberty = await libertyJSON(),
              var style = (try? JSONSerialization.jsonObject(with: liberty)) as? [String: Any] else { return libertyURL }
        if appearance == "relief" {
            addRelief(to: &style)
            darken(&style)
        }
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
                    0, "rgba(80, 80, 80, 0)",
                    100, "rgba(80, 80, 80, 0.08)",
                    300, "rgba(75, 75, 75, 0.2)",
                    700, "rgba(65, 65, 65, 0.34)",
                    1200, "rgba(55, 55, 55, 0.47)",
                    2000, "rgba(45, 45, 45, 0.58)",
                    3000, "rgba(35, 35, 35, 0.68)",
                ] as [Any],
            ] as [String: Any],
        ]
        // Тени склонов здесь же, сразу над цветом по высоте: способ «igor» рисует склоны резче,
        // тени темнее, блики слабее — меньше «засвеченных» гор. Свои тени MapLayers тогда не добавляет.
        let hillshade: [String: Any] = [
            "id": hillshadeID,
            "type": "hillshade",
            "source": demSourceID,
            "paint": [
                "hillshade-method": "igor",
                "hillshade-exaggeration": 0.8,
                "hillshade-shadow-color": ["rgba(30, 30, 30, 0.6)"],
                "hillshade-highlight-color": ["rgba(255, 255, 255, 0.12)"],
                "hillshade-accent-color": "rgba(40, 40, 40, 0.2)",
            ] as [String: Any],
        ]
        let anchor = firstLineIndex(in: layers)
        layers.insert(hillshade, at: anchor)
        layers.insert(colorRelief, at: anchor)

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

    /// Relief: меньше яркого белого — фон, мелкие дороги и вода темнее; дороги темнее, но автострады
    /// (тёмно-оранжевые) по-прежнему отличаются от обычных дорог (охристых).
    private static func darken(_ style: inout [String: Any]) {
        guard var layers = style["layers"] as? [[String: Any]] else { return }
        for i in layers.indices {
            let id = layers[i]["id"] as? String ?? ""
            let type = layers[i]["type"] as? String ?? ""
            let sourceLayer = layers[i]["source-layer"] as? String ?? ""
            var paint = layers[i]["paint"] as? [String: Any] ?? [:]
            if type == "background" {
                paint["background-color"] = "#e6e2da"
            } else if type == "fill" && sourceLayer == "water" {
                paint["fill-color"] = "rgb(138, 170, 232)"
            } else if type == "line" && sourceLayer == "transportation" {
                guard let color = roadColor(for: id) else { continue }
                paint["line-color"] = color
            } else {
                continue
            }
            layers[i]["paint"] = paint
        }
        style["layers"] = layers
    }

    /// Новый цвет дороги по номеру слоя Liberty (road_…, bridge_…, tunnel_…); nil — не трогаем (железные дороги).
    private static func roadColor(for id: String) -> String? {
        let casing = id.hasSuffix("_casing")
        if id.contains("motorway") { return casing ? "#a85a1c" : "#dc7f35" }      // автострады — тёмно-оранжевые
        if id.contains("trunk_primary") || id.contains("secondary_tertiary") || id.hasSuffix("_link")
            || id.hasSuffix("_link_casing") {
            return casing ? "#b48a3c" : "#e2bd62"                                   // обычные дороги — охра
        }
        if id.contains("minor") || id.contains("service_track") || id.contains("street") {
            return casing ? "#b3afa8" : "#f1eee8"                                   // мелкие — не чисто белые
        }
        if id.contains("path_pedestrian") { return casing ? nil : "#f1eee8" }
        return nil
    }
}
