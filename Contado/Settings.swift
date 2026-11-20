//
//  Settings.swift
//  Contado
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
                    Text("All your rides on one map, and the places you have been to.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                LabeledContent("Version", value: version)
                Text("Made by neasmith. Code written with Claude (Anthropic).")
                    .font(.subheadline)
                Link("Privacy policy", destination: AppLinks.privacy)
                Link("Source code", destination: AppLinks.source)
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
                NavigationLink("Licenses") { LicensesPage() }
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

/// Ссылки «о приложении»: политика конфиденциальности (её требует Apple — и в App Store, и в самом
/// приложении) и код. Открываются, когда репозиторий на GitHub открытый.
enum AppLinks {
    static let source = URL(string: "https://github.com/neasmith/contado")!
    static let privacy = URL(string: "https://github.com/neasmith/contado/blob/main/PRIVACY.md")!
}

/// Тексты лицензий программ, которые едут внутри приложения. BSD требует показать их целиком.
struct LicensesPage: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("MapLibre Native").font(.headline)
                Text(Self.mapLibre)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let mapLibre = """
        BSD 2-Clause License

        Copyright (c) 2021 MapLibre contributors

        Copyright (c) 2018-2021 MapTiler.com

        Copyright (c) 2014-2020 Mapbox

        Redistribution and use in source and binary forms, with or without
        modification, are permitted provided that the following conditions are
        met:

        * Redistributions of source code must retain the above copyright
          notice, this list of conditions and the following disclaimer.
        * Redistributions in binary form must reproduce the above copyright
          notice, this list of conditions and the following disclaimer in
          the documentation and/or other materials provided with the
          distribution.

        THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
        IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
        THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
        PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
        CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
        EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
        PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
        PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
        LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
        NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
        SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
        """
}
