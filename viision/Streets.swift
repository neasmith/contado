//
//  Streets.swift
//  viision
//
//  Улицы коммун. Файлы лежат внутри приложения (папка OSM) в двоичном виде,
//  их готовит скрипт tools/make_osm_data.py из выгрузки OpenStreetMap. Здесь — только чтение.
//

import Foundation

/// Одна линия улицы или дорожки — только то, что нам нужно.
nonisolated struct StreetWay: Sendable {
    let id: Int64            // номер линии (way) в OSM
    let name: String?        // название улицы; у дорожек в парках его часто нет
    let kind: String         // тип из тега highway: residential, footway…
    let coords: [Double]     // широта, долгота, широта, долгота…

    /// Типы дорог. В файле хранится номер в этом списке, поэтому порядок менять нельзя:
    /// он должен совпадать со списком KINDS в скрипте.
    static let kinds = [
        "residential", "living_street", "pedestrian", "unclassified", "road",
        "tertiary", "tertiary_link", "secondary", "secondary_link", "primary", "primary_link",
        "service", "footway", "cycleway", "path", "track",
    ]
}

/// Файлы streets-<номер коммуны>.bin внутри приложения.
///
/// Как устроен файл (все числа — младший байт первым):
///   «VSTR» — метка формата, 4 байта
///   версия UInt32, число названий UInt32
///   названия: длина UInt16 и сами буквы (UTF-8)
///   число линий UInt32
///   каждая линия: номер Int64, номер названия Int32 (−1 — без названия),
///                 тип UInt8, число точек UInt32,
///                 точки: широта Int32, долгота Int32 (градусы × 1 000 000)
nonisolated enum StreetsFile {
    static let magic: UInt32 = 0x5254_5356       // байты «V», «S», «T», «R»
    static let version: UInt32 = 1
    /// Какие данные лежат в приложении. Поменяли файлы — меняем и это:
    /// тогда посчитанные раньше проценты пересчитаются.
    static let dataVersion = "bologna-2026-11-02"

    static func url(for id: Int64) -> URL? {
        let name = "streets-\(id)"
        return Bundle.main.url(forResource: name, withExtension: "bin")
            ?? Bundle.main.url(forResource: name, withExtension: "bin", subdirectory: "OSM")
    }

    static func load(_ id: Int64) -> [StreetWay]? {
        guard let file = url(for: id), let data = try? Data(contentsOf: file) else { return nil }
        return decode(data)
    }

    /// Читаем файл по порядку: метка, версия, названия, линии. nil — файл чужой или битый.
    static func decode(_ data: Data) -> [StreetWay]? {
        data.withUnsafeBytes { bytes -> [StreetWay]? in
            var reader = ByteReader(bytes: bytes)
            guard reader.read(UInt32.self) == magic,
                  reader.read(UInt32.self) == version,
                  let nameCount = reader.read(UInt32.self) else { return nil }

            var names: [String] = []
            names.reserveCapacity(Int(nameCount))
            for _ in 0..<nameCount {
                guard let length = reader.read(UInt16.self),
                      let name = reader.readString(length: Int(length)) else { return nil }
                names.append(name)
            }

            guard let wayCount = reader.read(UInt32.self) else { return nil }
            var ways: [StreetWay] = []
            ways.reserveCapacity(Int(wayCount))
            for _ in 0..<wayCount {
                guard let id = reader.read(Int64.self),
                      let nameIndex = reader.read(Int32.self),
                      let kind = reader.read(UInt8.self),
                      let pointCount = reader.read(UInt32.self) else { return nil }
                var coords: [Double] = []
                coords.reserveCapacity(Int(pointCount) * 2)
                for _ in 0..<(Int(pointCount) * 2) {
                    guard let value = reader.read(Int32.self) else { return nil }
                    coords.append(Double(value) / 1_000_000)   // миллионные доли градуса → градусы
                }
                let name = nameIndex >= 0 && Int(nameIndex) < names.count ? names[Int(nameIndex)] : nil
                let kindName = Int(kind) < StreetWay.kinds.count ? StreetWay.kinds[Int(kind)] : "unknown"
                ways.append(StreetWay(id: id, name: name, kind: kindName, coords: coords))
            }
            return ways
        }
    }
}

/// Читает числа из байтов подряд и сдвигается дальше. nil — файл кончился раньше времени.
nonisolated struct ByteReader {
    let bytes: UnsafeRawBufferPointer
    var offset = 0

    mutating func read<T: FixedWidthInteger>(_ type: T.Type) -> T? {
        let size = MemoryLayout<T>.size
        guard offset + size <= bytes.count else { return nil }
        // Числа в файле стоят вплотную, без выравнивания, поэтому loadUnaligned.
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
