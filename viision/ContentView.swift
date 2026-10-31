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
                MapPolyline(coordinates: track.mapCoordinates)
                    .stroke(color(for: track),
                            style: StrokeStyle(lineWidth: width(for: track), lineCap: .round, lineJoin: .round))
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

    /// Выбранную поездку рисуем последней, чтобы она была поверх остальных.
    private var drawOrder: [Track] {
        store.tracks.filter { $0.id != selectedID } + store.tracks.filter { $0.id == selectedID }
    }

    // Временные цвета: на шагах 4–6 их заменят «пешком/вело» и градиент частоты.
    private func color(for track: Track) -> Color {
        guard let selectedID else { return .orange }            // ничего не выбрано — все яркие
        return track.id == selectedID ? .orange : .gray.opacity(0.5)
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

#Preview {
    ContentView()
}
