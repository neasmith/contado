//
//  MapLibreView.swift
//  Contado
//
//  Карта MapLibre внутри SwiftUI. Подложка — стиль Liberty от OpenFreeMap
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
        case everything        // все показанные поездки
        case home              // где катаешься чаще всего (без самых далёких поездок)
        case box(GeoBox)       // рамка: поездка, кусок, область
    }

    var kind: Kind
    var id = UUID()

    static var everything: MapCameraTarget { MapCameraTarget(kind: .everything) }
    static var home: MapCameraTarget { MapCameraTarget(kind: .home) }
    static func box(_ box: GeoBox) -> MapCameraTarget { MapCameraTarget(kind: .box(box)) }
}

/// Нажатие на карту: куда нажали и какие поездки проходят рядом.
struct MapTap {
    let coordinate: CLLocationCoordinate2D
    let trackIDs: [String]
}

/// Подложка карты: стиль Liberty от OpenFreeMap — бесплатно, без ключа и без лимитов.
/// Выбрали на телефоне из Positron, Bright, Liberty, VersaTiles Colorful и OpenFreeMap Dark.
enum MapBase {
    static let styleURL = URL(string: "https://tiles.openfreemap.org/styles/liberty")!
}

/// Высота панели снизу: от неё зависит, сколько места оставить камере.
enum MapPanel: Equatable {
    case small, gapEdit, medium, large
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
    var gap: GapEdit? = nil             // пропуск, который сейчас восстанавливают
    var part: PartEdit? = nil           // часть поездки, которую сейчас правят
    var ferries = true                  // настройки: паромы
    var relief = true                   // настройки: тени рельефа (и цвет по высоте в виде Relief)
    var appearance: MapAppearance = .standard   // настройки: вид карты (MapStyle.swift)
    var recording: [GeoPoint]? = nil    // идущая запись (nil — не пишем): линия и «я здесь» (Recorder.swift)

    /// Нарисовано то же самое (тысячи точек не сравниваем — только ключи).
    func looksSame(as other: MapScene) -> Bool {
        tracksKey == other.tracksKey && selectedID == other.selectedID
            && focusedSegment == other.focusedSegment && mode == other.mode
            && focus?.id == other.focus?.id && areasKey == other.areasKey && style == other.style
            && gap?.mapKey == other.gap?.mapKey && part?.mapKey == other.part?.mapKey
            && ferries == other.ferries && relief == other.relief && appearance == other.appearance
            && recording?.count == other.recording?.count
    }
}

// MARK: - Карта

struct MapLibreView: UIViewRepresentable {
    let scene: MapScene
    let camera: MapCameraTarget
    let panel: MapPanel
    let onTap: (MapTap) -> Void
    let onGapGesture: (GapGesture) -> Void
    let onPartGesture: (PartGesture) -> Void

    func makeCoordinator() -> MapCoordinator { MapCoordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: MapBase.styleURL)
        view.delegate = context.coordinator
        view.isPitchEnabled = false
        view.logoView.isHidden = true
        // Постоянного значка «i» нет: подпись авторов карты показывает ContentView при запуске
        // (по правилам OSMF она может исчезнуть через 5 секунд), полный список — в «о приложении».
        view.attributionButton.isHidden = true
        // Родной компас — в верхнем ряду слева, напротив шестерёнки (появляется, когда карта повёрнута).
        view.compassViewPosition = .topLeft
        view.compassViewMargins = CGPoint(x: 17, y: 0)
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

        // Удержание пальца — схватить точку пропуска, его путь или ручку части поездки и тащить
        // (только пока правишь на карте).
        // Короткое нажатие ждёт, не удержание ли это: удержание сразу отпадает, когда палец поднят.
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(MapCoordinator.handleHold(_:)))
        hold.minimumPressDuration = 0.25
        hold.delegate = context.coordinator
        view.addGestureRecognizer(hold)
        tap.require(toFail: hold)

        context.coordinator.mapView = view
        context.coordinator.onTap = onTap
        context.coordinator.onGapGesture = onGapGesture
        context.coordinator.onPartGesture = onPartGesture
        return view
    }

    func updateUIView(_ view: MLNMapView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onGapGesture = onGapGesture
        context.coordinator.onPartGesture = onPartGesture
        context.coordinator.update(scene: scene, camera: camera, panel: panel)
    }
}

// MARK: - Управление картой

final class MapCoordinator: NSObject {
    weak var mapView: MLNMapView?
    var onTap: ((MapTap) -> Void)?
    var onGapGesture: ((GapGesture) -> Void)?
    var onPartGesture: ((PartGesture) -> Void)?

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
    private var drawnGap: String?
    private var drawnPart: String?
    private var drawnOptions: String?
    private var drawnRecording: Int?
    private var isFollowing = false      // идёт запись: карта следует за тобой, камеру не трогаем
    private var movedCameraID: UUID?
    private var hasMoved = false

    /// Что сейчас тащит палец, пока правишь пропуск.
    private enum DragTarget {
        case move(Int)      // свою точку номер N
        case insert(Int)    // путь: появится новая точка номер N
        case start          // начало пропуска: где пропал GPS
        case end            // конец пропуска: где GPS вернулся
        case partFrom       // начало выбранной части поездки
        case partTo         // конец выбранной части поездки
    }
    private var dragTarget: DragTarget?
    private var dragPartIndex: Int?     // где сейчас ручка части, пока её тащат (номер точки поездки)
    private var appearance: MapAppearance = .standard   // вид карты, который загружен или грузится

    func update(scene: MapScene, camera: MapCameraTarget, panel: MapPanel) {
        self.scene = scene
        self.camera = camera
        self.panel = panel
        if scene.appearance != appearance { switchAppearance(to: scene.appearance) }
        // Сначала запись: пока она идёт, камеру не двигаем; кончилась — можно сразу подлететь к поездке.
        follow(recording: scene.recording != nil)
        // Подложка ещё грузится — нарисуем и подлетим, когда загрузится.
        guard let style else { return }
        draw(scene, in: style)
        move(to: camera)
    }

    /// Пока идёт запись — синяя точка «я здесь», и карта следует за ней (сдвинешь карту пальцем — перестанет).
    /// Синюю точку рисует сама MapLibre: она берёт место у iOS, только пока открыт экран.
    private func follow(recording: Bool) {
        guard recording != isFollowing, let mapView else { return }
        isFollowing = recording
        mapView.showsUserLocation = recording
        mapView.userTrackingMode = recording ? .follow : .none
    }

    /// Другой вид карты: готовим стиль (для Relief и Calm — файл с поправленной копией Liberty)
    /// и загружаем; когда загрузится, styleLoaded нарисует всё наше заново.
    private func switchAppearance(to wanted: MapAppearance) {
        appearance = wanted
        Task {
            let url = await MapStyleBuilder.url(for: wanted.rawValue)
            guard appearance == wanted, let mapView else { return }
            style = nil                     // до загрузки нового стиля ничего не рисуем
            mapView.styleURL = url
        }
    }

    fileprivate func styleLoaded(_ style: MLNStyle) {
        self.style = style
        BaseMapFixes.apply(to: style)
        MapLayers.add(to: style)
        (style.layer(withIdentifier: MapLayers.relief) as? MLNHillshadeStyleLayer)?.hillshadeExaggeration =
            NSExpression(forConstantValue: appearance.shadeStrength)
        drawnTracks = nil
        drawnSelection = nil
        drawnFocused = nil
        drawnLook = nil
        drawnAreas = nil
        drawnAreaStyle = nil
        drawnGap = nil
        drawnPart = nil
        drawnOptions = nil
        drawnRecording = nil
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
        // Кусок, который сейчас восстанавливают, у выбранной поездки не рисуем — вместо него путь-предложение.
        // Соседние куски записи тянем к концам пропуска: их можно передвинуть.
        let editing = scene.gap?.trackID == scene.selectedID ? scene.gap?.segment : nil
        var selectionKey = "\(selection)-\(editing ?? -1)"
        if editing != nil, let gap = scene.gap {
            selectionKey += "-\(gap.start.latitude),\(gap.start.longitude)-\(gap.end.latitude),\(gap.end.longitude)"
        }
        if tracksChanged || drawnSelection != selectionKey {
            drawnSelection = selectionKey
            var pieces = selected?.mapPieces.filter { $0.id != editing } ?? []
            if let editing, let gap = scene.gap {
                pieces = pieces.map { piece -> MapPiece in
                    if piece.id == editing - 1 { return piece.moving(piece.points.count - 1, to: gap.start) }
                    if piece.id == editing + 1 { return piece.moving(0, to: gap.end) }
                    return piece
                }
            }
            set(MapLayers.selected, MapShapes.lines(selected.map { [(track: $0.id, pieces: pieces)] } ?? []), in: style)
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

        let gap = scene.gap?.mapKey ?? ""
        if drawnGap != gap {
            drawnGap = gap
            set(MapLayers.gapRoute, MapShapes.gapRoute(scene.gap), in: style)
            set(MapLayers.gapPoints, MapShapes.gapPoints(scene.gap), in: style)
            // «Резинка» после перетаскивания висит, пока не пришёл новый путь.
            if scene.gap?.isRouting != true, dragTarget == nil {
                set(MapLayers.gapDrag, MapShapes.empty, in: style)
            }
        }

        let part = scene.part?.mapKey ?? ""
        if tracksChanged || drawnPart != part {
            drawnPart = part
            let points = partPoints(scene)
            set(MapLayers.part, MapShapes.partBand(points, from: scene.part?.from ?? 0, to: scene.part?.to ?? 0), in: style)
            set(MapLayers.partHandles, MapShapes.partHandles(points, from: scene.part?.from ?? 0, to: scene.part?.to ?? 0),
                in: style)
        }

        // Настройки карты: паромы и тени рельефа.
        let options = "\(scene.ferries)-\(scene.relief)"
        if drawnOptions != options {
            drawnOptions = options
            style.layer(withIdentifier: BaseMapFixes.ferries)?.isVisible = scene.ferries
            style.layer(withIdentifier: MapLayers.relief)?.isVisible = scene.relief
            style.layer(withIdentifier: MapStyleBuilder.colorReliefID)?.isVisible = scene.relief
        }

        // Идёт запись — остальные поездки серые, как при выбранной поездке: видно только записываемую.
        let grey = scene.selectedID != nil || scene.recording != nil
        let look = "\(scene.mode)-\(grey)"
        if drawnLook != look {
            drawnLook = look
            MapLayers.styleTracks(in: style, mode: scene.mode, hasSelection: grey)
        }

        let recordingCount = scene.recording?.count ?? -1
        if drawnRecording != recordingCount {
            let before = drawnRecording ?? -1
            drawnRecording = recordingCount
            set(MapLayers.recording, MapShapes.recording(scene.recording ?? []), in: style)
            // Первая точка записи (или запись продолжилась после перезапуска) — сразу к ней, крупно;
            // дальше карта следует за синей точкой сама.
            if before < 1, let last = scene.recording?.last, let mapView {
                mapView.setCenter(Self.coordinate(last), zoomLevel: max(mapView.zoomLevel, 15), animated: false)
                mapView.userTrackingMode = .follow
            }
        }

        let areas = "\(scene.mode)-\(scene.areasKey)"
        if drawnAreas != areas || drawnAreaStyle != scene.style {
            drawnAreas = areas
            drawnAreaStyle = scene.style
            let shapes = scene.mode != .places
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
    /// Пока правишь пропуск: нажатие на свою точку убирает её, на пустое место — добавляет точку.
    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let mapView else { return }
        let point = gesture.location(in: mapView)
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        if let gap = scene?.gap {
            if let index = viaIndex(near: point, in: gap) {
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                onGapGesture?(.remove(index))
            } else if endTarget(near: point, in: gap) != nil {
                // Концы пропуска не убираются — их только передвигают удержанием.
                return
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onTap?(MapTap(coordinate: coordinate, trackIDs: []))
            }
            return
        }
        let rect = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
        var layers: Set<String> = []
        for source in [MapLayers.tracks, MapLayers.selected] {
            for stroke in ["thick", "thin", "restored"] { layers.insert("\(source)-\(stroke)") }
        }
        var ids: [String] = []
        for feature in mapView.visibleFeatures(in: rect, styleLayerIdentifiers: layers) {
            if let id = feature.attribute(forKey: "track") as? String, !ids.contains(id) {
                ids.append(id)
            }
        }
        onTap?(MapTap(coordinate: coordinate, trackIDs: ids))
    }

    // MARK: Перетаскивание точек пропуска

    /// Удержали палец: схватили свою точку или путь. Пока тащишь — карта не двигается,
    /// от соседних точек к пальцу тянется «резинка». Отпустил — путь пересчитывается.
    @objc func handleHold(_ gesture: UILongPressGestureRecognizer) {
        guard let mapView else { return }
        let location = gesture.location(in: mapView)
        let coordinate = mapView.convert(location, toCoordinateFrom: mapView)
        let point = GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
        switch gesture.state {
        case .began:
            guard let target = gapTarget(at: location) ?? partTarget(at: location) else { return }
            dragTarget = target
            dragPartIndex = nil
            mapView.isScrollEnabled = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showDrag(at: location, point: point)
        case .changed:
            showDrag(at: location, point: point)
        case .ended:
            mapView.isScrollEnabled = true
            guard let target = dragTarget else { return }
            dragTarget = nil
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            switch target {
            case .move(let index): onGapGesture?(.move(index, point))
            case .insert(let index): onGapGesture?(.insert(index, point))
            case .start: onGapGesture?(.moveStart(point))
            case .end: onGapGesture?(.moveEnd(point))
            case .partFrom: if let index = dragPartIndex { onPartGesture?(.from(index)) }
            case .partTo: if let index = dragPartIndex { onPartGesture?(.to(index)) }
            }
            dragPartIndex = nil
        default:
            // Отменено (например, пришёл звонок) — всё как было.
            mapView.isScrollEnabled = true
            dragTarget = nil
            dragPartIndex = nil
            drawnGap = nil
            drawnPart = nil
            if let style {
                set(MapLayers.gapDrag, MapShapes.empty, in: style)
                if let scene { draw(scene, in: style) }
            }
        }
    }

    /// Что тащим — то и показываем.
    private func showDrag(at location: CGPoint, point: GeoPoint) {
        guard let target = dragTarget else { return }
        switch target {
        case .partFrom: showPartDrag(at: location, isFrom: true)
        case .partTo: showPartDrag(at: location, isFrom: false)
        default:
            if let gap = scene?.gap { showGapDrag(to: point, gap: gap) }
        }
    }

    /// Точка под пальцем — двигается, «резинка» — от соседних точек к пальцу.
    private func showGapDrag(to point: GeoPoint, gap: GapEdit) {
        guard let style, let target = dragTarget else { return }
        let stops = [gap.start] + gap.via + [gap.end]
        var moved = gap
        let band: [GeoPoint]
        switch target {
        case .move(let index):
            guard gap.via.indices.contains(index) else { return }
            moved.via[index] = point
            band = [stops[index], point, stops[index + 2]]       // соседи: до и после этой точки
        case .insert(let index):
            let at = min(max(index, 0), gap.via.count)
            moved.via.insert(point, at: at)
            band = [stops[at], point, stops[at + 1]]
        case .start:
            // От предыдущей точки записи — к пальцу — к следующей точке пути.
            moved.start = point
            band = [recordedNeighbour(of: gap, before: true), point, stops[1]].compactMap { $0 }
        case .end:
            moved.end = point
            band = [stops[stops.count - 2], point, recordedNeighbour(of: gap, before: false)].compactMap { $0 }
        case .partFrom, .partTo:
            return
        }
        set(MapLayers.gapPoints, MapShapes.gapPoints(moved), in: style)
        set(MapLayers.gapDrag, MapShapes.gapDrag(band, color: gap.kind.color.mapString()), in: style)
    }

    // MARK: Ручки части поездки

    /// Точки поездки, часть которой правят.
    private func partPoints(_ scene: MapScene?) -> [TrackPoint] {
        guard let part = scene?.part, let track = scene?.tracks.first(where: { $0.id == part.trackID }) else { return [] }
        return track.points
    }

    /// Ручка части рядом с местом на экране (ближе 30 точек), если есть.
    private func partTarget(at location: CGPoint) -> DragTarget? {
        guard let mapView, let part = scene?.part else { return nil }
        let points = partPoints(scene)
        guard points.indices.contains(part.from), points.indices.contains(part.to) else { return nil }
        var best: (target: DragTarget, distance: CGFloat)?
        for (target, index) in [(DragTarget.partFrom, part.from), (DragTarget.partTo, part.to)] {
            let coordinate = CLLocationCoordinate2D(latitude: points[index].latitude, longitude: points[index].longitude)
            let screen = mapView.convert(coordinate, toPointTo: mapView)
            let dx = screen.x - location.x, dy = screen.y - location.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance <= 30, distance < (best?.distance ?? .infinity) {
                best = (target, distance)
            }
        }
        return best?.target
    }

    /// Ручка едет вдоль поездки: встаёт на точку поездки, ближайшую к пальцу.
    /// Ищем рядом с прежним местом ручки (±1500 точек — это километры), чтобы не тормозить.
    private func showPartDrag(at location: CGPoint, isFrom: Bool) {
        guard let style, let mapView, let part = scene?.part else { return }
        let points = partPoints(scene)
        guard points.count >= 2 else { return }
        let lower = isFrom ? 0 : part.from + 1
        let upper = isFrom ? part.to - 1 : points.count - 1
        guard lower <= upper else { return }
        let current = min(max(dragPartIndex ?? (isFrom ? part.from : part.to), lower), upper)
        var best = current
        var bestDistance = CGFloat.infinity
        for index in max(lower, current - 1500)...min(upper, current + 1500) {
            let coordinate = CLLocationCoordinate2D(latitude: points[index].latitude, longitude: points[index].longitude)
            let screen = mapView.convert(coordinate, toPointTo: mapView)
            let dx = screen.x - location.x, dy = screen.y - location.y
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        dragPartIndex = best
        let from = isFrom ? best : part.from
        let to = isFrom ? part.to : best
        set(MapLayers.part, MapShapes.partBand(points, from: from, to: to), in: style)
        set(MapLayers.partHandles, MapShapes.partHandles(points, from: from, to: to), in: style)
    }

    /// Соседняя точка записи у конца пропуска: перед началом (before) или после конца.
    /// К ней тянется «резинка», когда передвигаешь конец пропуска.
    private func recordedNeighbour(of gap: GapEdit, before: Bool) -> GeoPoint? {
        guard let track = scene?.tracks.first(where: { $0.id == gap.trackID }),
              let piece = track.mapPieces.first(where: { $0.id == gap.segment + (before ? -1 : 1) }),
              piece.points.count >= 2 else { return nil }
        let point = before ? piece.points[piece.points.count - 2] : piece.points[1]
        return GeoPoint(latitude: point.latitude, longitude: point.longitude)
    }

    /// Конец пропуска рядом с местом на экране (ближе 26 точек), если есть.
    private func endTarget(near location: CGPoint, in gap: GapEdit) -> DragTarget? {
        guard let mapView else { return nil }
        var best: (target: DragTarget, distance: CGFloat)?
        for (target, point) in [(DragTarget.start, gap.start), (DragTarget.end, gap.end)] {
            let screen = mapView.convert(Self.coordinate(point), toPointTo: mapView)
            let dx = screen.x - location.x, dy = screen.y - location.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance <= 26, distance < (best?.distance ?? .infinity) {
                best = (target, distance)
            }
        }
        return best?.target
    }

    /// Что можно схватить в этом месте экрана: свою точку или конец пропуска (ближе 26 точек экрана)
    /// или путь (ближе 22).
    private func gapTarget(at location: CGPoint) -> DragTarget? {
        guard let mapView, let gap = scene?.gap else { return nil }
        if let index = viaIndex(near: location, in: gap) { return .move(index) }
        if let end = endTarget(near: location, in: gap) { return end }
        guard gap.route.count >= 2 else { return nil }
        let line = gap.route.map { mapView.convert(Self.coordinate($0), toPointTo: mapView) }
        guard let touched = Self.progress(of: location, along: line, within: 22) else { return nil }
        // Новая точка встаёт между теми твоими точками, между которыми схватил путь.
        let before = gap.via.filter { via in
            let screen = mapView.convert(Self.coordinate(via), toPointTo: mapView)
            return (Self.progress(of: screen, along: line, within: .infinity) ?? 0) < touched
        }
        return .insert(before.count)
    }

    /// Номер своей точки рядом с местом на экране (ближе 26 точек), если есть.
    private func viaIndex(near location: CGPoint, in gap: GapEdit) -> Int? {
        guard let mapView else { return nil }
        var best: (index: Int, distance: CGFloat)?
        for (index, via) in gap.via.enumerated() {
            let screen = mapView.convert(Self.coordinate(via), toPointTo: mapView)
            let dx = screen.x - location.x, dy = screen.y - location.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance <= 26, distance < (best?.distance ?? .infinity) {
                best = (index, distance)
            }
        }
        return best?.index
    }

    /// Где на линии ближайшее к точке место: номер отрезка плюс доля отрезка (2.5 — середина третьего).
    /// Дальше within точек экрана — nil.
    private static func progress(of point: CGPoint, along line: [CGPoint], within limit: CGFloat) -> Double? {
        var best: (distance: CGFloat, progress: Double)?
        for k in line.indices.dropLast() {
            let a = line[k], b = line[k + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let length2 = dx * dx + dy * dy
            var t: CGFloat = 0
            if length2 > 0 {
                t = max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length2))
            }
            let x = a.x + t * dx - point.x, y = a.y + t * dy - point.y
            let distance = (x * x + y * y).squareRoot()
            if distance < (best?.distance ?? .infinity) {
                best = (distance, Double(k) + Double(t))
            }
        }
        guard let best, best.distance <= limit else { return nil }
        return best.progress
    }

    private static func coordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    // MARK: Камера

    private func move(to target: MapCameraTarget) {
        guard !isFollowing, target.id != movedCameraID, let mapView, let scene else { return }
        movedCameraID = target.id
        let wanted: GeoBox?
        switch target.kind {
        case .everything: wanted = GeoBox.combined(scene.tracks.map(\.box))
        case .home: wanted = GeoBox.mainArea(scene.tracks.map(\.box))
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
        case .small: bottom = 130 + 24 + 60         // над опущенной панелью ещё кнопка Record
        case .gapEdit: bottom = 250 + 24
        case .medium, .large: bottom = height * 0.5 + 16
        }
        // На маленьком экране оставляем карте хотя бы 120 точек.
        bottom = min(bottom, max(24, height - top - 120))
        return UIEdgeInsets(top: top, left: 24, bottom: bottom, right: 24)
    }
}

extension MapCoordinator: UIGestureRecognizerDelegate {
    /// Удержание начинается, только если под пальцем точка или путь пропуска, который правишь.
    /// Иначе оно сразу отпадает, и карта ведёт себя как обычно.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UILongPressGestureRecognizer, let mapView else { return true }
        let location = gestureRecognizer.location(in: mapView)
        return gapTarget(at: location) != nil || partTarget(at: location) != nil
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
/// границы областей → контур выбранной области → выбранная поездка → кусок из хронологии →
/// путь-предложение для пропуска → идущая запись → (подписи подложки) → подписи областей → остановки →
/// точки пропуска.
/// Восстановленные пропуски — те же линии, но пунктиром (stroke = "restored").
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
    static let gapRoute = "v-gap-route"
    static let gapPoints = "v-gap-points"
    static let gapDrag = "v-gap-drag"
    static let part = "v-part"
    static let partHandles = "v-part-handles"
    static let recording = "v-recording"

    /// Пунктир восстановленного: штрих и промежуток — в толщинах линии.
    private static let restoredDash = NSExpression(forConstantValue: [2, 1.5])

    /// Высоты: открытый набор AWS Terrain Tiles (формат Terrarium), до 15-го приближения.
    private static let reliefTiles = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
    private static let reliefAttribution =
        "<a href=\"https://github.com/tilezen/joerd/blob/master/docs/attribution.md\">Terrain: Mapzen and its sources</a>"

    /// Цвет берётся из данных: у каждой линии и области он записан строкой.
    private static let colorFromData: NSExpression = {
        let json: [Any] = ["to-color", ["get", "color"]]
        return NSExpression(mglJSONObject: json)
    }()

    static func add(to style: MLNStyle) {
        addRelief(to: style)

        var sources: [String: MLNShapeSource] = [:]
        for id in [tracks, selected, focused, stops, stopFocus, areaFill, areaLine, areaFocus, areaLabels,
                   gapRoute, gapDrag, gapPoints, part, partHandles, recording] {
            if let old = style.source(withIdentifier: id) as? MLNShapeSource {
                sources[id] = old
            } else {
                let source = MLNShapeSource(identifier: id, shape: nil, options: nil)
                style.addSource(source)
                sources[id] = source
            }
        }

        // Линии — под подписями подложки (названия городов и улиц остаются читаемыми),
        // но над её дорогами, мостами и домами. В Liberty первые значки (стрелки одностороннего
        // движения) лежат ниже мостов и объёмных домов: если класть линии под них, дома
        // (полупрозрачные) рисуются поверх линий и линии там бледнеют.
        let baseLayers = style.layers
        let lastBase = baseLayers.lastIndex { layer in
            guard let vector = layer as? MLNVectorStyleLayer else { return false }
            return ["transportation", "building"].contains(vector.sourceLayerIdentifier ?? "")
        }
        let firstLabel = baseLayers[(lastBase.map { $0 + 1 } ?? 0)...].first { $0 is MLNSymbolStyleLayer }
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
            // Белая обводка под поездками — чтобы они читались на подложке, как в Komoot.
            let casing = line("\(tracks)-casing", source, strokes: ["thick", "restored"])
            casing.lineColor = NSExpression(forConstantValue: UIColor.white)
            casing.lineWidth = byZoom([5: 3, 10: 4.5, 14: 7, 17: 10])
            insert(casing)
            insert(line("\(tracks)-thick", source, strokes: ["thick"]))
            insert(line("\(tracks)-thin", source, strokes: ["thin"]))
            let restored = line("\(tracks)-restored", source, strokes: ["restored"])
            restored.lineDashPattern = restoredDash
            insert(restored)
        }
        if let source = sources[areaLine] {
            let layer = line(areaLine, source, strokes: nil)
            layer.lineWidth = NSExpression(forConstantValue: 1.5)
            insert(layer)
        }
        if let source = sources[areaFocus] {
            let layer = line(areaFocus, source, strokes: nil)
            layer.lineColor = NSExpression(forConstantValue: UIColor.systemRed)
            layer.lineWidth = NSExpression(forConstantValue: 3)
            insert(layer)
        }
        if let source = sources[part] {
            // Выбранная часть поездки: широкая полупрозрачная оранжевая полоса под линией поездки.
            let band = line(part, source, strokes: nil)
            band.lineColor = NSExpression(forConstantValue: UIColor.systemOrange)
            band.lineOpacity = NSExpression(forConstantValue: 0.45)
            band.lineCap = NSExpression(forConstantValue: "round")
            band.lineWidth = byZoom([5: 10, 14: 16, 17: 22])
            insert(band)
        }
        if let source = sources[selected] {
            let casing = line("\(selected)-casing", source, strokes: ["thick", "restored"])
            casing.lineColor = NSExpression(forConstantValue: UIColor.white)
            casing.lineWidth = byZoom([5: 5, 10: 6.5, 14: 9, 17: 13])
            insert(casing)
            let thick = line("\(selected)-thick", source, strokes: ["thick"])
            thick.lineWidth = byZoom([5: 3, 10: 4, 14: 6, 17: 9])
            insert(thick)
            let thin = line("\(selected)-thin", source, strokes: ["thin"])
            thin.lineWidth = byZoom([5: 1.5, 14: 2.5, 17: 3.5])
            insert(thin)
            let restored = line("\(selected)-restored", source, strokes: ["restored"])
            restored.lineWidth = byZoom([5: 3, 10: 4, 14: 6, 17: 9])
            restored.lineDashPattern = restoredDash
            insert(restored)
        }
        if let source = sources[focused] {
            // Белая подложка, чтобы выбранный кусок выделялся.
            let under = line("\(focused)-under", source, strokes: nil)
            under.lineColor = NSExpression(forConstantValue: UIColor.white)
            under.lineWidth = byZoom([5: 7, 14: 11, 17: 15])
            under.lineCap = NSExpression(forConstantValue: "round")
            insert(under)
            let thick = line("\(focused)-thick", source, strokes: ["thick"])
            thick.lineWidth = byZoom([5: 4, 14: 7, 17: 10])
            insert(thick)
            let thin = line("\(focused)-thin", source, strokes: ["thin"])
            thin.lineWidth = byZoom([5: 1.5, 14: 2.8, 17: 4])
            insert(thin)
            let restored = line("\(focused)-restored", source, strokes: ["restored"])
            restored.lineWidth = byZoom([5: 4, 14: 7, 17: 10])
            restored.lineDashPattern = restoredDash
            insert(restored)
        }
        if let source = sources[gapRoute] {
            // Путь-предложение: пунктир цвета поездки на белой подложке, поверх всего остального.
            let casing = line("\(gapRoute)-casing", source, strokes: nil)
            casing.lineColor = NSExpression(forConstantValue: UIColor.white)
            casing.lineWidth = byZoom([5: 7, 14: 11, 17: 15])
            casing.lineCap = NSExpression(forConstantValue: "round")
            insert(casing)
            let route = line(gapRoute, source, strokes: nil)
            route.lineCap = NSExpression(forConstantValue: "butt")
            route.lineWidth = byZoom([5: 4, 14: 6, 17: 9])
            route.lineDashPattern = restoredDash
            insert(route)
        }
        if let source = sources[gapDrag] {
            // «Резинка», пока тащишь точку: тонкая прямая от соседних точек к пальцу.
            let band = line(gapDrag, source, strokes: nil)
            band.lineCap = NSExpression(forConstantValue: "round")
            band.lineWidth = byZoom([5: 2, 14: 3, 17: 4])
            band.lineOpacity = NSExpression(forConstantValue: 0.8)
            insert(band)
        }
        if let source = sources[recording] {
            // Идущая запись: красная линия на белой подложке, поверх поездок.
            let casing = line("\(recording)-casing", source, strokes: nil)
            casing.lineColor = NSExpression(forConstantValue: UIColor.white)
            casing.lineWidth = byZoom([5: 6, 14: 10, 17: 14])
            insert(casing)
            let route = line(recording, source, strokes: nil)
            route.lineColor = NSExpression(forConstantValue: UIColor.systemRed)
            route.lineWidth = byZoom([5: 3.5, 14: 6, 17: 9])
            insert(route)
        }

        if let source = sources[areaLabels] {
            let layer = MLNSymbolStyleLayer(identifier: areaLabels, source: source)
            layer.text = NSExpression(forKeyPath: "name")
            layer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            layer.textFontSize = NSExpression(forConstantValue: 12)
            layer.textColor = NSExpression(forConstantValue: UIColor(white: 0.15, alpha: 1))
            layer.textHaloColor = NSExpression(forConstantValue: UIColor.white)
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
        if let source = sources[partHandles] {
            // Ручки части: белые кружки с оранжевой обводкой — их тащат вдоль поездки.
            let layer = MLNCircleStyleLayer(identifier: partHandles, source: source)
            layer.circleRadius = NSExpression(forConstantValue: 9)
            layer.circleColor = NSExpression(forConstantValue: UIColor.white)
            layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.systemOrange)
            layer.circleStrokeWidth = NSExpression(forConstantValue: 4)
            addOnTop(layer)
        }
        if let source = sources[gapPoints] {
            // Концы пропуска — цветом поездки, твои точки — белые.
            let layer = MLNCircleStyleLayer(identifier: gapPoints, source: source)
            layer.circleRadius = NSExpression(forKeyPath: "radius")
            layer.circleColor = colorFromData
            layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.black.withAlphaComponent(0.7))
            layer.circleStrokeWidth = NSExpression(forConstantValue: 2)
            addOnTop(layer)
        }
    }

    /// Тени склонов. Лёгкие, чтобы не спорили с треками: видно, где начинаются холмы.
    /// Кладём над водой и лесами подложки, но под реками, домами и дорогами.
    private static func addRelief(to style: MLNStyle) {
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
        layer.hillshadeShadowColor = NSExpression(forConstantValue: [UIColor(white: 0.2, alpha: 0.35)])
        layer.hillshadeHighlightColor = NSExpression(forConstantValue: [UIColor(white: 1, alpha: 0.25)])
        layer.hillshadeAccentColor = NSExpression(forConstantValue: UIColor(white: 0.3, alpha: 0.15))
        // Под реками, дорогами и домами подложки, но над лесами и полями.
        let anchor = style.layers.first { layer in
            guard let vector = layer as? MLNVectorStyleLayer else { return false }
            return ["waterway", "transportation", "building"].contains(vector.sourceLayerIdentifier ?? "")
        }
        if let anchor {
            style.insertLayer(layer, below: anchor)
        } else if let firstLabel = style.layers.first(where: { $0 is MLNSymbolStyleLayer }) {
            style.insertLayer(layer, below: firstLabel)
        } else {
            style.addLayer(layer)
        }
    }

    /// Линия со скруглёнными углами. strokes — какие куски рисует слой: "thick" — обычные,
    /// "thin" — тонкие (метро, без GPS), "restored" — восстановленные пропуски; nil — все.
    /// У тонких и пунктирных концы плоские: круглые концы слили бы штрихи пунктира.
    private static func line(_ id: String, _ source: MLNSource, strokes: [String]?) -> MLNLineStyleLayer {
        let layer = MLNLineStyleLayer(identifier: id, source: source)
        layer.lineJoin = NSExpression(forConstantValue: "round")
        let roundCap = strokes?.contains("thick") ?? true
        layer.lineCap = NSExpression(forConstantValue: roundCap ? "round" : "butt")
        layer.lineColor = colorFromData
        if let strokes {
            layer.predicate = strokes.count == 1
                ? NSPredicate(format: "stroke == %@", strokes[0])
                : NSPredicate(format: "stroke IN %@", strokes)
        }
        return layer
    }

    /// Толщина линии, плавно растущая с приближением карты: [уровень приближения: толщина].
    static func byZoom(_ stops: [Double: Double]) -> NSExpression {
        var json: [Any] = ["interpolate", ["linear"], ["zoom"]]
        for zoom in stops.keys.sorted() {
            json.append(zoom)
            json.append(stops[zoom] ?? 1)
        }
        return NSExpression(mglJSONObject: json)
    }

    /// Все поездки: в Activities и Calendar — цветные (или серые, если выбрана одна),
    /// в Places — серый фон под областями.
    static func styleTracks(in style: MLNStyle, mode: MapMode, hasSelection: Bool) {
        guard let thick = style.layer(withIdentifier: "\(tracks)-thick") as? MLNLineStyleLayer,
              let thin = style.layer(withIdentifier: "\(tracks)-thin") as? MLNLineStyleLayer else { return }
        let restored = style.layer(withIdentifier: "\(tracks)-restored") as? MLNLineStyleLayer
        let casing = style.layer(withIdentifier: "\(tracks)-casing")
        // Обводка — только когда все поездки цветные (в Activities, ничего не выбрано).
        let colorful = mode != .places && !hasSelection
        casing?.isVisible = colorful
        let color: NSExpression
        if mode == .places {
            color = NSExpression(forConstantValue: UIColor.systemGray.withAlphaComponent(0.5))
        } else if hasSelection {
            color = NSExpression(forConstantValue: UIColor.systemGray.withAlphaComponent(0.45))
        } else {
            color = colorFromData
        }
        thick.lineColor = color
        thin.lineColor = color
        restored?.lineColor = color
        // Толщина растёт с приближением: издалека тонко, вблизи хорошо видно.
        if colorful {
            thick.lineWidth = byZoom([5: 1.5, 10: 2.5, 14: 4.5, 17: 7])
            thin.lineWidth = byZoom([5: 1, 14: 1.8, 17: 2.6])
        } else {
            thick.lineWidth = byZoom([5: 1, 14: 2.5, 17: 4])
            thin.lineWidth = byZoom([5: 1, 14: 1.5, 17: 2])
        }
        // Восстановленные — той же толщины, что обычные, только пунктиром.
        restored?.lineWidth = thick.lineWidth
    }
}

// MARK: - Поправки к подложкам

/// Поправки к стилю Liberty: сразу после загрузки подложки, до наших слоёв.
enum BaseMapFixes {
    static let ferries = "v-ferries"

    static func apply(to style: MLNStyle) {
        buildingsUnderRoads(in: style)
        addFerries(to: style)
    }

    private static func sourceLayer(_ layer: MLNStyleLayer) -> String {
        (layer as? MLNVectorStyleLayer)?.sourceLayerIdentifier ?? ""
    }

    private static func firstRoad(in style: MLNStyle) -> MLNStyleLayer? {
        style.layers.first { sourceLayer($0) == "transportation" }
    }

    /// В Liberty на приближениях 13–14 дома нарисованы поверх дорог. А дома в плотном центре
    /// на этих приближениях приходят слитыми в сплошные пятна — и пятно закрывает улицы.
    /// Переносим плоские слои домов под первый слой дорог, как в остальных стилях.
    private static func buildingsUnderRoads(in style: MLNStyle) {
        let layers = style.layers
        guard let roadIndex = layers.firstIndex(where: { sourceLayer($0) == "transportation" }) else { return }
        let road = layers[roadIndex]
        for layer in layers[roadIndex...] where layer is MLNFillStyleLayer && sourceLayer(layer) == "building" {
            style.removeLayer(layer)
            style.insertLayer(layer, below: road)
        }
    }

    /// Паромы голубым пунктиром, как в стиле Bright (в Liberty их нет).
    /// На карте всей страны их не видно — иначе море превращается в паутину из прямых линий;
    /// проявляются плавно, когда приближаешь до уровня региона.
    /// Одна простая линия из тех же уже скачанных данных — телефону это ничего не стоит.
    private static func addFerries(to style: MLNStyle) {
        guard style.layer(withIdentifier: ferries) == nil,
              let source = style.source(withIdentifier: "openmaptiles"),
              !style.layers.contains(where: { $0.identifier.localizedCaseInsensitiveContains("ferry") })
        else { return }
        let layer = MLNLineStyleLayer(identifier: ferries, source: source)
        layer.sourceLayerIdentifier = "transportation"
        layer.predicate = NSPredicate(format: "%K == %@", "class", "ferry")
        layer.minimumZoomLevel = 6
        layer.lineColor = NSExpression(forConstantValue:
            UIColor(red: 108 / 255, green: 159 / 255, blue: 182 / 255, alpha: 1))
        layer.lineOpacity = MapLayers.byZoom([6: 0, 8: 0.8, 11: 1])
        layer.lineWidth = MapLayers.byZoom([6: 0.8, 10: 1.1, 14: 1.6])
        layer.lineDashPattern = NSExpression(forConstantValue: [2, 2])
        layer.lineJoin = NSExpression(forConstantValue: "round")
        // Над водой, под дорогами.
        if let road = firstRoad(in: style) {
            style.insertLayer(layer, below: road)
        } else {
            style.addLayer(layer)
        }
    }
}

// MARK: - Данные для слоёв

enum MapShapes {
    static var empty: MLNShape { MLNShapeCollectionFeature(shapes: []) }

    /// Куски поездок: у каждого цвет, «толщина» (обычный или тонкий) и номер поездки —
    /// по нему нажатие на карту узнаёт, что за поездка под пальцем.
    static func lines(_ tracks: [(track: String, pieces: [MapPiece])]) -> MLNShape {
        var features: [MLNShape] = []
        for item in tracks {
            for piece in item.pieces {
                let coordinates = piece.coordinates
                guard coordinates.count >= 2 else { continue }
                let feature = MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
                let stroke = piece.restored ? "restored" : (piece.kind.isThinOnMap ? "thin" : "thick")
                feature.attributes = [
                    "color": piece.kind.color.mapString(),
                    "stroke": stroke,
                    "track": item.track,
                ]
                features.append(feature)
            }
        }
        return MLNShapeCollectionFeature(shapes: features)
    }

    /// Путь-предложение для пропуска, который сейчас восстанавливают.
    static func gapRoute(_ gap: GapEdit?) -> MLNShape {
        guard let gap, gap.route.count >= 2 else { return empty }
        let coordinates = gap.route.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let feature = MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
        feature.attributes = ["color": gap.kind.color.mapString()]
        return MLNShapeCollectionFeature(shapes: [feature])
    }

    /// Выбранная часть поездки — от точки from до точки to (упрощённая, чтобы рисовалась быстро при перетаскивании).
    static func partBand(_ points: [TrackPoint], from: Int, to: Int) -> MLNShape {
        guard points.indices.contains(from), points.indices.contains(to), from < to else { return empty }
        let simple = LineSimplifier.simplify(Array(points[from...to]), tolerance: 3)
        let coordinates = simple.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        return MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
    }

    /// Ручки части: в её начале и конце.
    static func partHandles(_ points: [TrackPoint], from: Int, to: Int) -> MLNShape {
        guard points.indices.contains(from), points.indices.contains(to), from < to else { return empty }
        let features: [MLNShape] = [points[from], points[to]].map { point -> MLNShape in
            let feature = MLNPointFeature()
            feature.coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
            return feature
        }
        return MLNShapeCollectionFeature(shapes: features)
    }

    /// Идущая запись.
    static func recording(_ points: [GeoPoint]) -> MLNShape {
        guard points.count >= 2 else { return empty }
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        return MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
    }

    /// «Резинка» при перетаскивании точки.
    static func gapDrag(_ points: [GeoPoint], color: String) -> MLNShape {
        guard points.count >= 2 else { return empty }
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let feature = MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
        feature.attributes = ["color": color]
        return MLNShapeCollectionFeature(shapes: [feature])
    }

    /// Концы пропуска и твои промежуточные точки.
    static func gapPoints(_ gap: GapEdit?) -> MLNShape {
        guard let gap else { return empty }
        let ends = [gap.start, gap.end].map { (point: $0, color: gap.kind.color.mapString(), radius: 7.0) }
        let via = gap.via.map { (point: $0, color: Color.white.mapString(), radius: 7.0) }
        let features: [MLNShape] = (ends + via).map { item -> MLNShape in
            let feature = MLNPointFeature()
            feature.coordinate = CLLocationCoordinate2D(latitude: item.point.latitude, longitude: item.point.longitude)
            feature.attributes = ["color": item.color, "radius": item.radius]
            return feature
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
