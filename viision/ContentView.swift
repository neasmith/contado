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
    @State private var gapEdit: GapEdit?                         // пропуск, который сейчас восстанавливают
    @State private var gapRouting: Task<Void, Never>?            // текущий запрос пути для пропуска
    @State private var panelBeforeGap: PresentationDetent = .medium
    @State private var gapQueue: [Int] = []                      // «все пропуски подряд»: какие ещё впереди
    @State private var gapQueueTotal = 0                         // сколько всего в этом проходе (0 — не идём подряд)
    @State private var gapsOnly = false                          // в списке — только поездки с пропусками

    private let panelSmall: PresentationDetent = .height(110)
    private let panelGap: PresentationDetent = .height(250)

    var body: some View {
        mapLayer
            .safeAreaInset(edge: .top) { modePicker }
            .sheet(isPresented: .constant(true)) { panel }
            .task { await store.load() }
            // Сменили режим: снимаем выбор поездки и ставим камеру под новый режим.
            .onChange(of: mode) {
                if gapEdit != nil { finishGapEdit() }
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
            // Восстановили или убрали пропуск — Places пересчитывает эту поездку.
            .onChange(of: store.restoredVersion) {
                if !store.isBusy { areas.start(tracks: store.tracks) }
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
                                        areasKey: areasKey(children),
                                        gap: gapEdit),
                        camera: camera,
                        panel: mapPanel,
                        onTap: handleTap,
                        onGapGesture: handleGapGesture)
            .equatable()
    }

    /// Пока восстанавливаешь пропуск — одна низкая высота: карта нужна, чтобы ставить точки.
    private var panelDetents: Set<PresentationDetent> {
        gapEdit == nil ? [panelSmall, .medium, .large] : [panelGap]
    }

    private var mapPanel: MapPanel {
        if panelHeight == panelSmall { return .small }
        if panelHeight == panelGap { return .gapEdit }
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
                if let gapEdit {
                    GapEditCard(edit: gapEdit, progress: gapProgress, onSave: saveGap,
                                onSkip: skipGap,
                                onCancel: finishGapEdit, onUndo: undoGapPoint)
                } else {
                    ActivitiesPanel(selectedID: selectedID, focusedSegment: focusedSegment, ridesHere: ridesHere,
                                    gapsOnly: $gapsOnly, onSelect: select, onBack: deselect, onFocus: focus,
                                    onRestoreGap: restoreOneGap, onRestoreAllGaps: restoreAllGaps,
                                    onCloseRidesHere: { ridesHere = nil })
                }
            case .places:
                PlacesPanel()
            }
        }
        .environment(store)
        .environment(areas)
        // Карта под панелью нажимается, пока панель не выше половины экрана (а при правке пропуска — всегда).
        .presentationDetents(panelDetents, selection: $panelHeight)
        .presentationBackgroundInteraction(gapEdit == nil ? .enabled(upThrough: .medium) : .enabled)
        .presentationDragIndicator(gapEdit == nil ? .visible : .hidden)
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
    /// restoredVersion — восстановили или убрали пропуск.
    private var tracksKey: String {
        "\(store.tracks.count)-\(store.tracks.first?.id ?? "")-\(store.tracks.last?.id ?? "")-\(store.restoredVersion)"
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
            // Восстанавливаешь пропуск — нажатие ставит точку, через которую ты проехал.
            if gapEdit != nil {
                addGapPoint(GeoPoint(latitude: latitude, longitude: longitude))
                return
            }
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
        var box = track.box(of: track.analysis.segments[index])
        // Восстановленный пропуск — вместе с путём: он может уходить далеко от прямой.
        if let restored = track.restoration(of: index), let route = GeoBox(around: restored.points) {
            box = box.union(route.padded(fraction: 0.05, meters: 150))
        }
        camera = .box(box)
    }

    // MARK: - Восстановление пропуска

    /// «Restore route» / «Edit route» у одного куска «без GPS».
    private func restoreOneGap(_ index: Int) {
        gapQueue = []
        gapQueueTotal = 0
        startGapEdit(index)
    }

    /// «Restore N GPS gaps»: все невосстановленные пропуски поездки по порядку.
    /// Камера подлетает к каждому, ты сохраняешь, правишь или пропускаешь — и сразу следующий.
    private func restoreAllGaps() {
        guard let track = selectedTrack else { return }
        let todo = track.openGaps
        guard let first = todo.first else { return }
        gapQueue = Array(todo.dropFirst())
        gapQueueTotal = todo.count
        startGapEdit(first)
    }

    /// Следующий пропуск в проходе «все подряд» (после Save или Skip); больше нет — конец.
    private func nextGap() {
        guard !gapQueue.isEmpty else {
            finishGapEdit()
            return
        }
        startGapEdit(gapQueue.removeFirst())
    }

    /// Skip есть только в проходе «все подряд».
    private var skipGap: (() -> Void)? {
        guard gapQueueTotal > 0 else { return nil }
        return { nextGap() }
    }

    /// «2 of 5» — какой по счёту пропуск в проходе «все подряд».
    private var gapProgress: String? {
        guard gapQueueTotal > 0 else { return nil }
        return "\(gapQueueTotal - gapQueue.count) of \(gapQueueTotal)"
    }

    /// Открыть пропуск для правки. Уже восстановленный — как был, новый — сразу просим путь.
    private func startGapEdit(_ index: Int) {
        guard let track = selectedTrack, track.analysis.segments.indices.contains(index) else { return }
        let segment = track.analysis.segments[index]
        guard segment.kind == .gap else { return }
        let first = track.points[segment.startIndex]
        let last = track.points[segment.endIndex]
        var edit = GapEdit(trackID: track.id, segment: index,
                           start: GeoPoint(latitude: first.latitude, longitude: first.longitude),
                           end: GeoPoint(latitude: last.latitude, longitude: last.longitude),
                           startTime: first.time, endTime: last.time,
                           kind: track.analysis.mode == .bike ? .bike : .walk)
        if let old = track.restoration(of: index) {
            // Концы могли быть передвинуты — путь начинается и кончается там, где их оставил.
            edit.start = old.points.first ?? edit.start
            edit.end = old.points.last ?? edit.end
            edit.via = old.via
            edit.route = old.points
            edit.source = old.source
        }
        if panelHeight != panelGap { panelBeforeGap = panelHeight }
        focusedSegment = nil
        gapEdit = edit
        panelHeight = panelGap
        showGap(edit)
        if edit.route.isEmpty { routeGap(fit: true) }
    }

    /// Попросить путь через концы пропуска и твои точки. Ответ на устаревший запрос не берём.
    private func routeGap(fit: Bool = false) {
        guard var edit = gapEdit else { return }
        edit.request += 1
        edit.isRouting = true
        gapEdit = edit
        let request = edit.request
        let stops = edit.stops
        gapRouting?.cancel()
        gapRouting = Task {
            let result = await GapRouter.route(through: stops)
            guard var current = gapEdit, current.request == request else { return }
            current.route = result.points
            current.source = result.source
            current.problem = result.problem
            current.isRouting = false
            gapEdit = current
            if fit { showGap(current) }
        }
    }

    private func addGapPoint(_ point: GeoPoint) {
        guard var edit = gapEdit else { return }
        edit.history.append(edit.stops)
        edit.via = GapRouter.insert(point, into: edit.via, from: edit.start, to: edit.end)
        gapEdit = edit
        routeGap()
    }

    private func undoGapPoint() {
        guard var edit = gapEdit, let previous = edit.history.popLast() else { return }
        edit.restore(previous)
        gapEdit = edit
        routeGap()
    }

    /// Точки на карте: убрать нажатием, передвинуть или вставить на путь перетаскиванием.
    private func handleGapGesture(_ gesture: GapGesture) {
        guard var edit = gapEdit else { return }
        let before = edit.stops
        switch gesture {
        case .remove(let index):
            guard edit.via.indices.contains(index) else { return }
            edit.via.remove(at: index)
        case .move(let index, let point):
            guard edit.via.indices.contains(index) else { return }
            edit.via[index] = point
        case .insert(let index, let point):
            edit.via.insert(point, at: min(max(index, 0), edit.via.count))
        case .moveStart(let point):
            edit.start = point
        case .moveEnd(let point):
            edit.end = point
        }
        edit.history.append(before)
        gapEdit = edit
        routeGap()
    }

    private func saveGap() {
        guard let edit = gapEdit, !edit.isRouting, edit.route.count >= 2,
              let track = store.tracks.first(where: { $0.id == edit.trackID }) else { return }
        store.saveRestoration(edit.restored, for: track)
        if gapQueueTotal > 0 {
            nextGap()
        } else {
            finishGapEdit()
        }
    }

    /// Закончить правку (Save, Cancel, Stop или смена режима): панель — на прежнюю высоту.
    private func finishGapEdit() {
        gapRouting?.cancel()
        gapRouting = nil
        gapEdit = nil
        gapQueue = []
        gapQueueTotal = 0
        panelHeight = panelBeforeGap
    }

    /// Камера — на весь пропуск: концы, твои точки и путь.
    private func showGap(_ edit: GapEdit) {
        guard let box = GeoBox(around: [edit.start, edit.end] + edit.via + edit.route) else { return }
        camera = .box(box.padded(fraction: 0.1, meters: 150))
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
    let onGapGesture: (GapGesture) -> Void

    /// Сравниваем только короткие признаки, а не тысячи точек.
    static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.scene.looksSame(as: b.scene) && a.camera.id == b.camera.id
    }

    var body: some View {
        MapLibreView(scene: scene, camera: camera, panel: panel, onTap: onTap, onGapGesture: onGapGesture)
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
