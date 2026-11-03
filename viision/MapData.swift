//
//  MapData.swift
//  viision
//
//  Данные карты с GitHub (репозиторий viision-data, вкладка Releases, выпуск «italy»).
//  Их раз в месяц сам собирает build_country.py из свежей выгрузки OpenStreetMap.
//    it-index.json         — общий файл страны: все области и длина улиц в каждой
//    it-comuni.vpkg        — упрощённые границы всех коммун (где ты был)
//    province-<номер>.vpkg — файл провинции: точные границы её коммун и улицы
//  Всё скачанное лежит в Documents/Maps.
//

import Foundation

// MARK: - Общий файл страны

nonisolated struct MapIndex: Codable, Sendable {
    let version: Int
    let country: String
    let name: String
    let date: String              // когда собраны данные — это и версия данных
    let comuniFile: String?       // файл с границами всех коммун (с версии 2)
    let comuniFileSize: Int?
    let areas: [IndexArea]
}

nonisolated struct IndexArea: Codable, Sendable {
    let id: Int64
    let name: String
    let level: Int
    let parentID: Int64?
    let total: Double             // м улиц внутри области
    let streets: Int              // улиц с названием
    let outline: [[[Double]]]?    // упрощённый контур (страна, регионы, провинции): кольца из [широта, долгота]
    let package: String?          // у провинций: имя файла с улицами
    let packageSize: Int?         // его размер, байты

    /// Область в виде, привычном остальному приложению. У коммун и кварталов контуров
    /// здесь нет — они берутся из файла коммун и файлов провинций.
    var region: Region {
        let rings = (outline ?? []).map { ring in
            ring.compactMap { pair in
                pair.count == 2 ? GeoPoint(latitude: pair[0], longitude: pair[1]) : nil
            }
        }
        return Region(id: id, name: name, level: level, parentID: parentID, rings: rings)
    }
}

// MARK: - Файлы и скачивание

nonisolated enum MapError: LocalizedError {
    case http(Int)
    case broken(String)
    case outdated

    var errorDescription: String? {
        switch self {
        case .http(let code): return "Download failed (error \(code)). Try again later."
        case .broken(let name): return "The file \(name) is damaged. Try again."
        case .outdated: return "The map data on GitHub is in an old format. Run the build in viision-data again."
        }
    }
}

nonisolated enum MapFiles {
    static let country = "it"
    static let baseURL = URL(string: "https://github.com/neasmith/viision-data/releases/download/italy/")!

    static var folder: URL { URL.documentsDirectory.appending(path: "Maps", directoryHint: .isDirectory) }
    static var indexName: String { "\(country)-index.json" }
    static func url(_ name: String) -> URL { folder.appending(path: name) }

    static func loadIndex() -> MapIndex? {
        guard let data = try? Data(contentsOf: url(indexName)) else { return nil }
        return try? JSONDecoder().decode(MapIndex.self, from: data)
    }

    /// Скачивает общий файл страны и сохраняет его. Возвращает сами данные.
    static func downloadIndex() async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: indexName))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MapError.http(code) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url(indexName), options: .atomic)
        return data
    }

    static func has(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url(name).path(percentEncoded: false))
    }

    /// Скачивает файл (.vpkg) во временное место, проверяет и кладёт в Documents/Maps.
    static func download(_ name: String) async throws {
        let (temporary, response) = try await URLSession.shared.download(from: baseURL.appending(path: name))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            try? FileManager.default.removeItem(at: temporary)
            throw MapError.http(code)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = url(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temporary, to: target)
        guard MapPackage(url: target) != nil else {
            try? FileManager.default.removeItem(at: target)
            throw MapError.broken(name)
        }
    }

    /// Удаляет из Documents/Maps всё, кроме нужных файлов: старые файлы регионов,
    /// файлы провинций городов, которые убрали из «Моих городов».
    static func removeAll(except keep: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

// MARK: - Файлы .vpkg

/// Формат VPKG:
///   «VPKG», версия UInt32, число записей UInt32
///   записи: вид UInt8 (0 — границы, 1 — улицы коммуны), номер Int64,
///           начало UInt64, размер в файле UInt32, размер после распаковки UInt32
///   дальше сами записи, каждая сжата (DEFLATE).
/// Файл не читается целиком: система подставляет нужные куски с диска по мере надобности.
nonisolated struct MapPackage: Sendable {
    nonisolated struct Entry: Sendable {
        let kind: UInt8
        let id: Int64
        let offset: Int
        let size: Int
        let rawSize: Int
    }

    static let magic: UInt32 = 0x474B_5056       // байты «V», «P», «K», «G»

    let data: Data
    let entries: [Entry]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        let parsed = data.withUnsafeBytes { bytes -> [Entry]? in
            var reader = ByteReader(bytes: bytes)
            guard reader.read(UInt32.self) == MapPackage.magic,
                  reader.read(UInt32.self) == 1,
                  let count = reader.read(UInt32.self) else { return nil }
            var list: [Entry] = []
            list.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let kind = reader.read(UInt8.self), let id = reader.read(Int64.self),
                      let offset = reader.read(UInt64.self), let size = reader.read(UInt32.self),
                      let rawSize = reader.read(UInt32.self) else { return nil }
                list.append(Entry(kind: kind, id: id, offset: Int(offset), size: Int(size), rawSize: Int(rawSize)))
            }
            return list
        }
        guard let parsed else { return nil }
        self.data = data
        self.entries = parsed
    }

    /// Границы: в файле провинции — точные границы её коммун и кварталов,
    /// в файле коммун — упрощённые границы всех коммун страны.
    func areas() -> [Region]? {
        guard let entry = entries.first(where: { $0.kind == 0 }), let raw = unpack(entry) else { return nil }
        return AreasCodec.decode(raw)
    }

    /// Улицы одной коммуны.
    func streets(comune id: Int64) -> [StreetWay]? {
        guard let entry = entries.first(where: { $0.kind == 1 && $0.id == id }),
              let raw = unpack(entry) else { return nil }
        return StreetsCodec.decode(raw)
    }

    private func unpack(_ entry: Entry) -> Data? {
        guard entry.offset >= 0, entry.offset + entry.size <= data.count else { return nil }
        let packed = data.subdata(in: entry.offset..<(entry.offset + entry.size))
        return try? (packed as NSData).decompressed(using: .zlib) as Data
    }
}

/// Границы в формате VARE:
///   «VARE», версия UInt32, число областей UInt32
///   каждая область: номер Int64, номер родителя Int64 (0 — нет), уровень UInt8,
///                   название (UInt16 длина + UTF-8), число колец UInt32,
///                   каждое кольцо: число точек UInt32, точки Int32 широта/долгота × 1 000 000
///                   (первая точка как есть, остальные — разницей от предыдущей).
nonisolated enum AreasCodec {
    static let magic: UInt32 = 0x4552_4156       // байты «V», «A», «R», «E»

    static func decode(_ data: Data) -> [Region]? {
        data.withUnsafeBytes { bytes -> [Region]? in
            var reader = ByteReader(bytes: bytes)
            guard reader.read(UInt32.self) == magic,
                  reader.read(UInt32.self) == 1,
                  let count = reader.read(UInt32.self) else { return nil }
            var result: [Region] = []
            result.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let id = reader.read(Int64.self),
                      let parent = reader.read(Int64.self),
                      let level = reader.read(UInt8.self),
                      let nameLength = reader.read(UInt16.self),
                      let name = reader.readString(length: Int(nameLength)),
                      let ringCount = reader.read(UInt32.self) else { return nil }
                var rings: [[GeoPoint]] = []
                rings.reserveCapacity(Int(ringCount))
                for _ in 0..<ringCount {
                    guard let pointCount = reader.read(UInt32.self) else { return nil }
                    var ring: [GeoPoint] = []
                    ring.reserveCapacity(Int(pointCount))
                    var lat: Int64 = 0
                    var lon: Int64 = 0
                    for _ in 0..<pointCount {
                        guard let dLat = reader.read(Int32.self), let dLon = reader.read(Int32.self) else { return nil }
                        lat += Int64(dLat)
                        lon += Int64(dLon)
                        ring.append(GeoPoint(latitude: Double(lat) / 1_000_000, longitude: Double(lon) / 1_000_000))
                    }
                    rings.append(ring)
                }
                result.append(Region(id: id, name: name, level: Int(level),
                                     parentID: parent == 0 ? nil : parent, rings: rings))
            }
            return result
        }
    }
}

// MARK: - Сборка всех областей

nonisolated enum MapLoader {
    /// Точность контуров из файлов провинций в памяти (м): для карты и подсчёта поездок хватает,
    /// а места занимают в разы меньше. Для процентов улиц берём точные контуры прямо из файла.
    static let shapeTolerance = 10.0

    /// Упрощённые границы всех коммун из файла коммун.
    static func comuni(file name: String) -> [Region]? {
        MapPackage(url: MapFiles.url(name))?.areas()
    }

    /// Границы коммун и кварталов скачанной провинции, упрощённые до 10 м.
    static func simplifiedAreas(package name: String) -> [Region]? {
        guard let package = MapPackage(url: MapFiles.url(name)), let areas = package.areas() else { return nil }
        return areas.map { area in
            Region(id: area.id, name: area.name, level: area.level, parentID: area.parentID,
                   rings: area.rings.map { LineSimplifier.simplify($0, tolerance: shapeTolerance) })
        }
    }

    /// Все области страны с контурами: страна, регионы и провинции — из общего файла,
    /// коммуны — из файла коммун (у скачанных провинций — точнее), кварталы — из файлов провинций.
    static func regions(index: MapIndex, comuni: [Region], packageAreas: [Int64: [Region]]) -> [Region] {
        var shapes: [Int64: [[GeoPoint]]] = [:]
        for area in comuni { shapes[area.id] = area.rings }
        for areas in packageAreas.values {
            for area in areas { shapes[area.id] = area.rings }
        }
        return index.areas.map { item in
            var region = item.region
            if let rings = shapes[item.id] {
                region = Region(id: region.id, name: region.name, level: region.level,
                                parentID: region.parentID, rings: rings)
            }
            return region
        }
    }
}
