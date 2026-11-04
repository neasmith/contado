import SwiftUI

/// Панель режима Cities: «Мои города» с процентами пройденных улиц.
/// Список городов → город → его кварталы. Город добавляется кнопкой «Add city»
/// (или из Places), удаляется свайпом влево.
struct CitiesPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas
    @State private var isAdding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let candidate = areas.cityCandidate {
                candidateCard(candidate)
            }
            header
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
            if let focus = areas.cityFocus {
                districts(of: focus)
            } else {
                cityList
            }
        }
        .sheet(isPresented: $isAdding) {
            AddCitySheet()
                .environment(areas)
        }
        // Запуск подсчёта, когда поездки загрузились или их стало больше/меньше.
        .task(id: "\(store.isBusy)-\(store.tracks.count)") {
            guard !store.isBusy else { return }
            areas.start(tracks: store.tracks)
        }
    }

    // MARK: - Карточка города не из списка

    /// Нажали на карте на коммуну, которой нет в «Моих городах»: можно добавить.
    private func candidateCard(_ comune: Region) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(comune.name).font(.headline)
                Spacer()
                Button {
                    areas.cityCandidateID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Text([areas.parent(of: comune)?.displayName, ridesText(areas.rides(in: comune))]
                    .compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                areas.addCity(comune)
                areas.cityCandidateID = nil
                areas.cityFocusID = comune.id
            } label: {
                Label("Add to My cities", systemImage: "plus.circle")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    // MARK: - Шапка

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let focus = areas.cityFocus {
                Button {
                    areas.cityFocusID = focus.level == 10 ? focus.parentID : nil
                } label: {
                    Label(focus.level == 10 ? (areas.parent(of: focus)?.name ?? "Back") : "My cities",
                          systemImage: "chevron.left")
                        .font(.subheadline)
                }
                Text(focus.name).font(.title2.bold())
                numbers(for: focus)
            } else {
                HStack {
                    Text("My cities").font(.title2.bold())
                    Spacer()
                    Button {
                        isAdding = true
                    } label: {
                        Label("Add city", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }
            }
            AreasStatusLine()
        }
    }

    @ViewBuilder
    private func numbers(for focus: Region) -> some View {
        if let result = areas.coverage[focus.id] {
            Text("\(percentText(result)) of streets").font(.headline)
            Text("\(km(result.covered)) of \(km(result.total)) km · \(result.streetsDone) of \(result.streets) streets done · \(ridesText(areas.rides(in: focus)))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            Text("Not calculated yet · \(ridesText(areas.rides(in: focus)))")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Списки

    private var cityList: some View {
        List {
            if areas.cityRegions.isEmpty {
                Text("Add a city to see how much of its streets you have explored.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(areas.cityRegions) { city in
                    Button {
                        areas.cityFocusID = city.id
                    } label: {
                        HStack(spacing: 10) {
                            Circle().fill(AreaPalette.visited).frame(width: 10, height: 10)
                            VStack(alignment: .leading) {
                                Text(city.name)
                                if let province = areas.parent(of: city) {
                                    Text(province.displayName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(value(of: city)).monospacedDigit().foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)
                    .swipeActions {
                        Button("Remove", role: .destructive) { areas.removeCity(city) }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    /// Кварталы города (или пусто, если у города их нет / открыт сам квартал).
    private func districts(of focus: Region) -> some View {
        let city = areas.cityOf(focus) ?? focus
        let parts = focus.level == 8 ? areas.children(of: city).filter { $0.level == 10 } : []
        let sorted = parts.sorted { (areas.coverage[$0.id]?.percent ?? -1) > (areas.coverage[$1.id]?.percent ?? -1) }
        let colorIndex = Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($0.element.id, $0.offset) })

        return List {
            if focus.level == 8 && parts.isEmpty {
                Text("This municipality has no districts on the map.").foregroundStyle(.secondary)
            }
            if !parts.isEmpty {
                Section("Districts") {
                    ForEach(sorted) { district in
                        Button {
                            areas.cityFocusID = district.id
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(AreaPalette.color(colorIndex[district.id] ?? 0))
                                    .frame(width: 10, height: 10)
                                Text(district.name)
                                Spacer()
                                Text(value(of: district)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: - Форматы

    private func value(of area: Region) -> String {
        guard let result = areas.coverage[area.id] else { return "…" }
        return percentText(result)
    }

    private func percentText(_ result: AreaCoverage) -> String {
        String(format: "%.1f%%", result.percent)
    }

    private func km(_ meters: Double) -> String {
        let value = meters / 1000
        if value < 10 { return String(format: "%.1f", value) }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    private func ridesText(_ count: Int) -> String {
        switch count {
        case 0: return "no rides"
        case 1: return "1 ride"
        default: return "\(count) rides"
        }
    }
}

/// Выбор города: сверху — где больше всего поездок, можно найти любую коммуну по названию.
struct AddCitySheet: View {
    @Environment(AreaStore.self) private var areas
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                let found = query.isEmpty ? Array(areas.suggestedCities.prefix(30)) : areas.searchCities(query)
                Section(query.isEmpty ? "Where you rode" : "Municipalities") {
                    if found.isEmpty {
                        Text(query.isEmpty ? "No rides yet." : "Nothing found.").foregroundStyle(.secondary)
                    }
                    ForEach(found) { comune in
                        Button {
                            areas.addCity(comune)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(comune.name)
                                    if let province = areas.parent(of: comune) {
                                        Text(province.displayName).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if areas.isCity(comune) {
                                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                                } else if areas.rides(in: comune) > 0 {
                                    Text("\(areas.rides(in: comune)) rides").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
            .searchable(text: $query, prompt: "Search municipalities")
            .navigationTitle("Add city")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
