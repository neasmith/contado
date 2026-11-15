//
//  ActivitiesPanel.swift
//  viision
//
//  Панель снизу: список активностей или календарь, а если поездка выбрана — её подробности.
//

import SwiftUI
import UniformTypeIdentifiers

struct ActivitiesPanel: View {
    @Environment(TrackStore.self) private var store
    @State private var showImporter = false
    @State private var showKomoot = false

    let selectedID: String?
    let focusedSegment: Int?
    let ridesHere: [String]?          // поездки под нажатием на карту (nil — обычный список)
    @Binding var gapsOnly: Bool       // в списке — только поездки с невосстановленными пропусками
    @Binding var showCalendar: Bool   // вместо списка — календарь (CalendarPanel.swift)
    @Binding var period: CalendarPeriod   // что выбрано в календаре
    let onSelect: (Track) -> Void     // нажали на поездку в списке
    let onBack: () -> Void            // «назад» из подробностей
    let onFocus: (Int) -> Void        // нажали на кусок в хронологии
    let onRestoreGap: (Int) -> Void   // «Restore» / «Edit» у куска «без GPS»
    let onRestoreAllGaps: () -> Void  // «Restore N GPS gaps»: все пропуски поездки подряд
    let onEditPart: (Int?) -> Void    // править часть поездки (кусок номер N или часть в середине)
    let onCloseRidesHere: () -> Void  // «назад» из списка «Rides here»

    var body: some View {
        Group {
            if let track = store.tracks.first(where: { $0.id == selectedID }) {
                TrackDetails(track: track, focusedSegment: focusedSegment, onBack: onBack, onFocus: onFocus,
                             onRestoreGap: onRestoreGap, onRestoreAllGaps: onRestoreAllGaps,
                             onEditPart: onEditPart)
            } else if let ids = ridesHere {
                ridesHereList(ids)
            } else if showCalendar {
                CalendarPanel(period: $period, onOpenRide: onSelect, onClose: { showCalendar = false })
            } else {
                activityList
            }
        }
        // У GPX нет системного типа файла, поэтому разрешаем выбрать любой,
        // а расширение и содержимое проверяет TrackFiles.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await store.importFiles(urls) }
            case .failure(let error):
                store.problems = [error.localizedDescription]
            }
        }
        .sheet(isPresented: $showKomoot) {
            KomootSheet()
                .environment(store)
        }
    }

    /// Поездки, которые проходят там, куда нажали на карте. Новые сверху.
    private func ridesHereList(_ ids: [String]) -> some View {
        let rides = store.tracks.filter { ids.contains($0.id) }   // tracks уже от новых к старым
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    onCloseRidesHere()
                } label: {
                    Label("All activities", systemImage: "chevron.left")
                        .font(.subheadline)
                }
                Text("Rides here").font(.title2.bold())
                Text("\(rides.count) \(rides.count == 1 ? "activity passes" : "activities pass") through this spot")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            List(rides) { track in
                Button {
                    onSelect(track)
                } label: {
                    TrackRow(track: track, name: store.name(of: track))
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    /// Сколько всего поездок и километров: «62 activities · 3,412 km».
    private var totals: String {
        let count = store.tracks.count
        let km = store.tracks.reduce(0.0) { $0 + $1.distance } / 1000
        let distance = km.formatted(.number.precision(.fractionLength(0)))
        return "\(count) \(count == 1 ? "activity" : "activities") · \(distance) km"
    }

    /// Поездки с невосстановленными пропусками.
    private var ridesWithGaps: [Track] {
        store.tracks.filter { !$0.openGaps.isEmpty }
    }

    private var activityList: some View {
        let withGaps = ridesWithGaps
        // Фильтр сам выключается, когда пропусков не осталось.
        let filtered = gapsOnly && !withGaps.isEmpty
        let shown = filtered ? withGaps : store.tracks
        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Activities")
                        .font(.title2.bold())
                    if !store.tracks.isEmpty {
                        Text(totals)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if store.isBusy || store.isSyncing { ProgressView() }
                // Календарь: поездки и итоги по месяцам и годам.
                Button {
                    showCalendar = true
                } label: {
                    Image(systemName: "calendar")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                // Komoot: подключить или синхронизировать.
                Button {
                    showKomoot = true
                } label: {
                    Image(systemName: store.komoot == nil ? "link" : "arrow.triangle.2.circlepath")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            List {
                ForEach(store.problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                // Где ещё есть пропуски: одним нажатием — только такие поездки, и обратно.
                if !withGaps.isEmpty {
                    Button {
                        gapsOnly = !filtered
                    } label: {
                        Label(filtered ? "Show all activities" : gapsTitle(withGaps.count),
                              systemImage: filtered ? "list.bullet" : "antenna.radiowaves.left.and.right.slash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(shown) { track in
                    Button {
                        onSelect(track)
                    } label: {
                        TrackRow(track: track, name: store.name(of: track))
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { rows in
                    let doomed = rows.map { shown[$0] }   // сначала запоминаем, потом удаляем
                    doomed.forEach { store.delete($0) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // Потянуть список вниз — забрать новые поездки из Komoot.
            .refreshable { await store.syncKomoot(force: true) }
            .overlay {
                if store.tracks.isEmpty && !store.isBusy {
                    ContentUnavailableView(
                        "No activities yet",
                        systemImage: "map",
                        description: Text("Connect Komoot, or tap + and pick GPX files from Komoot or Strava.")
                    )
                }
            }
        }
    }
}

/// «12 rides with GPS gaps».
private func gapsTitle(_ rides: Int) -> String {
    rides == 1 ? "1 ride with GPS gaps" : "\(rides) rides with GPS gaps"
}

/// Окно Komoot: вход, а после входа — кто подключён, последняя синхронизация, «Sync now» и «Disconnect».
struct KomootSheet: View {
    @Environment(TrackStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                if let account = store.komoot {
                    connected(account)
                } else {
                    signIn
                }
            }
            .navigationTitle("Komoot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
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

/// Одна строка списка.
struct TrackRow: View {
    let track: Track
    let name: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(track.startDate.formatted(date: .abbreviated, time: .shortened)) · \(track.activityType ?? "unknown")")
            Text(track.ascent > 0
                 ? "\(String(format: "%.1f km", track.distance / 1000)) · \(duration) · ↑ \(Fmt.elevation(track.ascent))"
                 : "\(String(format: "%.1f km", track.distance / 1000)) · \(duration)")
            let gaps = track.openGaps.count
            if gaps > 0 {
                Label(gaps == 1 ? "1 GPS gap" : "\(gaps) GPS gaps",
                      systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())   // нажимается вся строка, а не только текст
    }

    /// Время от первой до последней точки, вместе с остановками.
    private var duration: String {
        Duration.seconds(track.duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
