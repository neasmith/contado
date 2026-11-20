//
//  TrackCache.swift
//  Contado
//
//  Быстрая копия поездки. GPX — текст, и разбирать его при каждом запуске долго.
//  Поэтому, прочитав GPX один раз, сохраняем точки, название и вид спорта в двоичном виде
//  (Library/Caches/Tracks/<имя файла>.vtrk). При следующих запусках читаем копию —
//  в разы быстрее. GPX остаётся первоисточником: если он поменялся (другой размер или
//  время изменения), копия не годится и GPX читается заново. Папку Caches iOS может
//  очистить сама — тогда копии просто создадутся снова.
//
//  Формат VTRK (все числа — младший байт первым):
//    «VTRK», версия UInt32
//    размер GPX UInt64, время изменения GPX Double (секунды с 1970)
//    название: длина UInt16 + UTF-8
//    вид спорта: длина UInt16 + UTF-8 (0xFFFF — нет)
//    число точек UInt32
//    точки: широта Double, долгота Double, высота Float32 (NaN — нет), время Double
//

import Foundation

nonisolated enum TrackCache {
    static let magic: UInt32 = 0x4B52_5456       // байты «V», «T», «R», «K»
    static let version: UInt32 = 1

    static var folder: URL {
        URL.cachesDirectory.appending(path: "Tracks", directoryHint: .isDirectory)
    }

    static func url(for gpx: URL) -> URL {
        folder.appending(path: gpx.lastPathComponent + ".vtrk")
    }

    /// Поездка из быстрой копии, если она есть и GPX с тех пор не менялся.
    /// Иначе — из GPX, и копия сразу записывается.
    static func read(_ gpx: URL) throws -> Track {
        let stamp = Stamp(of: gpx)
        if let stamp, let track = load(gpx, stamp: stamp) { return track }
        let track = try GPXReader.read(gpx)
        if let stamp { save(track, stamp: stamp) }
        return track
    }

    /// Записать копию для только что прочитанной поездки (после импорта).
    static func save(_ track: Track) {
        guard let stamp = Stamp(of: track.fileURL) else { return }
        save(track, stamp: stamp)
    }

    static func remove(for gpx: URL) {
        try? FileManager.default.removeItem(at: url(for: gpx))
    }

    // MARK: - Как узнать, что GPX не менялся

    nonisolated struct Stamp: Equatable, Sendable {
        let size: UInt64
        let modified: Double

        init(size: UInt64, modified: Double) {
            self.size = size
            self.modified = modified
        }

        init?(of file: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)),
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let date = attributes[.modificationDate] as? Date else { return nil }
            self.init(size: size, modified: date.timeIntervalSince1970)
        }
    }

    // MARK: - Запись

    private static func save(_ track: Track, stamp: Stamp) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64 + track.originalPoints.count * 28)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        func putText(_ text: String?) {
            guard let text else {
                put(UInt16.max)
                return
            }
            let utf8 = Array(text.utf8.prefix(Int(UInt16.max) - 1))
            put(UInt16(utf8.count))
            bytes.append(contentsOf: utf8)
        }

        put(magic)
        put(version)
        put(stamp.size)
        put(stamp.modified.bitPattern)
        putText(track.name)
        putText(track.activityType)
        // Всегда точки файла целиком: правки накладываются после чтения.
        put(UInt32(track.originalPoints.count))
        for point in track.originalPoints {
            put(point.latitude.bitPattern)
            put(point.longitude.bitPattern)
            put(Float(point.elevation ?? .nan).bitPattern)
            put(point.time.timeIntervalSince1970.bitPattern)
        }

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(bytes).write(to: url(for: track.fileURL), options: .atomic)
    }

    // MARK: - Чтение

    private static func load(_ gpx: URL, stamp: Stamp) -> Track? {
        guard let data = try? Data(contentsOf: url(for: gpx)) else { return nil }
        let parsed = data.withUnsafeBytes { raw -> (name: String, type: String?, points: [TrackPoint])? in
            var reader = ByteReader(bytes: raw)
            guard reader.read(UInt32.self) == magic,
                  reader.read(UInt32.self) == version,
                  let size = reader.read(UInt64.self),
                  let modified = reader.read(UInt64.self).map(Double.init(bitPattern:)),
                  Stamp(size: size, modified: modified) == stamp,
                  let name = readText(&reader) ?? nil,
                  let type = readText(&reader),
                  let count = reader.read(UInt32.self) else { return nil }
            var points: [TrackPoint] = []
            points.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let lat = reader.read(UInt64.self), let lon = reader.read(UInt64.self),
                      let ele = reader.read(UInt32.self), let time = reader.read(UInt64.self) else { return nil }
                let elevation = Float(bitPattern: ele)
                points.append(TrackPoint(latitude: Double(bitPattern: lat),
                                         longitude: Double(bitPattern: lon),
                                         elevation: elevation.isNaN ? nil : Double(elevation),
                                         time: Date(timeIntervalSince1970: Double(bitPattern: time))))
            }
            return (name: name, type: type, points: points)
        }
        guard let parsed, !parsed.points.isEmpty else { return nil }
        return Track(fileURL: gpx, name: parsed.name, activityType: parsed.type, points: parsed.points)
    }

    /// Строка с длиной впереди. nil — данные испорчены; .some(nil) — строки нет (длина 0xFFFF).
    private static func readText(_ reader: inout ByteReader) -> String?? {
        guard let length = reader.read(UInt16.self) else { return nil }
        if length == UInt16.max { return .some(nil) }
        guard let text = reader.readString(length: Int(length)) else { return nil }
        return .some(text)
    }
}
