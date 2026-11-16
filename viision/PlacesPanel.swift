import SwiftUI

/// Панель режима Places: где ты был. Италия → регионы → провинции → коммуны,
/// и какую долю коммун, провинций и регионов ты посетил. Нажатие на часть — перейти внутрь.
/// У Италии и региона можно выбрать, чем смотреть: регионами, провинциями или сразу коммунами.
struct PlacesPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas

    var body: some View {
        // Всё — один прокручиваемый список, шапка — его первая строка: на низкой панели всегда видно
        // начало экрана (раньше шапка стояла над списком и на низкой панели срезалась сверху).
        List {
            header
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if let focus = areas.placeFocus {
                parts(for: focus)
            }
        }
        // Обычный список, как в Activities: без «карточек» и их отступов, шапка ровно по краю.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Запуск подсчёта, когда поездки загрузились или их стало больше/меньше.
        .task(id: "\(store.isBusy)-\(store.tracks.count)") {
            guard !store.isBusy else { return }
            areas.start(tracks: store.tracks)
        }
    }

    // MARK: - Шапка

    /// Шапка: на опущенной панели первыми видны цифры (коммуны, провинции, регионы, поездки).
    /// Глубже Италии над ними — одна строка «‹ Emilia-Romagna · Province of Bologna»: назад и где ты.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let focus = areas.placeFocus {
                if let parent = areas.parent(of: focus) {
                    HStack(spacing: 6) {
                        Button {
                            areas.setPlaceFocus(parent)
                        } label: {
                            Label(parent.displayName, systemImage: "chevron.left")
                                .font(.subheadline)
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderless)       // в строке списка нажимается только сама кнопка
                        Text("·").foregroundStyle(.tertiary)
                        Text(focus.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.bottom, 2)
                }
                summary(for: focus)
                groupingPicker(for: focus)
            }
            // Название экрана — во вкладках над панелью.
            AreasStatusLine()
        }
    }

    /// У коммуны — была ли там и сколько поездок. У области — сколько посещено коммун,
    /// а у страны и регионов ещё провинций и регионов: «12 of 55 municipalities · 22%».
    @ViewBuilder
    private func summary(for focus: Region) -> some View {
        if focus.level == 8 {
            Text(areas.rides(in: focus) > 0 ? "Visited · \(ridesText(areas.rides(in: focus)))" : "Not visited yet")
                .foregroundStyle(.secondary)
        } else {
            if let comuni = areas.partStats(of: focus, .comuni) {
                Text(statsText(comuni, "municipalities")).font(.headline)
            }
            ForEach([AreaStore.PlaceGrouping.provinces, .regions], id: \.self) { kind in
                if let parts = areas.partStats(of: focus, kind) {
                    Text(statsText(parts, kind == .regions ? "regions" : "provinces"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text(ridesText(areas.rides(in: focus)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func statsText(_ stats: AreaStore.PlaceStats, _ name: String) -> String {
        "\(stats.visited) of \(stats.total) \(name) · \(percent(stats.visited, of: stats.total))"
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

    @ViewBuilder
    private func parts(for focus: Region) -> some View {
        let children = areas.placeParts(of: focus)
        // Сверху — где больше посещено.
        let visited = children.filter { areas.rides(in: $0) > 0 }
            .sorted { (share($0), areas.rides(in: $0)) > (share($1), areas.rides(in: $1)) }
        // Непосещённые коммуны всей Италии — почти 8 тысяч строк, их не показываем.
        let showsNotVisited = !(focus.level == 2 && areas.grouping(of: focus) == .comuni)
        let notVisited = showsNotVisited ? children.filter { areas.rides(in: $0) == 0 } : []
        let title = areas.grouping(of: focus)?.title ?? focus.childrenTitle

        if !children.isEmpty {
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

/// Строка состояния Places: загрузка, подсчёт, ошибки.
struct AreasStatusLine: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch areas.status {
            case .loading:
                // Пока грузятся поездки, подготовка областей ещё не началась.
                Text(store.isBusy ? "Loading rides…" : "Loading the map of Italy…").foregroundStyle(.secondary)
            case .counting:
                Text("Counting rides…").foregroundStyle(.secondary)
            case .ready:
                EmptyView()
            case .failed(let message):
                Text(message).foregroundStyle(.red)
                Button("Try again") {
                    areas.start(tracks: store.tracks)
                }
                .buttonStyle(.borderless)       // в строке списка нажимается только сама кнопка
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
