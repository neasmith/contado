import SwiftUI

/// Панель режима Streets: выбранная область, сколько в ней пройдено улиц, и её части.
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
        // Запуск подсчёта, когда поездки загрузились или их стало больше/меньше.
        .task(id: "\(store.isBusy)-\(store.tracks.count)") {
            guard !store.isBusy else { return }
            areas.start(tracks: store.tracks)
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
                if let result = areas.coverage[focus.id] {
                    Text("\(percentText(result)) of streets").font(.headline)
                    Text("\(km(result.covered)) of \(km(result.total)) km · \(result.streetsDone) of \(result.streets) streets done · \(ridesText(areas.rides(in: focus)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(focus.kindTitle) · \(ridesText(areas.rides(in: focus)))")
                        .foregroundStyle(.secondary)
                }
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
        // Сверху — где больше пройдено.
        let visited = children.filter { areas.rides(in: $0) > 0 }
            .sorted { (percentValue($0), areas.rides(in: $0)) > (percentValue($1), areas.rides(in: $1)) }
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
        case .counting:
            Text("Counting rides…").foregroundStyle(.secondary)
        case .calculating(let done, let total):
            Text("Calculating streets: \(done + 1) of \(total) municipalities…").foregroundStyle(.secondary)
        case .ready:
            EmptyView()
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Try again") {
                areas.start(tracks: store.tracks)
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
                Text(rowValue(region))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .tint(.primary)
    }

    /// Процент улиц; «…» — ещё не посчитано.
    private func rowValue(_ region: Region) -> String {
        guard let result = areas.coverage[region.id] else { return "…" }
        return percentText(result)
    }

    private func percentValue(_ region: Region) -> Double {
        areas.coverage[region.id]?.percent ?? -1
    }

    private func percentText(_ result: AreaCoverage) -> String {
        String(format: "%.1f%%", result.percent)
    }

    private func km(_ meters: Double) -> String {
        let value = meters / 1000
        return value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
    }

    private func ridesText(_ count: Int) -> String {
        switch count {
        case 0: return "no rides"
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
