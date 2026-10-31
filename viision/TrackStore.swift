//
//  TrackStore.swift
//  viision
//
//  Где лежат треки и как они туда попадают.
//  TrackFiles — работа с файлами (в фоне).
//  TrackStore — список треков, за которым следит экран.
//

import Foundation
import Observation

/// Работа с файлами. Всё тут медленное, поэтому вызывается в фоне.
nonisolated enum TrackFiles {
    /// Папка приложения с копиями GPX: …/Documents/Tracks.
    /// Переживает переустановку раз в 7 дней, пока приложение не удалено.
    static var folder: URL {
        URL.documentsDirectory.appending(path: "Tracks", directoryHint: .isDirectory)
    }

    /// При запуске: читаем всё, что уже лежит в папке.
    static func loadAll() -> (tracks: [Track], problems: [String]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var tracks: [Track] = []
        var problems: [String] = []
        for file in files where file.pathExtension.lowercased() == "gpx" {
            do {
                tracks.append(try GPXReader.read(file))
            } catch {
                problems.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (tracks, problems)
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

    func load() async {
        isBusy = true
        // Task.detached — «сделай в фоне», await — «дождись ответа, экран пусть живёт дальше».
        let result = await Task.detached { TrackFiles.loadAll() }.value
        tracks = result.tracks.sorted { $0.startDate > $1.startDate }   // новые сверху
        problems = result.problems
        isBusy = false
    }

    func importFiles(_ urls: [URL]) async {
        isBusy = true
        let known = Set(tracks.map(\.duplicateKey))
        let result = await Task.detached { TrackFiles.importFiles(urls, skipping: known) }.value
        tracks = (tracks + result.tracks).sorted { $0.startDate > $1.startDate }
        problems = result.problems
        isBusy = false
    }

    func delete(_ track: Track) {
        TrackFiles.delete(track)
        tracks.removeAll { $0.id == track.id }
    }
}
