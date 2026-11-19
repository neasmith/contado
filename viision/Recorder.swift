//
//  Recorder.swift
//  viision
//
//  Запись поездки прямо в приложении: Record — Stop.
//  Пока идёт запись, iOS отдаёт места и с выключенным экраном (в углу экрана — синяя метка).
//  Когда запись остановлена, приложение мест не получает вообще: фоновой слежки нет.
//  Каждая точка сразу дописывается в файл: если приложение упадёт или iOS его закроет,
//  запись продолжится при следующем запуске (iOS сама запускает приложение в фоне, пока запись идёт).
//  Готовая запись — обычный GPX и дальше идёт тем же путём, что импорт: куски, пропуски, названия, места.
//  Места никуда не отправляются, всё остаётся на телефоне.
//

import CoreLocation
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class RideRecorder {
    /// Одна запись на всё приложение: её подхватывают при запуске, ещё до экрана (viisionApp).
    static let shared = RideRecorder()

    private(set) var isRecording = false
    private(set) var startDate: Date?
    private(set) var line: [GeoPoint] = []       // записанное — для линии на карте
    private(set) var distance = 0.0              // метры
    private(set) var speed: Double?              // м/с — последняя скорость от GPS (nil — GPS её не знает)
    private(set) var lastFix: Date?              // когда пришла последняя точка
    private(set) var isDenied = false            // доступ к геопозиции выключили в настройках
    private(set) var isApproximate = false       // включено только «примерное» место — точек не будет

    @ObservationIgnored private var points: [TrackPoint] = []
    private let manager = CLLocationManager()     // только чтобы спросить разрешение и узнать, есть ли оно
    @ObservationIgnored private var background: CLBackgroundActivitySession?
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var file: FileHandle?

    /// Точки хуже этой точности (метры) не берём: первые секунды после старта, в помещении.
    private static let worstAccuracy = 50.0

    private init() {
        // Запись не закончена (приложение упало или iOS его закрыла) — продолжаем её.
        guard let saved = RecordingFile.load() else { return }
        startDate = saved.start
        points = saved.points
        line = saved.points.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }
        distance = RecordingFile.length(of: saved.points)
        lastFix = saved.points.last?.time
        file = RecordingFile.openForAppending()
        isRecording = true
        startUpdates()
    }

    /// Доступ к геопозиции не запрещён (ещё не спрашивали — тоже можно: спросим при старте).
    var canRecord: Bool {
        switch manager.authorizationStatus {
        case .denied, .restricted: false
        default: true
        }
    }

    /// Начать запись. false — доступ к геопозиции выключен в настройках.
    func start() -> Bool {
        guard !isRecording else { return true }
        guard canRecord else { return false }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        let now = Date()
        startDate = now
        points = []
        line = []
        distance = 0
        speed = nil
        lastFix = nil
        isDenied = false
        isApproximate = false
        file = RecordingFile.begin(at: now)
        isRecording = true
        startUpdates()
        return true
    }

    /// Время первой точки — по нему находится сохранённая поездка.
    var firstTime: Date? { points.first?.time }

    /// Остановить запись и собрать GPX во временной папке. nil — сохранять нечего (меньше двух точек).
    /// Сама запись (файл с точками) остаётся, пока не позовут clear(): если сохранить не выйдет, она не пропадёт.
    func finish() async throws -> URL? {
        stopUpdates()
        let points = self.points
        guard points.count >= 2, let start = startDate else { return nil }
        return try await Task.detached { try RecordingFile.writeGPX(points, start: start) }.value
    }

    /// Сохранить не вышло — пишем дальше, как будто Stop не нажимали.
    func resume() {
        guard isRecording, updates == nil else { return }
        startUpdates()
    }

    /// Забыть запись — и в памяти, и на диске (после сохранения или «Discard»).
    func clear() {
        stopUpdates()
        try? file?.close()
        file = nil
        RecordingFile.remove()
        isRecording = false
        startDate = nil
        points = []
        line = []
        distance = 0
        speed = nil
        lastFix = nil
        isDenied = false
        isApproximate = false
    }

    /// Открыть настройки приложения (разрешить геопозицию).
    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Места

    /// Места от iOS. Сессия фоновой работы — чтобы места шли и с выключенным экраном.
    /// Режим .fitness: велосипед, пешком; на остановках iOS сама приостанавливает GPS и бережёт батарею.
    private func startUpdates() {
        background = CLBackgroundActivitySession()
        updates?.cancel()
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    guard let self, self.isRecording, !Task.isCancelled else { return }
                    if let location = update.location {
                        self.isDenied = false
                        self.add(location)
                    } else {
                        // Мест нет: может быть, доступ выключили прямо во время записи.
                        self.isDenied = !self.canRecord
                    }
                }
            } catch {
                // Поток мест оборвался. Записанное не пропадает: Stop его сохранит.
            }
        }
    }

    private func stopUpdates() {
        updates?.cancel()
        updates = nil
        background?.invalidate()
        background = nil
    }

    private func add(_ location: CLLocation) {
        isApproximate = manager.accuracyAuthorization == .reducedAccuracy
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= Self.worstAccuracy else { return }
        // Старое место (iOS сначала может отдать последнее известное) и повторы — не берём.
        if let start = startDate, location.timestamp < start { return }
        if let last = points.last, location.timestamp <= last.time { return }

        let point = TrackPoint(latitude: location.coordinate.latitude,
                               longitude: location.coordinate.longitude,
                               elevation: location.verticalAccuracy > 0 ? location.altitude : nil,
                               time: location.timestamp)
        if let last = points.last {
            // Стоишь на месте — GPS «дрожит»: такие шаги к расстоянию не прибавляем.
            if location.speed < 0 || location.speed >= 0.5 {
                distance += last.distance(to: point)
            }
        }
        points.append(point)
        line.append(GeoPoint(latitude: point.latitude, longitude: point.longitude))
        speed = location.speed >= 0 ? location.speed : nil
        lastFix = location.timestamp
        if let file { RecordingFile.append(point, to: file) }
    }
}

/// Файл идущей записи: Application Support/recording.csv. Первая строка — «start,время»,
/// дальше по строке на точку: «время,широта,долгота,высота». Дописывается по точке;
/// недописанную последнюю строку (если приложение упало посреди записи) чтение пропускает.
nonisolated enum RecordingFile {
    /// Так подписаны наши GPX (creator). По подписи чтение знает, что это запись, а не маршрут.
    static let creator = "Contado"

    private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "recording.csv")
    }

    /// Новая запись: файл с временем начала. Возвращает файл, открытый для дописывания.
    static func begin(at start: Date) -> FileHandle? {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? Data("start,\(start.timeIntervalSince1970)\n".utf8).write(to: url, options: .atomic)
        return openForAppending()
    }

    static func openForAppending() -> FileHandle? {
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }

    static func append(_ point: TrackPoint, to handle: FileHandle) {
        let elevation = point.elevation.map { String($0) } ?? ""
        let line = "\(point.time.timeIntervalSince1970),\(point.latitude),\(point.longitude),\(elevation)\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }

    /// Незаконченная запись, если она есть.
    static func load() -> (start: Date, points: [TrackPoint])? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var start: Date?
        var points: [TrackPoint] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2, parts[0] == "start", let seconds = Double(parts[1]) {
                start = Date(timeIntervalSince1970: seconds)
            } else if parts.count == 4, let seconds = Double(parts[0]),
                      let latitude = Double(parts[1]), let longitude = Double(parts[2]) {
                points.append(TrackPoint(latitude: latitude, longitude: longitude, elevation: Double(parts[3]),
                                         time: Date(timeIntervalSince1970: seconds)))
            }
        }
        guard let start else { return nil }
        return (start, points)
    }

    static func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Длина записи в метрах.
    static func length(of points: [TrackPoint]) -> Double {
        var total = 0.0
        for i in points.indices.dropFirst() {
            total += points[i - 1].distance(to: points[i])
        }
        return total
    }

    /// GPX во временной папке: «Contado 2026-11-19 18.30.12.gpx». Имя файла станет номером поездки.
    static func writeGPX(_ points: [TrackPoint], start: Date) throws -> URL {
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var gpx = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        gpx += "<gpx version=\"1.1\" creator=\"\(creator)\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
        gpx += " <metadata><time>\(time.string(from: start))</time></metadata>\n"
        gpx += " <trk>\n  <trkseg>\n"
        gpx.reserveCapacity(gpx.utf8.count + points.count * 110)
        for point in points {
            gpx += "   <trkpt lat=\"\(String(format: "%.7f", point.latitude))\" lon=\"\(String(format: "%.7f", point.longitude))\">"
            if let elevation = point.elevation {
                gpx += "<ele>\(String(format: "%.1f", elevation))</ele>"
            }
            gpx += "<time>\(time.string(from: point.time))</time></trkpt>\n"
        }
        gpx += "  </trkseg>\n </trk>\n</gpx>\n"

        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = URL.temporaryDirectory.appending(path: "\(creator) \(name.string(from: start)).gpx")
        try Data(gpx.utf8).write(to: url, options: .atomic)
        return url
    }
}
