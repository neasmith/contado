import SwiftUI

/// Панель режима Streets: провинция → коммуны → кварталы.
/// Пока показывает, сколько поездок прошло через каждую область; проценты улиц — в следующем шаге.
struct AreasPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas
    let onSelect: (Region) -> Void

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Streets").font(.title2.bold())
                    statusLine
                }
            }

            if let province = areas.province {
                let comuni = areas.children(of: province)
                let visited = comuni.filter { areas.rides(in: $0) > 0 }
                    .sorted { areas.rides(in: $0) > areas.rides(in: $1) }
                let notVisited = comuni.filter { areas.rides(in: $0) == 0 }
                    .sorted { $0.name < $1.name }

                Section {
                    row(province, subtitle: "Province · \(comuni.count) municipalities")
                }
                Section("Visited · \(visited.count) of \(comuni.count)") {
                    ForEach(visited) { comune in
                        row(comune, subtitle: nil)
                        ForEach(areas.children(of: comune)) { district in
                            row(district, subtitle: nil).padding(.leading, 20)
                        }
                    }
                }
                Section("Not visited yet") {
                    ForEach(notVisited) { row($0, subtitle: nil) }
                }
            }
        }
        // Пересчёт, когда поездки догрузились или их стало больше/меньше.
        .task(id: "\(store.isBusy)-\(store.tracks.count)") {
            guard !store.isBusy else { return }
            await areas.refresh(tracks: store.tracks)
        }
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

    private func row(_ region: Region, subtitle: String?) -> some View {
        Button {
            onSelect(region)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(region.name)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(ridesText(areas.rides(in: region))).foregroundStyle(.secondary)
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
