//
//  TrackStore.swift
//  viision
//
//  Где лежат треки и как они туда попадают.
//  TrackFiles — работа с файлами (в фоне).
//  TrackStore — список треков, за которым следит экран.
//  Новые поездки приходят тремя путями: при запуске (файлы с телефона), импорт GPX вручную
//  и синхронизация с Komoot (KomootSync.swift) — при запуске, при возвращении в приложение
//  и когда тянешь список вниз.
//

import Foundation
import Observation
import UIKit

/// Работа с файлами. Всё тут медленное, поэтому вызывается в фоне.
nonisolated enum TrackFiles {
    /// Папка приложения с копиями GPX: …/Documents/Tracks.
    /// Переживает переустановку раз в 7 дней, пока приложение не удалено.
    static var folder: URL {
        URL.documentsDirectory.appending(path: "Tracks", directoryHint: .isDirectory)
    }

    /// Все GPX в нашей папке.
    static func gpxFiles() -> [URL] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "gpx" }
    }

    /// Импорт: копируем файл к себе, читаем, отсекаем копии уже загруженных.
    static func importFiles(_ urls: [URL], skipping knownKeys: Set<String>) -> (tracks: [Track], problems: [String]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var tracks: [Track] = []
        var problems: [String] = []
        var keys = knownKeys

        for url in urls {
            let fileName = url.lastPathComponent
            guard url.pathExtension.lowercased() == "gpx" else {
                problems.append("\(fileName): not a .gpx file")
                continue
            }
            // Файл из «Файлов» чужой: доступ к нему надо явно открыть, а в конце закрыть.
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

            let copy = freeURL(for: fileName)
            do {
                try FileManager.default.copyItem(at: url, to: copy)
                let track = try GPXReader.read(copy)
                guard !keys.contains(track.duplicateKey) else {
                    try? FileManager.default.removeItem(at: copy)
                    problems.append("\(fileName): already imported")
                    continue
                }
                keys.insert(track.duplicateKey)
                TrackCache.save(track)              // быстрая копия — чтобы следующий запуск не читал GPX
                tracks.append(track)
            } catch {
                try? FileManager.default.removeItem(at: copy)   // плохой файл у себя не оставляем
                problems.append("\(fileName): \(error.localizedDescription)")
            }
        }
        return (tracks, problems)
    }

    static func delete(_ track: Track) {
        try? FileManager.default.removeItem(at: track.fileURL)
        TrackCache.remove(for: track.fileURL)
    }

    /// Имя для копии: если такое уже занято, добавляем « 2», « 3»…
    private static func freeURL(for fileName: String) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = folder.appending(path: fileName)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(path: "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }
}

/// Список треков для экрана. Когда он меняется, экран перерисовывается сам (@Observable).
@MainActor
@Observable
final class TrackStore {
    private(set) var tracks: [Track] = []
    private(set) var isBusy = false
    var problems: [String] = []   // что не получилось в последний раз
    var names = NamesFile.load()        // названия поездок (TrackNames.swift)
    var isNaming = false                // идёт ли сейчас подбор названий
    var namingTried: Set<String> = []   // кого уже пробовали назвать в этот запуск
    /// Восстановленные пропуски: номер поездки → куски (GapRestore.swift).
    private(set) var restored = RestoredFile.load()
    /// Правки поездок: номер поездки → правки (RideEdits.swift).
    private(set) var edits = EditsFile.load()
    /// Растёт при каждом изменении восстановленного или правок — по нему карта и Places понимают,
    /// что пора обновиться.
    private(set) var restoredVersion = 0

    /// Подключённый Komoot (nil — не подключён).
    private(set) var komoot: KomootAccount? = KomootKeychain.load()
    private(set) var isSyncing = false
    private(set) var lastKomootSync: Date? = KomootState.load().lastSync
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    init() {
        // Вернулись в приложение — забираем новые поездки из Komoot.
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.syncKomoot() }
        }
    }

    /// При запуске: читаем все поездки параллельно — из быстрых копий (TrackCache), а если копии
    /// нет или GPX поменялся — из GPX. Показываем все разом, когда готовы: карта рисует их один раз.
    func load() async {
        isBusy = true
        tracks = []
        problems = []
        let started = Date()

        var loaded: [Track] = []
        var failed: [String] = []
        let rideEdits = edits.rides
        await withTaskGroup(of: (String, Result<Track, any Error>).self) { group in
            // Каждый файл — отдельная задача. Задачи выполняются одновременно на разных ядрах.
            // Правки накладываются там же, в фоне.
            for file in TrackFiles.gpxFiles() {
                group.addTask {
                    let name = file.lastPathComponent
                    return (name, Result { try TrackCache.read(file).edited(rideEdits[name]) })
                }
            }
            for await (fileName, result) in group {
                switch result {
                case .success(let track):
                    loaded.append(track)
                case .failure(let error):
                    failed.append("\(fileName): \(error.localizedDescription)")
                }
            }
        }

        // Новые сверху; восстановленные пропуски — сразу на месте.
        tracks = loaded.sorted { $0.startDate > $1.startDate }.map { $0.applying(restored.rides[$0.id] ?? []) }
        problems = failed
        isBusy = false
        // Видно в консоли Xcode, когда приложение запущено из Xcode.
        print("Loaded \(tracks.count) tracks in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        await syncKomoot(force: true)
        await nameMissingTracks()
    }

    func importFiles(_ urls: [URL]) async {
        isBusy = true
        let known = Set(tracks.map(\.duplicateKey))
        let result = await Task.detached { TrackFiles.importFiles(urls, skipping: known) }.value
        let added = result.tracks.map { $0.applying(restored.rides[$0.id] ?? []) }
        tracks = (tracks + added).sorted { $0.startDate > $1.startDate }
        problems = result.problems
        isBusy = false
        await nameMissingTracks()
    }

    func delete(_ track: Track) {
        TrackFiles.delete(track)
        tracks.removeAll { $0.id == track.id }
        if restored.rides.removeValue(forKey: track.id) != nil {
            restored.save()
            restoredVersion += 1
        }
        if edits.rides.removeValue(forKey: track.id) != nil {
            edits.save()
        }
    }

    // MARK: - Правки поездки

    /// Новые правки поездки (пустые — поездка снова как записана). Поездка собирается заново в фоне,
    /// восстановленные пропуски накладываются снова (те, чьи пропуски остались).
    func setEdits(_ new: RideEdits, for id: String) async {
        edits.rides[id] = new.isEmpty ? nil : new
        edits.save()
        guard let track = tracks.first(where: { $0.id == id }) else { return }
        let rebuilt = await Task.detached { track.edited(new) }.value
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[index] = rebuilt.applying(restored.rides[id] ?? [])
        restoredVersion += 1
    }

    // MARK: - Восстановленные пропуски

    /// Сохранить восстановленный путь для пропуска (заменяет прежний для того же пропуска).
    func saveRestoration(_ gap: RestoredGap, for track: Track) {
        var list = restored.rides[track.id] ?? []
        list.removeAll { $0.start == gap.start && $0.end == gap.end }
        list.append(gap)
        restored.rides[track.id] = list
        restored.save()
        reapplyRestorations(to: track.id)
    }

    /// Убрать восстановленный путь пропуска номер index — поездка снова показывает пропуск прямой.
    func removeRestoration(of index: Int, in track: Track) {
        guard let gap = track.restoration(of: index) else { return }
        var list = restored.rides[track.id] ?? []
        list.removeAll { $0.start == gap.start && $0.end == gap.end }
        restored.rides[track.id] = list.isEmpty ? nil : list
        restored.save()
        reapplyRestorations(to: track.id)
    }

    private func reapplyRestorations(to id: String) {
        if let index = tracks.firstIndex(where: { $0.id == id }) {
            tracks[index] = tracks[index].applying(restored.rides[id] ?? [])
        }
        restoredVersion += 1
    }

    // MARK: - Komoot

    /// Вход в Komoot. Пароль уходит только в Komoot, обратно приходит ключ — его и храним.
    func connectKomoot(email: String, password: String) async throws {
        let account = try await KomootClient.login(email: email, password: password)
        KomootKeychain.save(account)
        komoot = account
        Task { await syncKomoot(force: true) }
    }

    /// Отключить Komoot. Список уже забранных поездок остаётся: при новом входе они не скачаются заново.
    func disconnectKomoot() {
        KomootKeychain.delete()
        komoot = nil
    }

    /// Забрать новые записанные поездки. Без force — не чаще раза в 2 минуты
    /// (iOS сообщает о возвращении в приложение и после мелочей вроде пункта управления).
    func syncKomoot(force: Bool = false) async {
        guard let account = komoot, !isSyncing, !isBusy else { return }
        if !force, let last = lastKomootSync, Date().timeIntervalSince(last) < 120 { return }
        isSyncing = true
        defer { isSyncing = false }

        let existing = tracks.map { (file: $0.id, start: $0.startDate) }
        // Сеть и сборка файлов — в фоне, чтобы не дёргать экран.
        let result = await Task.detached { await KomootSync.download(account: account, existing: existing) }.value
        if !result.files.isEmpty {
            await importFiles(result.files)
            for file in result.files { try? FileManager.default.removeItem(at: file) }
        }
        lastKomootSync = KomootState.load().lastSync
        if result.needsLogin {
            disconnectKomoot()
            problems.append("Komoot: sign in again — tap the Komoot button.")
        } else if let error = result.error {
            problems.append("Komoot: \(error)")
        }
        print("Komoot: \(result.files.count) new tours")
    }
}
