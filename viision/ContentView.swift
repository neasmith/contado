//
//  ContentView.swift
//  viision
//
//  Главный экран: карта на весь экран, переключатель режимов сверху и панель снизу.
//

import SwiftUI
import CoreLocation

struct ContentView: View {
    @State private var store = TrackStore()
    @State private var areas = AreaStore()
    @State private var mode: MapMode = .activities
    @State private var camera: MapCameraTarget = .everything    // куда смотрит карта
    @State private var selectedID: String?                       // выбранная поездка или nil
    @State private var focusedSegment: Int?                      // кусок, выбранный в хронологии
    @State private var ridesHere: [String]?                      // поездки под нажатием на карту
    @State private var panelHeight: PresentationDetent = .medium

    private let panelSmall: PresentationDetent = .height(110)

    var body: some View {
        mapLayer
            .safeAreaInset(edge: .top) { modePicker }
            .sheet(isPresented: .constant(true)) { panel }
            .task { await store.load() }
            // Сменили режим: снимаем выбор поездки и ставим камеру под новый режим.
            .onChange(of: mode) {
                selectedID = nil
                focusedSegment = nil
                ridesHere = nil
                resetCamera()
            }
            // Выбрали другую область — камера летит туда.
            .onChange(of: areas.placeFocusID) {
                if mode == .places { resetCamera() }
            }
            // Области собраны заново (появились или поменялись границы) — камера летит к ним.
            .onChange(of: areas.regionsVersion) {
                if mode != .activities { resetCamera() }
            }
            // Ленивая подготовка: контуры только для того, что сейчас на карте.
            .onChange(of: shownAreasKey, initial: true) {
                if mode != .activities { areas.ensureOutlines(for: shownAreas) }
            }
            // Загрузка или импорт закончились — показываем всё и сразу, в фоне готовим Places,
            // чтобы к моменту, когда его откроют, всё было посчитано.
            .onChange(of: store.isBusy) {
                if !store.isBusy {
                    resetCamera()
                    areas.start(tracks: store.tracks)
                }
            }
            // Поездку удалили: снимаем выбор, если удалили выбранную, и показываем всё.
            .onChange(of: store.tracks.count) {
                if let id = selectedID, !store.tracks.contains(where: { $0.id == id }) {
                    selectedID = nil
                    focusedSegment = nil
                }
                if !store.isBusy {
                    resetCamera()
                    areas.start(tracks: store.tracks)
                }
            }
    }

    // MARK: - Части экрана

    /// Карта — отдельный кусок экрана. Она обновляется, только когда меняется то,
    /// что на ней нарисовано, или камера, а не при каждом движении панели.
    private var mapLayer: some View {
        let children = mapChildren    // считаем один раз: у Италии это могут быть тысячи коммун
        return MapLayer(scene: MapScene(tracks: store.tracks,
                                        tracksKey: tracksKey,
                                        selectedID: selectedID,
                                        focusedSegment: focusedSegment,
                                        mode: mode,
                                        focus: mapFocus,
                                        areaChildren: children,
                                        outlines: areas.outlines,
                                        style: areaStyle(children),
                                        areasKey: areasKey(children)),
                        camera: camera,
                        panel: mapPanel,
                        onTap: handleTap)
            .equatable()
    }

    private var mapPanel: MapPanel {
        if panelHeight == panelSmall { return .small }
        return panelHeight == .large ? .large : .medium
    }

    private var modePicker: some View {
        Picker("Mode", selection: $mode) {
            ForEach(MapMode.allCases) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 320)
        .padding(.top, 8)
    }

    private var panel: some View {
        Group {
            switch mode {
            case .activities:
                ActivitiesPanel(selectedID: selectedID, focusedSegment: focusedSegment, ridesHere: ridesHere,
                                onSelect: select, onBack: deselect, onFocus: focus,
                                onCloseRidesHere: { ridesHere = nil })
            case .places:
                PlacesPanel()
            }
        }
        .environment(store)
        .environment(areas)
        .presentationDetents([panelSmall, .medium, .large], selection: $panelHeight)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }

    /// Выбранная область на карте: в Places — открытая область.
    private var mapFocus: Region? {
        mode == .places ? areas.placeFocus : nil
    }

    /// Части на карте: в Places — части открытой области по выбранной группировке.
    private var mapChildren: [Region] {
        guard mode == .places, let focus = areas.placeFocus else { return [] }
        return areas.placeMapParts(of: focus)
    }

    /// Области на карте сейчас: выбранная и её части.
    private var shownAreas: [Region] {
        mapChildren + [mapFocus].compactMap { $0 }
    }

    /// Короткий признак того, что на карте другие области (или их границы поменялись).
    private var shownAreasKey: String {
        let children = mapChildren
        return "\(mode)-\(mapFocus?.id ?? 0)-\(children.count)-\(children.first?.id ?? 0)-\(children.last?.id ?? 0)"
            + "-\(areas.regionsVersion)-\(areas.outlines.count)"
    }

    /// Places: посещённые части — цветом.
    private func areaStyle(_ children: [Region]) -> AreaMapStyle {
        .visited(mode == .places ? areas.visitedIDs(among: children) : [])
    }

    /// Короткий «отпечаток» областей: изменился — значит, карту надо перерисовать.
    private func areasKey(_ children: [Region]) -> String {
        let focusID = mapFocus?.id ?? 0
        let first = children.first?.id ?? 0
        let last = children.last?.id ?? 0
        return "\(focusID)-\(children.count)-\(first)-\(last)-\(areas.outlines.count)-\(areas.visits.count)"
    }

    private var selectedTrack: Track? {
        store.tracks.first { $0.id == selectedID }
    }

    /// Короткий «отпечаток» списка поездок: изменился — значит, карту надо перерисовать.
    private var tracksKey: String {
        "\(store.tracks.count)-\(store.tracks.first?.id ?? "")-\(store.tracks.last?.id ?? "")"
    }

    /// В Activities — все поездки разом, в Places — открытая область.
    private func resetCamera() {
        switch mode {
        case .activities:
            camera = .everything
        case .places:
            if let area = areas.placeFocus, let target = areas.shaped(area) { show(target.box) }
        }
    }

    /// Нажали на поездку в списке.
    private func select(_ track: Track) {
        selectedID = track.id
        focusedSegment = nil
        panelHeight = panelSmall                                 // опускаем панель, чтобы не закрывала трек
        camera = .box(track.box)
    }

    /// Нажали на карту. Activities — поездка под пальцем (одна — сразу открываем,
    /// несколько — список «Rides here»). Places — часть области под пальцем.
    private func handleTap(_ tap: MapTap) {
        let latitude = tap.coordinate.latitude
        let longitude = tap.coordinate.longitude
        switch mode {
        case .activities:
            let found = store.tracks.filter { tap.trackIDs.contains($0.id) }
            if found.count == 1, let track = found.first {
                ridesHere = nil
                select(track)
            } else if found.count > 1 {
                selectedID = nil
                focusedSegment = nil
                ridesHere = found.map(\.id)
                if panelHeight == panelSmall { panelHeight = .medium }   // чтобы список было видно
            }
        case .places:
            guard let focus = areas.placeFocus else { return }
            let parts = areas.placeMapParts(of: focus)
            if let part = areas.area(at: latitude, longitude, among: parts) {
                areas.setPlaceFocus(part)
            }
        }
    }

    /// «Назад» из подробностей.
    private func deselect() {
        selectedID = nil
        focusedSegment = nil
        camera = .everything
    }

    /// Нажали на кусок в хронологии. Повторное нажатие — обратно ко всей поездке.
    private func focus(_ index: Int) {
        guard let track = selectedTrack else { return }
        if focusedSegment == index {
            focusedSegment = nil
            camera = .box(track.box)
            return
        }
        focusedSegment = index
        if panelHeight == .large { panelHeight = .medium }      // чтобы карта была видна
        camera = .box(track.box(of: track.analysis.segments[index]))
    }

    /// Подлёт к рамке области. Место под панель карта оставит сама.
    private func show(_ box: GeoBox?) {
        guard let box else { return }
        camera = .box(box)
    }
}

/// Карта. Equatable: SwiftUI сравнивает новую и старую версию через ==
/// и не трогает карту, если нарисованное и камера не изменились (например, просто сдвинули панель).
private struct MapLayer: View, Equatable {
    let scene: MapScene
    let camera: MapCameraTarget
    let panel: MapPanel
    let onTap: (MapTap) -> Void

    /// Сравниваем только короткие признаки, а не тысячи точек.
    static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.scene.looksSame(as: b.scene) && a.camera.id == b.camera.id
    }

    var body: some View {
        MapLibreView(scene: scene, camera: camera, panel: panel, onTap: onTap)
            .ignoresSafeArea()
    }
}

/// Режимы карты: все поездки и места, где был.
enum MapMode: CaseIterable, Identifiable {
    case activities, places

    var id: Self { self }

    var title: String {
        switch self {
        case .activities: return "Activities"
        case .places: return "Places"
        }
    }
}

#Preview {
    ContentView()
}
