//
//  MapData.swift
//  viision
//
//  Карты стран с GitHub (репозиторий viision-data, вкладка Releases, выпуск «maps»).
//  Их раз в месяц сам собирает build_country.py из свежих выгрузок OpenStreetMap.
//    catalog.json          — список стран: название, размер, сколько коммун, грубый контур
//    <код>-index.json      — общий файл страны: все её области и контуры регионов и провинций
//    <код>-comuni.vpkg     — упрощённые границы всех коммун страны (где ты был)
//  Человек сам выбирает, какие страны скачать. Скачанное лежит в Documents/Maps:
//  страна скачана, если там есть оба её файла.
//

import Foundation

// MARK: - Общий файл страны

nonisolated struct MapIndex: Codable, Sendable {
    let version: Int
    let country: String           // код страны: «IT»
    let name: String              // название по-английски (у версии 2 — как в OSM)
    let date: String              // когда собраны данные — это и версия данных
    let comuniFile: String?       // файл с границами всех коммун (с версии 2)
    let comuniFileSize: Int?
    let box: [Double]?            // основная часть страны, для камеры: мин. широта, мин. долгота, макс., макс. (с версии 3)
    let levels: [LevelName]?      // как называть регионы и провинции этой страны (с версии 3)
    let areas: [IndexArea]

    /// Название страны по-английски. У старых файлов (версия 2) в файле — местное («Italia»).
    var englishName: String {
        version >= 3 ? name : (Locale(identifier: "en").localizedString(forRegionCode: country) ?? name)
    }

    /// Как называть области уровня 4 и 6. У старых файлов — как у Италии.
    var levelNames: [LevelName] {
        levels ?? [LevelName(level: 4, one: "Region", many: "Regions", prefix: nil),
                   LevelName(level: 6, one: "Province", many: "Provinces", prefix: country == "IT")]
    }

    var cameraBox: GeoBox? {
        guard let box, box.count == 4 else { return nil }
        return GeoBox(around: [GeoPoint(latitude: box[0], longitude: box[1]),
                               GeoPoint(latitude: box[2], longitude: box[3])])
    }
}

/// «Region / Regions», «Department / Departments»… prefix — писать «Province of Bologna».
nonisolated struct LevelName: Codable, Sendable {
    let level: Int
    let one: String
    let many: String
    let prefix: Bool?
}

nonisolated struct IndexArea: Codable, Sendable {
    let id: Int64
    let name: String
    let level: Int
    let parentID: Int64?
    let outline: [[[Double]]]?    // упрощённый контур (страна, регионы, провинции): кольца из [широта, долгота]

    /// Область в виде, привычном остальному приложению. У коммун контуров
    /// здесь нет — они берутся из файла коммун.
    var region: Region {
        Region(id: id, name: name, level: level, parentID: parentID, rings: Rings.decode(outline))
    }
}

nonisolated enum Rings {
    /// Кольца из [широта, долгота] → точки.
    static func decode(_ rings: [[[Double]]]?) -> [[GeoPoint]] {
        (rings ?? []).map { ring in
            ring.compactMap { pair in
                pair.count == 2 ? GeoPoint(latitude: pair[0], longitude: pair[1]) : nil
            }
        }
    }
}

// MARK: - Список стран

nonisolated struct CountryCatalog: Codable, Sendable {
    let version: Int
    let date: String
    let countries: [CatalogCountry]
}

nonisolated struct CatalogCountry: Codable, Sendable, Identifiable {
    let code: String              // «IT»
    let name: String              // «Italy»
    let date: String              // когда собраны данные
    let files: [String]
    let size: Int                 // байт всего
    let municipalities: Int
    let box: [Double]
    let outline: [[[Double]]]     // грубый контур (~2 км): по нему видно, в каких странах твои поездки

    var id: String { code }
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
    static let baseURL = URL(string: "https://github.com/neasmith/viision-data/releases/download/maps/")!
    static let catalogName = "catalog.json"

    static var folder: URL { URL.documentsDirectory.appending(path: "Maps", directoryHint: .isDirectory) }
    static func url(_ name: String) -> URL { folder.appending(path: name) }
    static func indexName(_ code: String) -> String { "\(code.lowercased())-index.json" }
    static func comuniName(_ code: String) -> String { "\(code.lowercased())-comuni.vpkg" }

    /// Скачанные страны (коды, «IT»): у кого есть и общий файл, и файл коммун.
    static func installed() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let present = Set(names)
        return names
            .filter { $0.hasSuffix("-index.json") }
            .map { String($0.dropLast("-index.json".count)).uppercased() }
            .filter { present.contains(comuniName($0)) }
            .sorted()
    }

    static func loadIndex(_ code: String) -> MapIndex? {
        guard let data = try? Data(contentsOf: url(indexName(code))) else { return nil }
        return try? JSONDecoder().decode(MapIndex.self, from: data)
    }

    /// Скачать страну. Сначала файл коммун, потом общий файл: общий файл на телефоне —
    /// знак, что страна скачана целиком (оборвалось посередине — страны просто нет).
    static func install(_ code: String) async throws -> MapIndex {
        let data = try await fetch(indexName(code))
        let index = try JSONDecoder().decode(MapIndex.self, from: data)
        guard let comuni = index.comuniFile else { throw MapError.outdated }
        try await download(comuni)
        try data.write(to: url(indexName(code)), options: .atomic)
        return index
    }

    /// Удалить страну с телефона.
    static func remove(_ code: String) {
        try? FileManager.default.removeItem(at: url(indexName(code)))
        try? FileManager.default.removeItem(at: url(comuniName(code)))
    }

    // Список стран лежит в Caches: без сети показываем последний скачанный.
    private static var catalogCache: URL { URL.cachesDirectory.appending(path: catalogName) }

    static func savedCatalog() -> CountryCatalog? {
        guard let data = try? Data(contentsOf: catalogCache) else { return nil }
        return try? JSONDecoder().decode(CountryCatalog.self, from: data)
    }

    static func downloadCatalog() async throws -> CountryCatalog {
        let data = try await fetch(catalogName)
        let catalog = try JSONDecoder().decode(CountryCatalog.self, from: data)
        try? data.write(to: catalogCache, options: .atomic)
        return catalog
    }

    /// Небольшой файл целиком в память.
    private static func fetch(_ name: String) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: name))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MapError.http(code) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return data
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

    /// Удаляет из Documents/Maps всё, кроме нужных файлов: старые файлы регионов и провинций.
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

    /// Границы: в файле коммун — упрощённые границы всех коммун страны.
    func areas() -> [Region]? {
        guard let entry = entries.first(where: { $0.kind == 0 }), let raw = unpack(entry) else { return nil }
        return AreasCodec.decode(raw)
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
    /// Упрощённые границы всех коммун из файла коммун.
    static func comuni(file name: String) -> [Region]? {
        MapPackage(url: MapFiles.url(name))?.areas()
    }

    /// Все области страны с контурами: страна, регионы и провинции — из общего файла,
    /// коммуны — из файла коммун (пока он не загружен — коммуны без границ).
    /// Страна называется по-английски, кварталы (были в файлах версии 2) не нужны.
    static func regions(index: MapIndex, comuni: [Region]) -> [Region] {
        var shapes: [Int64: [[GeoPoint]]] = [:]
        for area in comuni { shapes[area.id] = area.rings }
        return index.areas.compactMap { item in
            guard item.level <= 8 else { return nil }
            let region = item.region
            return Region(id: region.id, name: item.level == 2 ? index.englishName : region.name,
                          level: region.level, parentID: region.parentID,
                          rings: shapes[item.id] ?? region.rings)
        }
    }
}

/// Читает числа из байтов подряд и сдвигается дальше. nil — данные кончились раньше времени.
nonisolated struct ByteReader {
    let bytes: UnsafeRawBufferPointer
    var offset = 0

    mutating func read<T: FixedWidthInteger>(_ type: T.Type) -> T? {
        let size = MemoryLayout<T>.size
        guard offset + size <= bytes.count else { return nil }
        // Числа стоят вплотную, без выравнивания, поэтому loadUnaligned.
        let value = bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
        offset += size
        return T(littleEndian: value)
    }

    mutating func readString(length: Int) -> String? {
        guard offset + length <= bytes.count else { return nil }
        let text = String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
        offset += length
        return text
    }
}
