import SwiftUI

/// Панель режима Places: где ты был. Сверху — твои страны (их человек скачивает сам),
/// дальше страна → регионы → провинции → коммуны и какая доля посещена. Нажатие на часть — перейти внутрь.
/// У страны и региона можно выбрать, чем смотреть: регионами, провинциями или сразу коммунами.
struct PlacesPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas
    @State private var showCountries = false

    var body: some View {
        // Всё — один прокручиваемый список, шапка — его первая строка: на низкой панели всегда видно
        // начало экрана (раньше шапка стояла над списком и на низкой панели срезалась сверху).
        List {
            header
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if !areas.hasCountries {
                suggestions
            } else if !areas.countries.isEmpty {        // страны ещё читаются с телефона — только строка состояния
                parts(for: areas.placeFocus)
                // Под твоими странами — где ещё есть поездки, но страна не скачана
                // (там у поездок временные названия по дате).
                if areas.placeFocus == nil { suggestions }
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
        // В списке стран: свежий список (чтобы на карте можно было нажать на нескачанную страну),
        // а если стран ещё нет — в каких странах твои поездки, чтобы предложить их.
        .task(id: "\(areas.hasCountries)-\(store.isBusy)-\(store.tracks.count)-\(areas.placeFocusID == nil)") {
            guard areas.placeFocusID == nil else { return }
            await areas.loadCatalog()
            guard !store.isBusy else { return }
            await areas.countRidesByCountry(tracks: store.tracks)
        }
        // Список стран — обычным окном снизу: сверху видно полоску карты (neasmith, 16.11).
        .sheet(isPresented: $showCountries) {
            CountriesSheet()
                .environment(store)
                .environment(areas)
        }
    }

    // MARK: - Шапка

    /// Шапка: на опущенной панели первыми видны цифры (коммуны, провинции, регионы, поездки).
    /// Внутри страны над ними — одна строка «‹ Emilia-Romagna · Province of Bologna»: назад и где ты.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let focus = areas.placeFocus {
                backLine(focus)
                summary(for: focus)
                groupingPicker(for: focus)
            } else if !areas.hasCountries {
                emptyState
            } else if !areas.countries.isEmpty {
                worldSummary
            }
            // Название экрана — во вкладках над панелью.
            AreasStatusLine()
        }
    }

    /// «‹ Emilia-Romagna · Province of Bologna», у страны — «‹ Countries · Italy».
    private func backLine(_ focus: Region) -> some View {
        let parent = areas.parent(of: focus)
        return HStack(spacing: 6) {
            Button {
                areas.setPlaceFocus(parent)
            } label: {
                Label(parent.map { areas.displayName($0) } ?? "Countries", systemImage: "chevron.left")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)       // в строке списка нажимается только сама кнопка
            Text("·").foregroundStyle(.tertiary)
            Text(areas.displayName(focus))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.bottom, 2)
    }

    /// Все твои страны: «412 municipalities · 3 countries» и поездки.
    private var worldSummary: some View {
        let world = areas.worldStats
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(world.municipalities.formatted()) municipalities · \(world.countries == 1 ? "1 country" : "\(world.countries) countries")")
                .font(.headline)
            Text(ridesText(areas.ridesInCountries))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// Приложение только поставили: стран нет. Что это за экран и как начать.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("See where you've been")
                .font(.headline)
            Text("Download the countries you ride in. You'll see which municipalities, provinces and regions you've visited. Maps take a few megabytes and work offline.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                showCountries = true
            } label: {
                Label("Add country", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
    }

    /// Нескачанные страны, где уже есть твои поездки, — скачать одним нажатием.
    @ViewBuilder
    private var suggestions: some View {
        let countries = (areas.catalog?.countries ?? [])
            .filter { (areas.ridesByCountry[$0.code] ?? 0) > 0 && !areas.installed.contains($0.code) }
            .sorted { (areas.ridesByCountry[$0.code] ?? 0) > (areas.ridesByCountry[$1.code] ?? 0) }
        if !countries.isEmpty {
            Section(areas.hasCountries ? "Your rides, not downloaded yet" : "Where you ride") {
                ForEach(countries) { country in
                    CountryRow(country: country, code: country.code, name: country.name)
                }
            }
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
                Text(statsText(comuni, areas.levelName(8, in: focus, plural: true).lowercased())).font(.headline)
            }
            ForEach([AreaStore.PlaceGrouping.provinces, .regions], id: \.self) { kind in
                if let parts = areas.partStats(of: focus, kind) {
                    Text(statsText(parts, areas.levelName(kind.level, in: focus, plural: true).lowercased()))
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
        "\(stats.visited.formatted()) of \(stats.total.formatted()) \(name) · \(percent(stats.visited, of: stats.total))"
    }

    /// Переключатель «Regions / Provinces / Municipalities» у страны и «Provinces / Municipalities» у региона.
    /// Названия — как в этой стране: у Франции «Departments», у Швейцарии «Cantons».
    @ViewBuilder
    private func groupingPicker(for focus: Region) -> some View {
        let options = areas.groupingOptions(of: focus)
        if let current = areas.grouping(of: focus), options.count > 1 {
            Picker("Show", selection: Binding(get: { current },
                                              set: { areas.setGrouping($0, of: focus) })) {
                ForEach(options) { option in
                    Text(areas.levelName(option.level, in: focus, plural: true)).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .padding(.top, 6)
        }
    }

    // MARK: - Список частей

    @ViewBuilder
    private func parts(for focus: Region?) -> some View {
        let children = areas.placeParts(of: focus)
        // Сверху — где больше посещено.
        let visited = children.filter { areas.rides(in: $0) > 0 }
            .sorted { (share($0), areas.rides(in: $0)) > (share($1), areas.rides(in: $1)) }
        // Непосещённые коммуны всей страны — тысячи строк, их не показываем.
        let showsNotVisited = !(focus?.level == 2 && children.first?.level == 8 && children.count > 500)
        let notVisited = showsNotVisited ? children.filter { areas.rides(in: $0) == 0 } : []

        if let focus {
            if !children.isEmpty {
                Section(sectionTitle(focus, children)) {
                    ForEach(visited) { row($0, in: focus) }
                    if !notVisited.isEmpty {
                        DisclosureGroup("Not visited · \(notVisited.count.formatted())") {
                            ForEach(notVisited) { row($0, in: focus) }
                        }
                    }
                    // Коммуны всей страны — только посещённые; без подсказки пустой список похож на ошибку.
                    if !showsNotVisited {
                        Text(onlyVisitedHint(focus, empty: visited.isEmpty))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        } else {
            // Твои страны: все сразу, где больше посещено — выше. Ниже — добавить страну.
            Section("Your countries") {
                ForEach(visited + notVisited) { row($0, in: nil) }
                Button {
                    showCountries = true
                } label: {
                    Label("Add country", systemImage: "plus")
                }
            }
        }
    }

    /// «No visited municipalities here yet. Open a state or a district to see all of them.»
    /// Слово — как в этой стране: в США «counties».
    private func onlyVisitedHint(_ focus: Region, empty: Bool) -> String {
        let lowest = areas.levelName(8, in: focus, plural: true).lowercased()
        let kinds = areas.groupingOptions(of: focus).filter { $0 != .comuni }
            .map { "a " + areas.levelName($0.level, in: focus, plural: false).lowercased() }
        let open = kinds.isEmpty ? "" : " Open \(kinds.joined(separator: " or ")) to see all of them."
        return (empty ? "No visited \(lowest) here yet. For a whole country, only visited ones are listed."
                      : "For a whole country, only visited \(lowest) are listed.") + open
    }

    /// Заголовок списка: «Regions», «Departments», «Municipalities»…
    private func sectionTitle(_ focus: Region, _ children: [Region]) -> String {
        let level = areas.grouping(of: focus)?.level ?? children.first?.level ?? 8
        return areas.levelName(level, in: focus, plural: true)
    }

    /// Строка части. Если часть лежит глубже (коммуна у региона, провинция у страны),
    /// под названием — где она: провинция коммуны или регион провинции.
    private func row(_ region: Region, in focus: Region?) -> some View {
        Button {
            areas.setPlaceFocus(region)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(areas.rides(in: region) > 0 ? AreaPalette.visited : Color.gray.opacity(0.3))
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading) {
                    Text(region.name)
                    if region.parentID != focus?.id, let parent = areas.parent(of: region) {
                        Text(areas.displayName(parent)).font(.caption).foregroundStyle(.secondary)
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
        return "\(stats.visited.formatted())/\(stats.total.formatted())"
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
            // Страна качается (из списка стран или по нажатию на карте) — видно и здесь.
            ForEach(areas.downloading.sorted(), id: \.self) { code in
                Text("Downloading \(areas.countryName(code))…").foregroundStyle(.secondary)
            }
            ForEach(areas.downloadErrors.keys.sorted(), id: \.self) { code in
                Text("Couldn't download \(areas.countryName(code)). \(areas.downloadErrors[code] ?? "")")
                    .foregroundStyle(.red)
            }
            switch areas.status {
            case .loading:
                // Пока грузятся поездки, подготовка областей ещё не началась.
                Text(store.isBusy ? "Loading rides…" : "Loading maps…").foregroundStyle(.secondary)
            case .counting:
                Text("Counting rides…").foregroundStyle(.secondary)
            case .ready:
                EmptyView()
            case .failed(let message):
                Text(message).foregroundStyle(.red)
                Button("Try again") {
                    areas.restart()
                }
                .buttonStyle(.borderless)       // в строке списка нажимается только сама кнопка
            }
        }
    }
}
