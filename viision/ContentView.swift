//
//  ContentView.swift
//  viision
//
//  Главный экран: карта с треками на весь экран и панель снизу.
//

import SwiftUI
import MapKit

struct ContentView: View {
    @State private var store = TrackStore()
    @State private var camera: MapCameraPosition = .automatic   // .automatic = «покажи всё нарисованное»
    @State private var selectedID: String?                       // выбранная поездка или nil
    @State private var focusedSegment: Int?                      // кусок, выбранный в хронологии
    @State private var panelHeight: PresentationDetent = .medium

    private let panelSmall: PresentationDetent = .height(110)

    var body: some View {
        Map(position: $camera) {
            ForEach(drawOrder) { track in
                ForEach(track.mapPieces) { piece in
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(color(of: piece, in: track), style: piece.kind.lineStyle(width: width(for: track)))
                }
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
        .sheet(isPresented: .constant(true)) {
            ActivitiesPanel(selectedID: selectedID, focusedSegment: focusedSegment,
                            onSelect: select, onBack: deselect, onFocus: focus)
                .environment(store)
                .presentationDetents([panelSmall, .medium, .large], selection: $panelHeight)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
        }
        .task { await store.load() }
        // Загрузка или импорт закончились — показываем все поездки разом.
        .onChange(of: store.isBusy) {
            if !store.isBusy { withAnimation { camera = .automatic } }
        }
        // Поездку удалили: снимаем выбор, если удалили выбранную, и показываем всё.
        .onChange(of: store.tracks.count) {
            if let id = selectedID, !store.tracks.contains(where: { $0.id == id }) {
                selectedID = nil
                focusedSegment = nil
            }
            if !store.isBusy { withAnimation { camera = .automatic } }
        }
    }

    private var selectedTrack: Track? {
        store.tracks.first { $0.id == selectedID }
    }

    /// Выбранную поездку рисуем последней, чтобы она была поверх остальных.
    private var drawOrder: [Track] {
        store.tracks.filter { $0.id != selectedID } + store.tracks.filter { $0.id == selectedID }
    }

    private var focusedPieces: [MapPiece] {
        selectedTrack?.mapPieces.filter { $0.id == focusedSegment } ?? []
    }

    private func color(of piece: MapPiece, in track: Track) -> Color {
        if let selectedID, track.id != selectedID { return .gray.opacity(0.4) }   // выбрана другая поездка
        return piece.kind.color
    }

    private func width(for track: Track) -> CGFloat {
        track.id == selectedID ? 5 : 3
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

    /// Панель закрывает низ карты. Добавляем к рамке пустое место снизу,
    /// чтобы нужный кусок оказался в верхней, видимой половине.
    private func abovePanel(_ rect: MKMapRect) -> MKMapRect {
        guard panelHeight != panelSmall else { return rect }
        return MKMapRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 2)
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

#Preview {
    ContentView()
}
