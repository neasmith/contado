import SwiftUI

/// Панель режима Streets: выбранная область и её части.
/// Нажатие на часть — перейти внутрь, стрелка сверху — на уровень выше.
struct AreasPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
            if let focus = areas.focus {
                list(for: focus)
            } else {
                Spacer()
            }
        }
        // Пересчёт, когда поездки догрузились или их стало больше/меньше.
        .task(id: "\(store.isBusy)-\(store.tracks.count)") {
            guard !store.isBusy else { return }
            await areas.refresh(tracks: store.tracks)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let focus = areas.focus {
                if let parent = areas.parent(of: focus) {
                    Button {
                        areas.setFocus(parent)
                    } label: {
                        Label(parent.displayName, systemImage: "chevron.left")
                            .font(.subheadline)
                    }
                }
                Text(focus.displayName).font(.title2.bold())
                Text("\(focus.kindTitle) · \(ridesText(areas.rides(in: focus)))")
                    .foregroundStyle(.secondary)
            } else {
                Text("Streets").font(.title2.bold())
            }
            statusLine
        }
    }

    private func list(for focus: Region) -> some View {
        let children = areas.children(of: focus)
        // Номер цвета — по алфавитному порядку, как на карте.
        let colorIndex = Dictionary(uniqueKeysWithValues: children.enumerated().map { ($0.element.id, $0.offset) })
        let visited = children.filter { areas.rides(in: $0) > 0 }
            .sorted { areas.rides(in: $0) > areas.rides(in: $1) }
        let notVisited = children.filter { areas.rides(in: $0) == 0 }

        return List {
            if children.isEmpty {
                Text("No smaller areas here.").foregroundStyle(.secondary)
            } else {
                Section(focus.childrenTitle) {
                    ForEach(visited) { row($0, color: colorIndex[$0.id] ?? 0) }
                    if !notVisited.isEmpty {
                        DisclosureGroup("Not visited · \(notVisited.count)") {
                            ForEach(notVisited) { row($0, color: colorIndex[$0.id] ?? 0) }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch areas.status {
        case .loading:
            Text("Loading…").foregroundStyle(.secondary)
        case .downloading:
            Text("Downloading boundaries from OpenStreetMap (one time)…").foregroundStyle(.secondary)
        case .counting:
            Text("Counting…").foregroundStyle(.secondary)
        case .ready:
            EmptyView()
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Try again") {
                Task { await areas.refresh(tracks: store.tracks) }
            }
        }
    }

    private func row(_ region: Region, color index: Int) -> some View {
        Button {
            areas.setFocus(region)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(AreaPalette.color(index))
                    .frame(width: 10, height: 10)
                Text(region.name)
                Spacer()
                Text(ridesText(areas.rides(in: region))).foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .tint(.primary)
    }

    private func ridesText(_ count: Int) -> String {
        switch count {
        case 0: return "—"
        case 1: return "1 ride"
        default: return "\(count) rides"
        }
    }
}

extension Region {
    var displayName: String { level == 6 ? "Province of \(name)" : name }

    var kindTitle: String {
        switch level {
        case 6: return "Province"
        case 8: return "Municipality"
        default: return "District"
        }
    }

    var childrenTitle: String { level == 6 ? "Municipalities" : "Districts" }
}
