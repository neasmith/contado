//
//  Countries.swift
//  viision
//
//  Список стран (как в Organic Maps): человек сам выбирает, какие страны скачать.
//  Сверху — скачанные (обновить, удалить свайпом), потом страны, где уже есть твои поездки,
//  потом все остальные (их почти 200 — есть поиск). Страна качается целиком: общий файл и границы
//  коммун, от сотни килобайт до 15 МБ.
//

import SwiftUI

struct CountriesSheet: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var catalog: [CatalogCountry] { areas.catalog?.countries ?? [] }

    /// Подходит ли страна под поиск: по названию («ital», «Côte» без точек над буквами тоже) или по коду («IT»).
    private func matches(_ name: String, _ code: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || name.localizedStandardContains(text) || code.caseInsensitiveCompare(text) == .orderedSame
    }

    var body: some View {
        NavigationStack {
            List {
                let installed = areas.installed.filter { matches(name(of: $0), $0) }
                if catalog.isEmpty, !installed.isEmpty, let error = areas.catalogError {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !installed.isEmpty {
                    Section("Downloaded") {
                        ForEach(installed, id: \.self) { code in
                            CountryRow(country: catalog.first { $0.code == code }, code: code, name: name(of: code))
                                .swipeActions {
                                    Button("Delete", role: .destructive) { areas.delete(code) }
                                }
                                .contextMenu {
                                    Button("Delete", systemImage: "trash", role: .destructive) { areas.delete(code) }
                                }
                        }
                    }
                }
                let available = catalog.filter { !areas.installed.contains($0.code) && matches($0.name, $0.code) }
                let withRides = available
                    .filter { (areas.ridesByCountry[$0.code] ?? 0) > 0 }
                    .sorted { (areas.ridesByCountry[$0.code] ?? 0) > (areas.ridesByCountry[$1.code] ?? 0) }
                if !withRides.isEmpty {
                    Section("Where you ride") {
                        ForEach(withRides) { CountryRow(country: $0, code: $0.code, name: $0.name) }
                    }
                }
                let rest = available.filter { (areas.ridesByCountry[$0.code] ?? 0) == 0 }
                if !rest.isEmpty {
                    Section {
                        ForEach(rest) { CountryRow(country: $0, code: $0.code, name: $0.name) }
                    } header: {
                        Text(installed.isEmpty && withRides.isEmpty ? "Countries" : "All countries")
                    } footer: {
                        Text("Borders of regions, provinces and municipalities from OpenStreetMap, rebuilt every month. Downloaded countries work offline.")
                    }
                }
            }
            .searchable(text: $query, prompt: "Search countries")
            .overlay {
                // Пусто совсем (ни списка, ни скачанных стран) — ошибка или ожидание на весь экран.
                if catalog.isEmpty && areas.installed.isEmpty {
                    if let error = areas.catalogError, !areas.isLoadingCatalog {
                        ContentUnavailableView {
                            Label("No list of countries", systemImage: "wifi.slash")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("Try again") { Task { await areas.loadCatalog(maxAge: 0) } }
                        }
                    } else {
                        ProgressView()
                    }
                } else if !query.isEmpty && !catalog.contains(where: { matches($0.name, $0.code) })
                            && !areas.installed.contains(where: { matches(name(of: $0), $0) }) {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Countries")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable { await areas.loadCatalog(maxAge: 0) }
            .task {
                await areas.loadCatalog()
                await areas.countRidesByCountry(tracks: store.tracks)
            }
        }
    }

    /// Название скачанной страны: из списка, а если её там нет — по-английски из системы.
    private func name(of code: String) -> String {
        catalog.first { $0.code == code }?.name
            ?? Locale(identifier: "en").localizedString(forRegionCode: code) ?? code
    }
}

/// Строка страны: название, сколько коммун (или поездок) и размер; справа — скачать,
/// идёт скачивание, обновить. Нажимается только кнопка справа.
struct CountryRow: View {
    @Environment(AreaStore.self) private var areas
    let country: CatalogCountry?        // nil — страны больше нет в списке, но она скачана
    let code: String
    let name: String

    private var isInstalled: Bool { areas.installed.contains(code) }

    /// Есть данные новее скачанных (раз в месяц границы собираются заново).
    private var hasUpdate: Bool {
        guard isInstalled, let country, let date = areas.dataDate(of: code) else { return false }
        return country.date > date
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = areas.downloadErrors[code] {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer()
            control
        }
    }

    /// «61 rides · 7,896 municipalities · 3.1 MB».
    private var details: String {
        var parts: [String] = []
        if let rides = areas.ridesByCountry[code], rides > 0 {
            parts.append(rides == 1 ? "1 ride" : "\(rides) rides")
        }
        if let country {
            parts.append("\(country.municipalities.formatted()) municipalities")
            if !isInstalled || hasUpdate {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(country.size), countStyle: .file))
            }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var control: some View {
        if areas.downloading.contains(code) {
            ProgressView()
        } else if hasUpdate {
            Button("Update") { areas.download(code) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else if isInstalled {
            Image(systemName: "checkmark")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Downloaded")
        } else {
            Button {
                areas.download(code)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Download \(name)")
        }
    }
}
