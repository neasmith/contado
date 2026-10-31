//
//  ContentView.swift
//  viision
//
//  Главный экран: карта с треками на весь экран и панель снизу со списком.
//

import SwiftUI
import MapKit

struct ContentView: View {
    @State private var store = TrackStore()
    @State private var camera: MapCameraPosition = .automatic   // .automatic = «покажи всё нарисованное»
    @State private var selectedID: String?                       // выбранная поездка или nil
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
            // Остановки — только у выбранной поездки.
            ForEach(selectedTrack?.stops ?? []) { stop in
                Annotation("", coordinate: stop.coordinate) {
                    StopDot(isLong: stop.duration >= 600)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .sheet(isPresented: .constant(true)) {
            ActivitiesPanel(selectedID: selectedID, onSelect: select)
                .environment(store)
                .presentationDetents([panelSmall, .medium, .large], selection: $panelHeight)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
        }
        .task { await store.load() }
        // Треков стало больше или меньше: убираем выбор, если поездку удалили, и показываем всё.
        .onChange(of: store.tracks.count) {
            if let id = selectedID, !store.tracks.contains(where: { $0.id == id }) {
                selectedID = nil
            }
            withAnimation { camera = .automatic }
        }
    }

    private var selectedTrack: Track? {
        store.tracks.first { $0.id == selectedID }
    }

    /// Выбранную поездку рисуем последней, чтобы она была поверх остальных.
    private var drawOrder: [Track] {
        store.tracks.filter { $0.id != selectedID } + store.tracks.filter { $0.id == selectedID }
    }

    private func color(of piece: MapPiece, in track: Track) -> Color {
        if let selectedID, track.id != selectedID { return .gray.opacity(0.4) }   // выбрана другая поездка
        return piece.kind.color
    }

    private func width(for track: Track) -> CGFloat {
        track.id == selectedID ? 5 : 3
    }

    private func select(_ track: Track) {
        if selectedID == track.id {
            selectedID = nil                                     // повторное нажатие снимает выбор
            withAnimation { camera = .automatic }
        } else {
            selectedID = track.id
            panelHeight = panelSmall                             // опускаем панель, чтобы не закрывала трек
            withAnimation { camera = .rect(track.mapRect) }
        }
    }
}

/// Кружок остановки: от 10 минут — крупнее.
private struct StopDot: View {
    let isLong: Bool

    var body: some View {
        Circle()
            .fill(.white)
            .stroke(.black.opacity(0.7), lineWidth: 2)
            .frame(width: isLong ? 14 : 9, height: isLong ? 14 : 9)
    }
}

#Preview {
    ContentView()
}
