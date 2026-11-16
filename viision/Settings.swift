//
//  Settings.swift
//  viision
//
//  Настройки (шестерёнка наверху, справа от переключателя режимов): Komoot, карта, о приложении.
//  В «О приложении» — кто сделал, что уходит с телефона и куда, авторы данных карты и маршрутов
//  (подпись «i» на самой карте остаётся: её требует лицензия OpenStreetMap).
//

import SwiftUI

/// Ключи настроек карты в UserDefaults — их читает и ContentView, чтобы перерисовать карту.
enum MapSettings {
    static let ferries = "showFerries"      // паромы голубым пунктиром
    static let relief = "showRelief"        // тени рельефа
    static let solidPanels = "solidPanels"  // опыт: плотные панели вместо стекла
}

struct SettingsSheet: View {
    @Environment(TrackStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MapSettings.ferries) private var showFerries = true
    @AppStorage(MapSettings.relief) private var showRelief = true
    @AppStorage(MapSettings.solidPanels) private var solidPanels = true
    @AppStorage(MapAppearance.key) private var appearance = MapAppearance.standard

    var body: some View {
        NavigationStack {
            Form {
                Section("Rides") {
                    NavigationLink {
                        KomootPage()
                    } label: {
                        LabeledContent("Komoot", value: store.komoot?.displayName ?? "Not connected")
                    }
                }
                Section("Map") {
                    Toggle("Ferry lines", isOn: $showFerries)
                    Toggle("Terrain shading", isOn: $showRelief)
                }
                // Опыты с оформлением: сравнить на телефоне и выбрать (docs/DESIGN-TODO.md).
                Section {
                    Picker("Map style", selection: $appearance) {
                        ForEach(MapAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Solid panels", isOn: $solidPanels)
                } header: {
                    Text("Design experiments")
                } footer: {
                    Text("Relief: hills get darker the higher they are, peaks are labelled. Calm: fewer colours on the map. Solid panels: plain panels instead of glass.")
                }
                Section {
                    NavigationLink("About viision") {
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
                    Text("viision").font(.title2.bold())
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
                privacyRow("Komoot",
                           "Your email and password go to Komoot once, to get an access key. After that the access key goes to Komoot every time rides sync — when you open the app or pull the list down — and your recorded tours come back.")
                privacyRow("Map",
                           "To draw the map, the app downloads map pieces from OpenFreeMap and elevation pieces from AWS for the area on screen. These servers can see which area you are looking at.")
                privacyRow("Restoring gaps",
                           "Only when you tap Restore: the two ends of the gap and the points you add go to the FOSSGIS route server in Germany.")
                privacyRow("Ride names",
                           "Once for each new ride: its start, finish and up to three points along the way go to Apple to find town names.")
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
                credit("Geofabrik", "OpenStreetMap extracts for the map of Italy", "https://download.geofabrik.de")
            }

            Section {
                Text("Komoot is a trademark of komoot GmbH. viision is not affiliated with or endorsed by Komoot.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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

/// Komoot в настройках: вход, а после входа — кто подключён, последняя синхронизация, «Sync now» и «Disconnect».
struct KomootPage: View {
    @Environment(TrackStore.self) private var store
    @State private var email = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var message: String?

    var body: some View {
        Form {
            if let account = store.komoot {
                connected(account)
            } else {
                signIn
            }
        }
        .navigationTitle("Komoot")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func connected(_ account: KomootAccount) -> some View {
        Section {
            LabeledContent("Connected as", value: account.displayName)
            if let last = store.lastKomootSync {
                LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
            }
        } footer: {
            Text("New recorded tours come in every time you open the app, or when you pull the list down. Planned routes are skipped.")
        }
        Section {
            Button {
                Task { await store.syncKomoot(force: true) }
            } label: {
                HStack {
                    Text("Sync now")
                    Spacer()
                    if store.isSyncing { ProgressView() }
                }
            }
            .disabled(store.isSyncing)
            Button("Disconnect", role: .destructive) {
                store.disconnectKomoot()
            }
        }
    }

    @ViewBuilder
    private var signIn: some View {
        Section {
            TextField("Email", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)
                .textContentType(.password)
        } footer: {
            Text("Your password goes only to Komoot, once. The app keeps just the access key Komoot sends back, in the iPhone Keychain.")
        }
        if let message {
            Section {
                Text(message).foregroundStyle(.red)
            }
        }
        Section {
            Button {
                connect()
            } label: {
                HStack {
                    Text("Connect")
                    Spacer()
                    if isConnecting { ProgressView() }
                }
            }
            .disabled(email.isEmpty || password.isEmpty || isConnecting)
        }
    }

    private func connect() {
        isConnecting = true
        message = nil
        let login = email.trimmingCharacters(in: .whitespaces)
        let secret = password
        Task {
            do {
                try await store.connectKomoot(email: login, password: secret)
                password = ""
            } catch {
                message = error.localizedDescription
            }
            isConnecting = false
        }
    }
}

