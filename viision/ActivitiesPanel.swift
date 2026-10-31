//
//  ActivitiesPanel.swift
//  viision
//
//  Панель снизу: список активностей, а если поездка выбрана — её подробности.
//

import SwiftUI
import UniformTypeIdentifiers

struct ActivitiesPanel: View {
    @Environment(TrackStore.self) private var store
    @State private var showImporter = false

    let selectedID: String?
    let focusedSegment: Int?
    let onSelect: (Track) -> Void     // нажали на поездку в списке
    let onBack: () -> Void            // «назад» из подробностей
    let onFocus: (Int) -> Void        // нажали на кусок в хронологии

    var body: some View {
        Group {
            if let track = store.tracks.first(where: { $0.id == selectedID }) {
                TrackDetails(track: track, focusedSegment: focusedSegment, onBack: onBack, onFocus: onFocus)
            } else {
                activityList
            }
        }
        // У GPX нет системного типа файла, поэтому разрешаем выбрать любой,
        // а расширение и содержимое проверяет TrackFiles.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await store.importFiles(urls) }
            case .failure(let error):
                store.problems = [error.localizedDescription]
            }
        }
    }

    private var activityList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Activities")
                    .font(.title2.bold())
                Spacer()
                if store.isBusy { ProgressView() }
                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            List {
                ForEach(store.problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                ForEach(store.tracks) { track in
                    Button {
                        onSelect(track)
                    } label: {
                        TrackRow(track: track, name: store.name(of: track))
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { rows in
                    let doomed = rows.map { store.tracks[$0] }   // сначала запоминаем, потом удаляем
                    doomed.forEach { store.delete($0) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if store.tracks.isEmpty && !store.isBusy {
                    ContentUnavailableView(
                        "No activities yet",
                        systemImage: "map",
                        description: Text("Tap + and pick GPX files from Komoot or Strava.")
                    )
                }
            }
        }
    }
}

/// Одна строка списка.
struct TrackRow: View {
    let track: Track
    let name: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(track.startDate.formatted(date: .abbreviated, time: .shortened)) · \(track.activityType ?? "unknown")")
            Text("\(String(format: "%.1f km", track.distance / 1000)) · \(duration) · \(track.points.count) points")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())   // нажимается вся строка, а не только текст
    }

    /// Время от первой до последней точки, вместе с остановками.
    private var duration: String {
        Duration.seconds(track.duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
