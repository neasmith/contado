//
//  ContentView.swift
//  viision
//
//  Главный экран: карта на весь экран и панель снизу со списком активностей.
//

import SwiftUI
import MapKit

struct ContentView: View {
    @State private var store = TrackStore()

    // Пока камера смотрит на Болонью. На шаге 3 она будет подстраиваться под треки.
    @State private var camera: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 44.4949, longitude: 11.3426),
        span: MKCoordinateSpan(latitudeDelta: 0.15, longitudeDelta: 0.15)
    ))

    var body: some View {
        Map(position: $camera)
            // Приглушённая карта без значков кафе и магазинов, чтобы потом треки были заметнее.
            .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
            // Панель, которая всегда открыта и вытягивается на три высоты, как в Apple Maps.
            .sheet(isPresented: .constant(true)) {
                ActivitiesPanel()
                    .environment(store)
                    .presentationDetents([.height(110), .medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium)) // карту можно трогать
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled()   // смахнуть панель совсем нельзя
            }
            .task { await store.load() }   // при запуске читаем то, что уже загружено
    }
}

#Preview {
    ContentView()
}
