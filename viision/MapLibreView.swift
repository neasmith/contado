//
//  MapLibreView.swift
//  viision
//
//  Карта MapLibre внутри SwiftUI. Подложка — стиль Positron от OpenFreeMap
//  (бесплатно, без ключа), поверх неё — тени рельефа из открытых данных высот
//  (AWS Terrain Tiles, тоже без ключа). Всё наше — свои слои поверх подложки:
//  поездки, выбранная поездка, кусок из хронологии, остановки, области.
//  Слои создаются один раз; при изменениях меняются только их данные и цвета.
//

import SwiftUI
import MapLibre

// MARK: - Что показать

/// Куда навести камеру. Новый id — новый подлёт, даже если цель та же.
struct MapCameraTarget: Equatable {
    enum Kind: Equatable {
        case everything        // все поездки
        case box(GeoBox)       // рамка: поездка, кусок, область
    }

    var kind: Kind
    var id = UUID()

    static var everything: MapCameraTarget { MapCameraTarget(kind: .everything) }
    static func box(_ box: GeoBox) -> MapCameraTarget { MapCameraTarget(kind: .box(box)) }
}

/// Нажатие на карту: куда нажали и какие поездки проходят рядом.
struct MapTap {
    let coordinate: CLLocationCoordinate2D
    let trackIDs: [String]
}

/// Подложка карты. Все — бесплатные и без ключа.
/// ВРЕМЕННО переключаются кнопкой на карте, чтобы сравнить на телефоне; потом оставим одну.
enum MapBaseStyle: String, CaseIterable {
    case liberty       // OpenFreeMap Liberty: цветная, как обычная туристическая карта
    case versatiles    // VersaTiles Colorful: другой сервер и своя схема данных (Shortbread)
    case dark          // OpenFreeMap Dark: тёмная

    var url: URL {
        switch self {
        case .liberty: return URL(string: "https://tiles.openfreemap.org/styles/liberty")!
        case .versatiles: return URL(string: "https://tiles.versatiles.org/assets/styles/colorful/style.json")!
        case .dark: return URL(string: "https://tiles.openfreemap.org/styles/dark")!
        }
    }

    var title: String {
        switch self {
        case .liberty: return "Liberty"
        case .versatiles: return "VersaTiles"
        case .dark: return "Dark"
        }
    }

    /// Тёмная подложка: обводки и тени рельефа нужны другие.
    var isDark: Bool { self == .dark }

    /// Жирный шрифт для наших подписей — из тех, что раздаёт сервер подложки (названия у них разные).
    var boldFont: String { self == .versatiles ? "noto_sans_bold" : "Noto Sans Bold" }

    var next: MapBaseStyle {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// Высота панели снизу: от неё зависит, сколько места оставить камере.
enum MapPanel: Equatable {
    case small, medium, large
}

/// Всё, что нарисовано на карте. Ключи — короткие признаки, по ним видно, что изменилось.
struct MapScene {
    var tracks: [Track]
    var tracksKey: String
    var selectedID: String?
    var focusedSegment: Int?
    var mode: MapMode
    var focus: Region?
    var areaChildren: [Region]
    var outlines: [Int64: AreaOutline]
    var style: AreaMapStyle
    var areasKey: String
    var streets: CityStreets?           // улицы открытого в Cities города

    var streetsKey: String {
        guard let streets else { return "" }
        return "\(streets.cityID)-\(streets.all.count)-\(streets.covered.count)"
    }

    /// Нарисовано то же самое (тысячи точек не сравниваем — только ключи).
    func looksSame(as other: MapScene) -> Bool {
        tracksKey == other.tracksKey && selectedID == other.selectedID
            && focusedSegment == other.focusedSegment && mode == other.mode
            && focus?.id == other.focus?.id && areasKey == other.areasKey && style == other.style
            && streetsKey == other.streetsKey
    }
}

// MARK: - Карта

struct MapLibreView: UIViewRepresentable {
    let scene: MapScene
    let camera: MapCameraTarget
    let panel: MapPanel
    let onTap: (MapTap) -> Void
    let baseStyle: MapBaseStyle

    func makeCoordinator() -> MapCoordinator { MapCoordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: baseStyle.url)
        context.coordinator.baseStyle = baseStyle
        view.delegate = context.coordinator
        view.isPitchEnabled = false
        view.logoView.isHidden = true
        // Снизу всё закрывает панель — значок авторов карты и компас ставим наверх, под переключатель.
        view.attributionButtonPosition = .topRight
        view.attributionButtonMargins = CGPoint(x: 8, y: 56)
        view.compassViewPosition = .topLeft
        view.compassViewMargins = CGPoint(x: 8, y: 56)
        // Пока поездки грузятся — вся Италия.
        view.setCenter(CLLocationCoordinate2D(latitude: 42.5, longitude: 12.5), zoomLevel: 4.5, animated: false)

        // Одно нажатие — выбрать поездку или область. Ждём, не двойное ли это нажатие (оно приближает карту).
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(MapCoordinator.handleTap(_:)))
        for recognizer in view.gestureRecognizers ?? [] {
            if let other = recognizer as? UITapGestureRecognizer, other.numberOfTapsRequired == 2 {
                tap.require(toFail: other)
            }
        }
        view.addGestureRecognizer(tap)

        context.coordinator.mapView = view
        context.coordinator.onTap = onTap
        return view
    }

    func updateUIView(_ view: MLNMapView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.switchBase(to: baseStyle)
        context.coordinator.update(scene: scene, camera: camera, panel: panel)
    }
}

// MARK: - Управление картой

final class MapCoordinator: NSObject {
    weak var mapView: MLNMapView?
    var onTap: ((MapTap) -> Void)?
    var baseStyle: MapBaseStyle = .liberty

    private var style: MLNStyle?
    private var scene: MapScene?
    private var camera: MapCameraTarget?
    private var panel: MapPanel = .medium

    // Что уже нарисовано — чтобы не перерисовывать лишнее.
    private var drawnTracks: String?
    private var drawnSelection: String?
    private var drawnFocused: String?
    private var drawnLook: String?
    private var drawnAreas: String?
    private var drawnAreaStyle: AreaMapStyle?
    private var drawnStreets: String?
    private var movedCameraID: UUID?
    private var hasMoved = false

    func update(scene: MapScene, camera: MapCameraTarget, panel: MapPanel) {
        self.scene = scene
        self.camera = camera
        self.panel = panel
        // Подложка ещё грузится — нарисуем и подлетим, когда загрузится.
        guard let style else { return }
        draw(scene, in: style)
        move(to: camera)
    }

    /// Сменить подложку. Наши слои пропадут вместе со старой — добавятся заново, когда новая загрузится.
    func switchBase(to newStyle: MapBaseStyle) {
        guard newStyle != baseStyle, let mapView else { return }
        baseStyle = newStyle
        style = nil
        mapView.styleURL = newStyle.url
    }

    fileprivate func styleLoaded(_ style: MLNStyle) {
        self.style = style
        BaseMapFixes.apply(to: style, dark: baseStyle.isDark)
        MapLayers.add(to: style, base: baseStyle)
        drawnTracks = nil
        drawnSelection = nil
        drawnFocused = nil
        drawnLook = nil
        drawnAreas = nil
        drawnAreaStyle = nil
        drawnStreets = nil
        if let scene { draw(scene, in: style) }
        if let camera { move(to: camera) }
    }

    // MARK: Рисование

    private func draw(_ scene: MapScene, in style: MLNStyle) {
        let tracksChanged = drawnTracks != scene.tracksKey
        if tracksChanged {
            drawnTracks = scene.tracksKey
            set(MapLayers.tracks, MapShapes.lines(scene.tracks.map { (track: $0.id, pieces: $0.mapPieces) }), in: style)
        }

        let selected = scene.tracks.first { $0.id == scene.selectedID }
        let selection = scene.selectedID ?? ""
        if tracksChanged || drawnSelection != selection {
            drawnSelection = selection
            set(MapLayers.selected, MapShapes.lines(selected.map { [(track: $0.id, pieces: $0.mapPieces)] } ?? []), in: style)
            set(MapLayers.stops, MapShapes.stops(selected?.stops ?? []), in: style)
        }

        let focused = "\(selection)-\(scene.focusedSegment ?? -1)"
        if tracksChanged || drawnFocused != focused {
            drawnFocused = focused
            let pieces = selected?.mapPieces.filter { $0.id == scene.focusedSegment } ?? []
            let stops = selected?.stops.filter { $0.id == scene.focusedSegment } ?? []
            set(MapLayers.focused, MapShapes.lines([(track: selection, pieces: pieces)]), in: style)
            set(MapLayers.stopFocus, MapShapes.stops(stops), in: style)
        }

        // Улицы открытого города: все — серым, пройденные куски — цветом. Треки при этом прячем.
        if drawnStreets != scene.streetsKey {
            drawnStreets = scene.streetsKey
            set(MapLayers.streetsAll, MapShapes.paths(scene.streets?.all ?? []), in: style)
            set(MapLayers.streetsCovered, MapShapes.paths(scene.streets?.covered ?? []), in: style)
        }

        let look = "\(scene.mode)-\(scene.selectedID != nil)-\(scene.streets != nil)"
        if drawnLook != look {
            drawnLook = look
            MapLayers.styleTracks(in: style, mode: scene.mode, hasSelection: scene.selectedID != nil,
                                  hidden: scene.streets != nil)
        }

        let areas = "\(scene.mode)-\(scene.areasKey)"
        if drawnAreas != areas || drawnAreaStyle != scene.style {
            drawnAreas = areas
            drawnAreaStyle = scene.style
            let shapes = scene.mode == .activities
                ? MapShapes.AreaShapes.empty
                : MapShapes.areas(focus: scene.focus, children: scene.areaChildren,
                                  outlines: scene.outlines, style: scene.style)
            set(MapLayers.areaFill, shapes.fills, in: style)
            set(MapLayers.areaLine, shapes.borders, in: style)
            set(MapLayers.areaFocus, shapes.focus, in: style)
            set(MapLayers.areaLabels, shapes.labels, in: style)
        }
    }

    private func set(_ sourceID: String, _ shape: MLNShape, in style: MLNStyle) {
        (style.source(withIdentifier: sourceID) as? MLNShapeSource)?.shape = shape
    }

    // MARK: Нажатие

    /// Какие поездки под пальцем: ищем линии треков в квадрате 44×44 точки вокруг нажатия.
    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let mapView else { return }
        let point = gesture.location(in: mapView)
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        let rect = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
        let layers: Set<String> = ["\(MapLayers.tracks)-thick", "\(MapLayers.tracks)-thin",
                                   "\(MapLayers.selected)-thick", "\(MapLayers.selected)-thin"]
        var ids: [String] = []
        for feature in mapView.visibleFeatures(in: rect, styleLayerIdentifiers: layers) {
            if let id = feature.attribute(forKey: "track") as? String, !ids.contains(id) {
                ids.append(id)
            }
        }
        onTap?(MapTap(coordinate: coordinate, trackIDs: ids))
    }

    // MARK: Камера

    private func move(to target: MapCameraTarget) {
        guard target.id != movedCameraID, let mapView, let scene else { return }
        movedCameraID = target.id
        let wanted: GeoBox?
        switch target.kind {
        case .everything: wanted = GeoBox.combined(scene.tracks.map(\.box))
        case .box(let value): wanted = value
        }
        guard let box = wanted, mapView.bounds.width > 1, mapView.bounds.height > 1 else { return }
        let bounds = MLNCoordinateBounds(
            sw: CLLocationCoordinate2D(latitude: box.minLatitude, longitude: box.minLongitude),
            ne: CLLocationCoordinate2D(latitude: box.maxLatitude, longitude: box.maxLongitude))
        mapView.setVisibleCoordinateBounds(bounds, edgePadding: padding(in: mapView),
                                           animated: hasMoved, completionHandler: nil)
        hasMoved = true
    }

    /// Свободное место для камеры: сверху — переключатель режимов, снизу — панель.
    private func padding(in view: MLNMapView) -> UIEdgeInsets {
        let height = view.bounds.height
        let top = view.safeAreaInsets.top + 56
        var bottom: CGFloat
        switch panel {
        case .small: bottom = 110 + 24
        case .medium, .large: bottom = height * 0.5 + 16
        }
        // На маленьком экране оставляем карте хотя бы 120 точек.
        bottom = min(bottom, max(24, height - top - 120))
        return UIEdgeInsets(top: top, left: 24, bottom: bottom, right: 24)
    }
}

extension MapCoordinator: MLNMapViewDelegate {
    /// Подложка загрузилась — можно добавлять свои слои.
    @objc(mapView:didFinishLoadingStyle:)
    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        styleLoaded(style)
    }
}

// MARK: - Слои

/// Наши источники данных и слои на карте. Снизу вверх:
/// (вода и леса подложки) → тени рельефа → (реки, дома, дороги подложки) → заливка областей → все поездки →
/// улицы города (все и пройденные) → границы областей → контур выбранной области →
/// выбранная поездка → кусок из хронологии → (подписи подложки) → подписи областей → остановки.
enum MapLayers {
    static let tracks = "v-tracks"
    static let selected = "v-selected"
    static let focused = "v-focused"
    static let stops = "v-stops"
    static let stopFocus = "v-stop-focus"
    static let areaFill = "v-area-fill"
    static let areaLine = "v-area-line"
    static let areaFocus = "v-area-focus"
    static let areaLabels = "v-area-labels"
    static let relief = "v-relief"
    static let streetsAll = "v-streets-all"
    static let streetsCovered = "v-streets-covered"

    /// Высоты: открытый набор AWS Terrain Tiles (формат Terrarium), до 15-го приближения.
    private static let reliefTiles = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
    private static let reliefAttribution =
        "<a href=\"https://github.com/tilezen/joerd/blob/master/docs/attribution.md\">Terrain: Mapzen and its sources</a>"

    /// Цвет берётся из данных: у каждой линии и области он записан строкой.
    private static let colorFromData: NSExpression = {
        let json: [Any] = ["to-color", ["get", "color"]]
        return NSExpression(mglJSONObject: json)
    }()

    /// На тёмной подложке обводки тёмные, подписи светлые, тени рельефа гуще.
    static func add(to style: MLNStyle, base: MapBaseStyle) {
        let dark = base.isDark
        addRelief(to: style, dark: dark)
        let casingColor = dark ? UIColor(white: 0.08, alpha: 1) : UIColor.white

        var sources: [String: MLNShapeSource] = [:]
        for id in [tracks, selected, focused, stops, stopFocus, areaFill, areaLine, areaFocus, areaLabels,
                   streetsAll, streetsCovered] {
            if let old = style.source(withIdentifier: id) as? MLNShapeSource {
                sources[id] = old
            } else {
                let source = MLNShapeSource(identifier: id, shape: nil, options: nil)
                style.addSource(source)
                sources[id] = source
            }
        }

        // Линии — под подписями подложки (названия городов и улиц остаются читаемыми).
        let firstLabel = style.layers.first { $0 is MLNSymbolStyleLayer }
        func insert(_ layer: MLNStyleLayer) {
            guard style.layer(withIdentifier: layer.identifier) == nil else { return }
            if let firstLabel { style.insertLayer(layer, below: firstLabel) } else { style.addLayer(layer) }
        }
        func addOnTop(_ layer: MLNStyleLayer) {
            guard style.layer(withIdentifier: layer.identifier) == nil else { return }
            style.addLayer(layer)
        }

        if let source = sources[areaFill] {
            let layer = MLNFillStyleLayer(identifier: areaFill, source: source)
            layer.fillColor = colorFromData
            insert(layer)
        }
        if let source = sources[tracks] {
            // Обводка под поездками (на светлой подложке белая) — чтобы они читались, как в Komoot.
            let casing = line("\(tracks)-casing", source, thin: false)
            casing.lineColor = NSExpression(forConstantValue: casingColor)
            casing.lineWidth = byZoom([5: 3, 10: 4.5, 14: 7, 17: 10])
            insert(casing)
            insert(line("\(tracks)-thick", source, thin: false))
            insert(line("\(tracks)-thin", source, thin: true))
        }
        // Улицы: чем ближе карта, тем линии толще.
        if let source = sources[streetsAll] {
            let layer = line(streetsAll, source, thin: nil)
            layer.lineColor = NSExpression(forConstantValue: UIColor(white: dark ? 0.7 : 0.45, alpha: 0.55))
            layer.lineWidth = byZoom([12: 0.6, 15: 1.2, 18: 3])
            insert(layer)
        }
        if let source = sources[streetsCovered] {
            let layer = line(streetsCovered, source, thin: nil)
            layer.lineColor = NSExpression(forConstantValue: UIColor.systemGreen)
            layer.lineWidth = byZoom([12: 1.5, 15: 3, 18: 6])
            insert(layer)
        }
        if let source = sources[areaLine] {
            let layer = line(areaLine, source, thin: nil)
            layer.lineWidth = NSExpression(forConstantValue: 1.5)
            insert(layer)
        }
        if let source = sources[areaFocus] {
            let layer = line(areaFocus, source, thin: nil)
            layer.lineColor = NSExpression(forConstantValue: UIColor.systemRed)
            layer.lineWidth = NSExpression(forConstantValue: 3)
            insert(layer)
        }
        if let source = sources[selected] {
            let casing = line("\(selected)-casing", source, thin: false)
            casing.lineColor = NSExpression(forConstantValue: casingColor)
            casing.lineWidth = byZoom([5: 5, 10: 6.5, 14: 9, 17: 13])
            insert(casing)
            let thick = line("\(selected)-thick", source, thin: false)
            thick.lineWidth = byZoom([5: 3, 10: 4, 14: 6, 17: 9])
            insert(thick)
            let thin = line("\(selected)-thin", source, thin: true)
            thin.lineWidth = byZoom([5: 1.5, 14: 2.5, 17: 3.5])
            insert(thin)
        }
        if let source = sources[focused] {
            // Белая подложка, чтобы выбранный кусок выделялся.
            let under = line("\(focused)-under", source, thin: nil)
            under.lineColor = NSExpression(forConstantValue: UIColor.white)
            under.lineWidth = byZoom([5: 7, 14: 11, 17: 15])
            under.lineCap = NSExpression(forConstantValue: "round")
            insert(under)
            let thick = line("\(focused)-thick", source, thin: false)
            thick.lineWidth = byZoom([5: 4, 14: 7, 17: 10])
            insert(thick)
            let thin = line("\(focused)-thin", source, thin: true)
            thin.lineWidth = byZoom([5: 1.5, 14: 2.8, 17: 4])
            insert(thin)
        }

        if let source = sources[areaLabels] {
            let layer = MLNSymbolStyleLayer(identifier: areaLabels, source: source)
            layer.text = NSExpression(forKeyPath: "name")
            layer.textFontNames = NSExpression(forConstantValue: [base.boldFont])
            layer.textFontSize = NSExpression(forConstantValue: 12)
            layer.textColor = NSExpression(forConstantValue: UIColor(white: dark ? 0.92 : 0.15, alpha: 1))
            layer.textHaloColor = NSExpression(forConstantValue: dark ? UIColor.black : UIColor.white)
            layer.textHaloWidth = NSExpression(forConstantValue: 1.5)
            addOnTop(layer)
        }
        if let source = sources[stops] {
            let layer = MLNCircleStyleLayer(identifier: stops, source: source)
            layer.circleRadius = NSExpression(forKeyPath: "radius")
            layer.circleColor = NSExpression(forConstantValue: UIColor.white)
            layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.black.withAlphaComponent(0.7))
            layer.circleStrokeWidth = NSExpression(forConstantValue: 2)
            addOnTop(layer)
        }
        if let source = sources[stopFocus] {
            let layer = MLNCircleStyleLayer(identifier: stopFocus, source: source)
            layer.circleRadius = NSExpression(forConstantValue: 9)
            layer.circleColor = NSExpression(forConstantValue: UIColor.systemOrange)
            layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.black.withAlphaComponent(0.7))
            layer.circleStrokeWidth = NSExpression(forConstantValue: 2)
            addOnTop(layer)
        }
    }

    /// Тени склонов. Лёгкие, чтобы не спорили с треками: видно, где начинаются холмы.
    /// Кладём над водой и лесами подложки, но под реками, домами и дорогами.
    private static func addRelief(to style: MLNStyle, dark: Bool) {
        guard style.layer(withIdentifier: relief) == nil else { return }
        let sourceID = "\(relief)-dem"
        let source: MLNSource
        if let old = style.source(withIdentifier: sourceID) {
            source = old
        } else {
            let options: [MLNTileSourceOption: Any] = [
                .tileSize: 256,
                .maximumZoomLevel: 15,
                .demEncoding: MLNDEMEncoding.terrarium.rawValue,
                .attributionHTMLString: reliefAttribution,
            ]
            let dem = MLNRasterDEMSource(identifier: sourceID, tileURLTemplates: [reliefTiles], options: options)
            style.addSource(dem)
            source = dem
        }
        let layer = MLNHillshadeStyleLayer(identifier: relief, source: source)
        layer.hillshadeExaggeration = NSExpression(forConstantValue: 0.35)
        // Цвета теней и света здесь — списки (по одному на источник света), а не один цвет:
        // один цвет карта не принимает и приложение падает.
        // На тёмной подложке светлые склоны почти не подсвечиваем — иначе карта «пылит».
        layer.hillshadeShadowColor = NSExpression(forConstantValue: [dark ? UIColor(white: 0, alpha: 0.5)
                                                                          : UIColor(white: 0.2, alpha: 0.35)])
        layer.hillshadeHighlightColor = NSExpression(forConstantValue: [UIColor(white: 1, alpha: dark ? 0.06 : 0.25)])
        layer.hillshadeAccentColor = NSExpression(forConstantValue: UIColor(white: dark ? 0 : 0.3, alpha: 0.15))
        // Под реками, дорогами и домами, но над лесами и полями — так в любой из подложек.
        // Названия слоёв данных — из обеих схем: OpenMapTiles (OpenFreeMap) и Shortbread (VersaTiles).
        let anchor = style.layers.first { layer in
            guard let vector = layer as? MLNVectorStyleLayer else { return false }
            return BaseMapFixes.waterLines.union(BaseMapFixes.roads).union(BaseMapFixes.buildings)
                .contains(vector.sourceLayerIdentifier ?? "")
        }
        if let anchor {
            style.insertLayer(layer, below: anchor)
        } else if let firstLabel = style.layers.first(where: { $0 is MLNSymbolStyleLayer }) {
            style.insertLayer(layer, below: firstLabel)
        } else {
            style.addLayer(layer)
        }
    }

    /// Линия со скруглёнными углами. thin: true — только тонкие куски (метро, без GPS),
    /// false — только обычные, nil — все.
    private static func line(_ id: String, _ source: MLNSource, thin: Bool?) -> MLNLineStyleLayer {
        let layer = MLNLineStyleLayer(identifier: id, source: source)
        layer.lineJoin = NSExpression(forConstantValue: "round")
        layer.lineCap = NSExpression(forConstantValue: thin == true ? "butt" : "round")
        layer.lineColor = colorFromData
        if let thin {
            layer.predicate = NSPredicate(format: "stroke == %@", thin ? "thin" : "thick")
        }
        return layer
    }

    /// Толщина линии, плавно растущая с приближением карты: [уровень приближения: толщина].
    private static func byZoom(_ stops: [Double: Double]) -> NSExpression {
        var json: [Any] = ["interpolate", ["linear"], ["zoom"]]
        for zoom in stops.keys.sorted() {
            json.append(zoom)
            json.append(stops[zoom] ?? 1)
        }
        return NSExpression(mglJSONObject: json)
    }

    /// Все поездки: в Activities — цветные (или серые, если выбрана одна),
    /// в Places и Cities — серый фон под областями. hidden — спрятать (в Cities, когда видны улицы).
    static func styleTracks(in style: MLNStyle, mode: MapMode, hasSelection: Bool, hidden: Bool) {
        guard let thick = style.layer(withIdentifier: "\(tracks)-thick") as? MLNLineStyleLayer,
              let thin = style.layer(withIdentifier: "\(tracks)-thin") as? MLNLineStyleLayer else { return }
        let casing = style.layer(withIdentifier: "\(tracks)-casing")
        thick.isVisible = !hidden
        thin.isVisible = !hidden
        // Обводка — только когда все поездки цветные (в Activities, ничего не выбрано).
        let colorful = mode == .activities && !hasSelection
        casing?.isVisible = !hidden && colorful
        let color: NSExpression
        if mode != .activities {
            color = NSExpression(forConstantValue: UIColor.systemGray.withAlphaComponent(0.5))
        } else if hasSelection {
            color = NSExpression(forConstantValue: UIColor.systemGray.withAlphaComponent(0.45))
        } else {
            color = colorFromData
        }
        thick.lineColor = color
        thin.lineColor = color
        // Толщина растёт с приближением: издалека тонко, вблизи хорошо видно.
        if colorful {
            thick.lineWidth = byZoom([5: 1.5, 10: 2.5, 14: 4.5, 17: 7])
            thin.lineWidth = byZoom([5: 1, 14: 1.8, 17: 2.6])
        } else {
            thick.lineWidth = byZoom([5: 1, 14: 2.5, 17: 4])
            thin.lineWidth = byZoom([5: 1, 14: 1.5, 17: 2])
        }
    }
}

// MARK: - Поправки к подложкам

/// Поправки к чужим стилям: сразу после загрузки подложки, до наших слоёв.
enum BaseMapFixes {
    /// Слои данных подложки по смыслу — в двух схемах:
    /// OpenMapTiles (OpenFreeMap: Liberty, Dark) и Shortbread (VersaTiles).
    static let waterLines: Set<String> = ["waterway", "water_lines"]
    static let roads: Set<String> = ["transportation", "streets", "street_polygons", "bridges"]
    static let buildings: Set<String> = ["building", "buildings"]
    static let ferries = "v-ferries"

    static func apply(to style: MLNStyle, dark: Bool) {
        buildingsUnderRoads(in: style)
        addFerries(to: style, dark: dark)
    }

    private static func sourceLayer(_ layer: MLNStyleLayer) -> String {
        (layer as? MLNVectorStyleLayer)?.sourceLayerIdentifier ?? ""
    }

    /// В Liberty на приближениях 13–14 дома нарисованы поверх дорог. А дома в плотном центре
    /// на этих приближениях приходят слитыми в сплошные пятна — и пятно закрывает улицы.
    /// Переносим плоские слои домов под первый слой дорог, как в остальных стилях.
    private static func buildingsUnderRoads(in style: MLNStyle) {
        let layers = style.layers
        guard let roadIndex = layers.firstIndex(where: { roads.contains(sourceLayer($0)) }) else { return }
        let road = layers[roadIndex]
        for layer in layers[roadIndex...] where layer is MLNFillStyleLayer && buildings.contains(sourceLayer(layer)) {
            style.removeLayer(layer)
            style.insertLayer(layer, below: road)
        }
    }

    /// Паромы голубым пунктиром, как в Bright. В Liberty и Dark их нет, в VersaTiles есть свои.
    /// Одна простая линия из тех же уже скачанных данных — телефону это ничего не стоит.
    private static func addFerries(to style: MLNStyle, dark: Bool) {
        guard style.layer(withIdentifier: ferries) == nil,
              let source = style.source(withIdentifier: "openmaptiles"),
              !style.layers.contains(where: { $0.identifier.localizedCaseInsensitiveContains("ferry") })
        else { return }
        let layer = MLNLineStyleLayer(identifier: ferries, source: source)
        layer.sourceLayerIdentifier = "transportation"
        layer.predicate = NSPredicate(format: "%K == %@", "class", "ferry")
        layer.lineColor = NSExpression(forConstantValue: dark
            ? UIColor(red: 0.3, green: 0.45, blue: 0.55, alpha: 1)
            : UIColor(red: 108 / 255, green: 159 / 255, blue: 182 / 255, alpha: 1))
        layer.lineWidth = NSExpression(forConstantValue: 1.1)
        layer.lineDashPattern = NSExpression(forConstantValue: [2, 2])
        layer.lineJoin = NSExpression(forConstantValue: "round")
        // Над водой, под дорогами.
        if let road = style.layers.first(where: { roads.contains(sourceLayer($0)) }) {
            style.insertLayer(layer, below: road)
        } else {
            style.addLayer(layer)
        }
    }
}

// MARK: - Данные для слоёв

enum MapShapes {
    static var empty: MLNShape { MLNShapeCollectionFeature(shapes: []) }

    /// Простые линии без свойств: улицы города.
    static func paths(_ lines: [[GeoPoint]]) -> MLNShape {
        var features: [MLNShape] = []
        features.reserveCapacity(lines.count)
        for line in lines where line.count >= 2 {
            let coordinates = line.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            features.append(MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count)))
        }
        return MLNShapeCollectionFeature(shapes: features)
    }

    /// Куски поездок: у каждого цвет, «толщина» (обычный или тонкий) и номер поездки —
    /// по нему нажатие на карту узнаёт, что за поездка под пальцем.
    static func lines(_ tracks: [(track: String, pieces: [MapPiece])]) -> MLNShape {
        var features: [MLNShape] = []
        for item in tracks {
            for piece in item.pieces {
                let coordinates = piece.coordinates
                guard coordinates.count >= 2 else { continue }
                let feature = MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
                feature.attributes = [
                    "color": piece.kind.color.mapString(),
                    "stroke": piece.kind.isThinOnMap ? "thin" : "thick",
                    "track": item.track,
                ]
                features.append(feature)
            }
        }
        return MLNShapeCollectionFeature(shapes: features)
    }

    /// Остановки: от 10 минут — кружок крупнее.
    static func stops(_ stops: [StopPoint]) -> MLNShape {
        let features: [MLNShape] = stops.map { stop -> MLNShape in
            let feature = MLNPointFeature()
            feature.coordinate = stop.coordinate
            feature.attributes = ["radius": stop.duration >= 600 ? 7.0 : 4.5]
            return feature
        }
        return MLNShapeCollectionFeature(shapes: features)
    }

    struct AreaShapes {
        let fills: MLNShape
        let borders: MLNShape
        let focus: MLNShape
        let labels: MLNShape

        static var empty: AreaShapes {
            AreaShapes(fills: MapShapes.empty, borders: MapShapes.empty,
                       focus: MapShapes.empty, labels: MapShapes.empty)
        }
    }

    /// Выбранная область (красный контур) и её части: заливка, границы, подписи.
    /// Подписи, которые налезают друг на друга, карта прячет сама.
    static func areas(focus: Region?, children: [Region], outlines: [Int64: AreaOutline],
                      style: AreaMapStyle) -> AreaShapes {
        var fills: [MLNShape] = []
        var borders: [MLNShape] = []
        var labels: [MLNShape] = []
        for (index, child) in children.enumerated() {
            guard let outline = outlines[child.id] else { continue }
            let look = AreaLook.of(child, index: index, style: style)
            let fillColor = look.fill.mapString(opacity: look.fillOpacity)
            let borderColor = look.border.mapString(opacity: look.borderOpacity)
            for ring in outline.rings.indices {
                let coordinates = outline.coordinates(ring)
                guard coordinates.count >= 4 else { continue }
                if look.fillOpacity > 0 {
                    let polygon = MLNPolygonFeature(coordinates: coordinates, count: UInt(coordinates.count))
                    polygon.attributes = ["color": fillColor]
                    fills.append(polygon)
                }
                let border = MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
                border.attributes = ["color": borderColor]
                borders.append(border)
            }
            let label = MLNPointFeature()
            label.coordinate = outline.labelCoordinate
            label.attributes = ["name": child.name]
            labels.append(label)
        }

        var focusLines: [MLNShape] = []
        if let focus, let outline = outlines[focus.id] {
            for ring in outline.rings.indices {
                let coordinates = outline.coordinates(ring)
                guard coordinates.count >= 2 else { continue }
                focusLines.append(MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count)))
            }
        }

        return AreaShapes(fills: MLNShapeCollectionFeature(shapes: fills),
                          borders: MLNShapeCollectionFeature(shapes: borders),
                          focus: MLNShapeCollectionFeature(shapes: focusLines),
                          labels: MLNShapeCollectionFeature(shapes: labels))
    }
}
