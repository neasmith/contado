import SwiftUI

/// Панель режима Places: где ты был. Италия → регионы → провинции → коммуны,
/// и сколько коммун ты посетил в каждой области. Нажатие на часть — перейти внутрь.
/// У Италии и региона можно выбрать, чем смотреть: регионами, провинциями или сразу коммунами.
struct PlacesPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
            if let focus = areas.placeFocus {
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

    // MARK: - Шапка

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let focus = areas.placeFocus {
                if let parent = areas.parent(of: focus) {
                    Button {
                        areas.setPlaceFocus(parent)
                    } label: {
                        Label(parent.displayName, systemImage: "chevron.left")
                            .font(.subheadline)
                    }
                }
                Text(focus.displayName).font(.title2.bold())
                summary(for: focus)
                groupingPicker(for: focus)
            } else {
                Text("Places").font(.title2.bold())
            }
            AreasStatusLine()
            // ВРЕМЕННО: время этапов подготовки, чтобы найти, что тормозит.
            if !areas.timings.isEmpty {
                Text(areas.timings + DebugTimes.shared.map + " · " + DebugTimes.shared.mainBlocked)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    /// У области — посещённые коммуны, у коммуны — поездки и кнопка «в мои города».
    @ViewBuilder
    private func summary(for focus: Region) -> some View {
        if focus.level == 8 {
            Text(areas.rides(in: focus) > 0 ? "Visited · \(ridesText(areas.rides(in: focus)))" : "Not visited yet")
                .foregroundStyle(.secondary)
            if areas.isCity(focus) {
                Label("In My cities", systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            } else {
                Button {
                    areas.addCity(focus)
                } label: {
                    Label("Add to My cities", systemImage: "plus.circle")
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        } else if let stats = areas.stats[focus.id] {
            Text("\(stats.visited) of \(stats.total) municipalities · \(percent(stats.visited, of: stats.total))")
                .font(.headline)
            let parts = areas.placeParts(of: focus).filter { $0.level < 8 }
            if !parts.isEmpty {
                let visitedParts = parts.filter { areas.rides(in: $0) > 0 }.count
                let partsName = areas.grouping(of: focus) == .regions ? "regions" : "provinces"
                Text("\(visitedParts) of \(parts.count) \(partsName) · \(ridesText(areas.rides(in: focus)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(ridesText(areas.rides(in: focus)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Переключатель «Регионы / Провинции / Коммуны» у Италии и «Провинции / Коммуны» у региона.
    @ViewBuilder
    private func groupingPicker(for focus: Region) -> some View {
        let options = areas.groupingOptions(of: focus)
        if let current = areas.grouping(of: focus), options.count > 1 {
            Picker("Show", selection: Binding(get: { current },
                                              set: { areas.setGrouping($0, of: focus) })) {
                ForEach(options) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .padding(.top, 6)
        }
    }

    // MARK: - Список частей

    private func list(for focus: Region) -> some View {
        let children = areas.placeParts(of: focus)
        // Сверху — где больше посещено.
        let visited = children.filter { areas.rides(in: $0) > 0 }
            .sorted { (share($0), areas.rides(in: $0)) > (share($1), areas.rides(in: $1)) }
        // Непосещённые коммуны всей Италии — почти 8 тысяч строк, их не показываем.
        let showsNotVisited = !(focus.level == 2 && areas.grouping(of: focus) == .comuni)
        let notVisited = showsNotVisited ? children.filter { areas.rides(in: $0) == 0 } : []
        let title = areas.grouping(of: focus)?.title ?? focus.childrenTitle

        return List {
            if children.isEmpty {
                if focus.level == 8 {
                    Text(areas.isCity(focus)
                         ? "Open it in Cities to see its streets and districts."
                         : "Add it to My cities to see its streets and districts.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section(title) {
                    ForEach(visited) { row($0, in: focus) }
                    if !notVisited.isEmpty {
                        DisclosureGroup("Not visited · \(notVisited.count)") {
                            ForEach(notVisited) { row($0, in: focus) }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    /// Строка части. Если часть лежит глубже (коммуна у региона, провинция у Италии),
    /// под названием — где она: провинция коммуны или регион провинции.
    private func row(_ region: Region, in focus: Region) -> some View {
        Button {
            areas.setPlaceFocus(region)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(areas.rides(in: region) > 0 ? AreaPalette.visited : Color.gray.opacity(0.3))
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading) {
                    Text(region.name)
                    if region.parentID != focus.id, let parent = areas.parent(of: region) {
                        Text(parent.displayName).font(.caption).foregroundStyle(.secondary)
                    }
                }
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

    /// Справа в строке: у области — «посещено из всего», у коммуны — поездки.
    private func rowValue(_ region: Region) -> String {
        if region.level == 8 {
            let count = areas.rides(in: region)
            return count == 0 ? "—" : ridesText(count)
        }
        guard let stats = areas.stats[region.id] else { return "—" }
        return "\(stats.visited)/\(stats.total)"
    }

    /// Доля посещённых коммун — для сортировки.
    private func share(_ region: Region) -> Double {
        guard let stats = areas.stats[region.id], stats.total > 0 else { return 0 }
        return Double(stats.visited) / Double(stats.total)
    }

    private func percent(_ part: Int, of total: Int) -> String {
        guard total > 0 else { return "0%" }
        let value = Double(part) / Double(total) * 100
        return value < 10 ? String(format: "%.1f%%", value) : String(format: "%.0f%%", value)
    }

    private func ridesText(_ count: Int) -> String {
        switch count {
        case 0: return "no rides"
        case 1: return "1 ride"
        default: return "\(count) rides"
        }
    }
}

/// Общая строка состояния для Places и Cities: загрузка, подсчёт, скачивание, ошибки.
struct AreasStatusLine: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let city = areas.downloading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Downloading streets of \(city)…")
                }
                .foregroundStyle(.secondary)
            }
            if let error = areas.downloadError {
                Text(error).foregroundStyle(.red)
                Button("Try again") {
                    areas.restart()
                }
            }
            switch areas.status {
            case .loading:
                // Пока грузятся поездки, подготовка областей ещё не началась.
                Text(store.isBusy ? "Loading rides…" : "Loading the map of Italy…").foregroundStyle(.secondary)
            case .counting:
                Text("Counting rides…").foregroundStyle(.secondary)
            case .calculating(let done, let total):
                Text("Calculating streets: \(min(done + 1, total)) of \(total)…").foregroundStyle(.secondary)
            case .ready:
                EmptyView()
            case .failed(let message):
                Text(message).foregroundStyle(.red)
                Button("Try again") {
                    areas.start(tracks: store.tracks)
                }
            }
        }
    }
}

extension Region {
    var displayName: String { level == 6 ? "Province of \(name)" : name }

    var kindTitle: String {
        switch level {
        case 2: return "Country"
        case 4: return "Region"
        case 6: return "Province"
        case 8: return "Municipality"
        default: return "District"
        }
    }

    var childrenTitle: String {
        switch level {
        case 2: return "Regions"
        case 4: return "Provinces"
        case 6: return "Municipalities"
        default: return "Districts"
        }
    }
}
