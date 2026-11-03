//
//  ContentView.swift
//  viision
//
//  Главный экран: карта на весь экран, переключатель режимов сверху и панель снизу.
//

import SwiftUI

struct ContentView: View {
    @State private var store = TrackStore()
    @State private var areas = AreaStore()
    @State private var mode: MapMode = .activities
    @State private var camera: MapCameraTarget = .everything    // куда смотрит карта
    @State private var selectedID: String?                       // выбранная поездка или nil
    @State private var focusedSegment: Int?                      // кусок, выбранный в хронологии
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
                resetCamera()
            }
            // Выбрали другую область или город — камера летит туда.
            .onChange(of: areas.placeFocusID) {
                if mode == .places { resetCamera() }
            }
            .onChange(of: areas.cityFocusID) {
                if mode == .cities { resetCamera() }
                areas.loadStreets(for: areas.cityFocus)
            }
            .onChange(of: areas.cities) {
                if mode == .cities { resetCamera() }
            }
            // Загрузились границы — у областей появились контуры.
            .onChange(of: areas.outlines.count) {
                if mode != .activities { resetCamera() }
            }
            // Загрузка или импорт закончились — показываем всё.
            .onChange(of: store.isBusy) {
                if !store.isBusy { resetCamera() }
            }
            // Поездку удалили: снимаем выбор, если удалили выбранную, и показываем всё.
            .onChange(of: store.tracks.count) {
                if let id = selectedID, !store.tracks.contains(where: { $0.id == id }) {
                    selectedID = nil
                    focusedSegment = nil
                }
                if !store.isBusy { resetCamera() }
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
                                        areasKey: areasKey(children),
                                        streets: mapStreets),
                        camera: camera,
                        panel: mapPanel)
            .equatable()
    }

    /// Улицы на карте: только в Cities, когда открыт город или его квартал.
    private var mapStreets: CityStreets? {
        guard mode == .cities, let focus = areas.cityFocus,
              let streets = areas.cityStreets, streets.cityID == areas.cityOf(focus)?.id else { return nil }
        return streets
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
                ActivitiesPanel(selectedID: selectedID, focusedSegment: focusedSegment,
                                onSelect: select, onBack: deselect, onFocus: focus)
            case .places:
                PlacesPanel()
            case .cities:
                CitiesPanel()
            }
        }
        .environment(store)
        .environment(areas)
        .presentationDetents([panelSmall, .medium, .large], selection: $panelHeight)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }

    /// Выбранная область на карте: в Places — открытая область, в Cities — открытый город.
    private var mapFocus: Region? {
        switch mode {
        case .activities: return nil
        case .places: return areas.placeFocus
        case .cities: return areas.cityFocus
        }
    }

    /// Части на карте: в Places — части открытой области по выбранной группировке,
    /// в Cities — кварталы города или, если город не открыт, все мои города.
    private var mapChildren: [Region] {
        switch mode {
        case .activities:
            return []
        case .places:
            guard let focus = areas.placeFocus else { return [] }
            return areas.placeMapParts(of: focus)
        case .cities:
            guard let focus = areas.cityFocus else { return areas.cityRegions }
            let city = areas.cityOf(focus) ?? focus
            return areas.children(of: city).filter { $0.level == 10 }
        }
    }

    /// Places: посещённые части — цветом. Cities: список городов — одним цветом,
    /// кварталы открытого города — каждый своим.
    private func areaStyle(_ children: [Region]) -> AreaMapStyle {
        switch mode {
        case .activities: return .palette
        case .places: return .visited(areas.visitedIDs(among: children))
        case .cities: return areas.cityFocus == nil ? .visited(Set(areas.cities)) : .palette
        }
    }

    /// Короткий «отпечаток» областей: изменился — значит, карту надо перерисовать.
    private func areasKey(_ children: [Region]) -> String {
        let focusID = mapFocus?.id ?? 0
        let first = children.first?.id ?? 0
        let last = children.last?.id ?? 0
        return "\(focusID)-\(children.count)-\(first)-\(last)-\(areas.outlines.count)-\(areas.visits.count)-\(areas.cities.count)"
    }

    private var selectedTrack: Track? {
        store.tracks.first { $0.id == selectedID }
    }

    /// Короткий «отпечаток» списка поездок: изменился — значит, карту надо перерисовать.
    private var tracksKey: String {
        "\(store.tracks.count)-\(store.tracks.first?.id ?? "")-\(store.tracks.last?.id ?? "")"
    }

    /// В Activities — все поездки разом, в Places — открытая область,
    /// в Cities — открытый город или все мои города.
    private func resetCamera() {
        switch mode {
        case .activities:
            camera = .everything
        case .places:
            if let area = areas.placeFocus, let target = areas.shaped(area) { show(target.box) }
        case .cities:
            if let area = areas.cityFocus, let target = areas.shaped(area) {
                show(target.box)
            } else {
                show(areas.cityRegions.box)
            }
        }
    }

    /// Нажали на поездку в списке.
    private func select(_ track: Track) {
        selectedID = track.id
        focusedSegment = nil
        panelHeight = panelSmall                                 // опускаем панель, чтобы не закрывала трек
        camera = .box(track.box)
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

    /// Подлёт к рамке: области, городу, всем моим городам. Место под панель карта оставит сама.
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

    /// Сравниваем только короткие признаки, а не тысячи точек.
    static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.scene.looksSame(as: b.scene) && a.camera.id == b.camera.id
    }

    var body: some View {
        MapLibreView(scene: scene, camera: camera, panel: panel)
            .ignoresSafeArea()
    }
}

/// Режимы карты. Heatmap добавим позже.
enum MapMode: CaseIterable, Identifiable {
    case activities, places, cities

    var id: Self { self }

    var title: String {
        switch self {
        case .activities: return "Activities"
        case .places: return "Places"
        case .cities: return "Cities"
        }
    }
}

#Preview {
    ContentView()
}
