//
//  ContentView.swift
//  viision
//
//  Главный экран: карта на весь экран, переключатель режимов сверху и панель снизу.
//

import SwiftUI
import MapKit

struct ContentView: View {
    @State private var store = TrackStore()
    @State private var areas = AreaStore()
    @State private var mode: MapMode = .activities
    @State private var camera: MapCameraPosition = .automatic   // .automatic = «покажи всё нарисованное»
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

    /// Карта — отдельный кусок экрана. Она перерисовывается, только когда меняется то,
    /// что на ней нарисовано, а не при каждом движении панели (раньше из-за этого всё лагало).
    private var mapLayer: some View {
        MapLayer(camera: $camera,
                 tracks: store.tracks,
                 tracksKey: tracksKey,
                 selectedID: selectedID,
                 focusedSegment: focusedSegment,
                 mode: mode,
                 focus: mapFocus,
                 areaChildren: mapChildren,
                 outlines: areas.outlines,
                 style: areaStyle,
                 areasKey: areasKey)
            .equatable()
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

    /// Части на карте: в Places — части открытой области, в Cities — кварталы города
    /// или, если город не открыт, все мои города.
    private var mapChildren: [Region] {
        switch mode {
        case .activities:
            return []
        case .places:
            guard let focus = areas.placeFocus else { return [] }
            return areas.placeChildren(of: focus)
        case .cities:
            guard let focus = areas.cityFocus else { return areas.cityRegions }
            let city = areas.cityOf(focus) ?? focus
            return areas.children(of: city).filter { $0.level == 10 }
        }
    }

    /// Places: посещённые части — цветом. Cities: список городов — одним цветом,
    /// кварталы открытого города — каждый своим.
    private var areaStyle: AreaMapStyle {
        switch mode {
        case .activities: return .palette
        case .places: return .visited(areas.visitedIDs(among: mapChildren))
        case .cities: return areas.cityFocus == nil ? .visited(Set(areas.cities)) : .palette
        }
    }

    /// Короткий «отпечаток» областей: изменился — значит, карту надо перерисовать.
    private var areasKey: String {
        let focusID = mapFocus?.id ?? 0
        return "\(focusID)-\(mapChildren.count)-\(areas.outlines.count)-\(areas.visits.count)-\(areas.cities.count)"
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
            withAnimation { camera = .automatic }
        case .places:
            if let area = areas.placeFocus, let target = areas.shaped(area) { showRect(target.mapRect) }
        case .cities:
            if let area = areas.cityFocus, let target = areas.shaped(area) {
                showRect(target.mapRect)
            } else {
                showRect(areas.cityRegions.mapRect)
            }
        }
    }

    /// Нажали на поездку в списке.
    private func select(_ track: Track) {
        selectedID = track.id
        focusedSegment = nil
        panelHeight = panelSmall                                 // опускаем панель, чтобы не закрывала трек
        withAnimation { camera = .rect(track.mapRect) }
    }

    /// «Назад» из подробностей.
    private func deselect() {
        selectedID = nil
        focusedSegment = nil
        withAnimation { camera = .automatic }
    }

    /// Нажали на кусок в хронологии. Повторное нажатие — обратно ко всей поездке.
    private func focus(_ index: Int) {
        guard let track = selectedTrack else { return }
        if focusedSegment == index {
            focusedSegment = nil
            withAnimation { camera = .rect(abovePanel(track.mapRect)) }
            return
        }
        focusedSegment = index
        if panelHeight == .large { panelHeight = .medium }      // чтобы карта была видна
        withAnimation { camera = .rect(abovePanel(track.mapRect(of: track.analysis.segments[index]))) }
    }

    /// Подлёт к прямоугольнику: области, городу, всем моим городам.
    private func showRect(_ rect: MKMapRect) {
        guard !rect.isNull else { return }
        withAnimation { camera = .rect(abovePanel(rect)) }
    }

    /// Панель закрывает низ карты. Добавляем к рамке пустое место снизу,
    /// чтобы нужный кусок оказался в верхней, видимой половине.
    private func abovePanel(_ rect: MKMapRect) -> MKMapRect {
        guard panelHeight != panelSmall else { return rect }
        return MKMapRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 2)
    }
}

/// Карта со всеми линиями. Equatable: SwiftUI сравнивает новую и старую версию через ==
/// и не перерисовывает карту, если нарисованное не изменилось (например, просто сдвинули панель).
private struct MapLayer: View, Equatable {
    @Binding var camera: MapCameraPosition
    let tracks: [Track]
    let tracksKey: String
    let selectedID: String?
    let focusedSegment: Int?
    let mode: MapMode
    let focus: Region?
    let areaChildren: [Region]
    let outlines: [Int64: AreaOutline]
    let style: AreaMapStyle
    let areasKey: String

    /// Сравниваем только короткие признаки, а не тысячи точек.
    static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.tracksKey == b.tracksKey && a.selectedID == b.selectedID && a.focusedSegment == b.focusedSegment
            && a.mode == b.mode && a.focus?.id == b.focus?.id && a.areasKey == b.areasKey && a.style == b.style
    }

    var body: some View {
        Map(position: $camera) {
            ForEach(drawOrder) { track in
                ForEach(track.mapPieces) { piece in
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(color(of: piece, in: track), style: piece.kind.lineStyle(width: width(for: track)))
                }
            }
            // Places и Cities: выбранная область и её части поверх треков.
            if mode != .activities {
                AreasMapContent(focus: focus, children: areaChildren, outlines: outlines, style: style)
            }
            // Кусок, выбранный в хронологии: белая подложка и линия толще.
            ForEach(focusedPieces) { piece in
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(piece.kind.color, style: piece.kind.lineStyle(width: 7))
            }
            // Остановки — только у выбранной поездки.
            ForEach(selectedTrack?.stops ?? []) { stop in
                Annotation("", coordinate: stop.coordinate) {
                    StopDot(isLong: stop.duration >= 600, isFocused: stop.id == focusedSegment)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
    }

    private var selectedTrack: Track? {
        tracks.first { $0.id == selectedID }
    }

    /// Выбранную поездку рисуем последней, чтобы она была поверх остальных.
    private var drawOrder: [Track] {
        tracks.filter { $0.id != selectedID } + tracks.filter { $0.id == selectedID }
    }

    private var focusedPieces: [MapPiece] {
        selectedTrack?.mapPieces.filter { $0.id == focusedSegment } ?? []
    }

    private func color(of piece: MapPiece, in track: Track) -> Color {
        if mode != .activities { return .gray.opacity(0.5) }                    // в Places и Cities треки — фон
        if let selectedID, track.id != selectedID { return .gray.opacity(0.4) }   // выбрана другая поездка
        return piece.kind.color
    }

    private func width(for track: Track) -> CGFloat {
        if mode != .activities { return 2 }
        return track.id == selectedID ? 5 : 3
    }
}

/// Кружок остановки: от 10 минут — крупнее, выбранный в хронологии — оранжевый.
private struct StopDot: View {
    let isLong: Bool
    let isFocused: Bool

    var body: some View {
        let size: CGFloat = isFocused ? 18 : (isLong ? 14 : 9)
        Circle()
            .fill(isFocused ? Color.orange : Color.white)
            .stroke(.black.opacity(0.7), lineWidth: 2)
            .frame(width: size, height: size)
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
