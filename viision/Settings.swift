//
//  Settings.swift
//  viision
//
//  Настройки (шестерёнка в шапке Activities; открываются на весь экран): карта, о приложении.
//  В «О приложении» — кто сделал, что уходит с телефона и куда, авторы данных карты и маршрутов
//  (подпись «i» на самой карте остаётся: её требует лицензия OpenStreetMap).
//

import SwiftUI

/// Ключи настроек карты в UserDefaults — их читает и ContentView, чтобы перерисовать карту.
enum MapSettings {
    static let ferries = "showFerries"      // паромы голубым пунктиром
    static let relief = "showRelief"        // тени рельефа
}

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MapSettings.ferries) private var showFerries = true
    @AppStorage(MapSettings.relief) private var showRelief = true
    @AppStorage(MapAppearance.key) private var appearance = MapAppearance.standard

    var body: some View {
        NavigationStack {
            Form {
                Section("Map") {
                    Toggle("Ferry lines", isOn: $showFerries)
                    Toggle("Terrain shading", isOn: $showRelief)
                }
                Section {
                    Picker("Map style", selection: $appearance) {
                        ForEach(MapAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("Relief: a darker map where hills get darker the higher they are, with sharper slopes and labelled peaks.")
                }
                Section {
                    NavigationLink("About Contado") {
                        AboutPage()
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// О приложении: версия, кто сделал, что уходит с телефона, авторы данных.
struct AboutPage: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Contado").font(.title2.bold())
                    Text("A personal atlas of your rides: every ride on one map, the gaps filled in, and the places you have been.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                LabeledContent("Version", value: version)
                Text("Made by neasmith. Code written together with Claude, an AI assistant by Anthropic.")
                    .font(.subheadline)
            }

            // Честно и точно: что и куда уходит с телефона. Всё остальное остаётся на нём.
            // Оформление этого блока — на этапе дизайна: он должен быть заметным, а не мелким шрифтом.
            Section {
                Text("Your rides, edits and restored routes are stored only on this iPhone. No accounts, no analytics.")
                    .font(.subheadline.weight(.semibold))
                privacyRow("Location",
                           "Used only while you record a ride, and only to draw it. Your location never leaves this iPhone.")
                privacyRow("Map",
                           "To draw the map, the app downloads map pieces from OpenFreeMap and elevation pieces from AWS for the area on screen. These servers can see which area you are looking at.")
                privacyRow("Countries",
                           "When you open the list of countries or download one, the app asks GitHub, where the maps are kept, for these files. GitHub can see which countries you download. Nothing about your rides is sent.")
                privacyRow("Restoring gaps",
                           "Only when you tap Restore: the two ends of the gap and the points you add go to the FOSSGIS route server in Germany.")
            } header: {
                Text("What leaves your phone")
            }

            Section("Data and software") {
                credit("© OpenStreetMap contributors", "Map data, borders and routes (ODbL)",
                       "https://www.openstreetmap.org/copyright")
                credit("OpenFreeMap", "Map tiles and the Liberty style", "https://openfreemap.org")
                credit("OpenMapTiles", "Map tile schema", "https://openmaptiles.org")
                credit("MapLibre Native", "Map rendering (BSD 2-Clause)", "https://maplibre.org")
                credit("Mapzen Terrain Tiles", "Elevation shading, via AWS Open Data",
                       "https://github.com/tilezen/joerd/blob/master/docs/attribution.md")
                credit("OSRM by FOSSGIS", "Bike and walking routes for gaps",
                       "https://routing.openstreetmap.de/about.html")
                credit("Geofabrik", "OpenStreetMap extracts for the country maps", "https://download.geofabrik.de")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func privacyRow(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func credit(_ title: String, _ text: String, _ link: String) -> some View {
        Link(destination: URL(string: link)!) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}
