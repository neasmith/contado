//
//  Streets.swift
//  viision
//
//  Улицы коммуны в двоичном формате VSTR. Файлы готовит build_country.py
//  в репозитории viision-data; приложение получает их внутри файла региона (MapData.swift).
//

import Foundation

/// Одна линия улицы или дорожки — только то, что нам нужно.
nonisolated struct StreetWay: Sendable {
    let id: Int64            // номер линии (way) в OSM
    let name: String?        // название улицы; у дорожек в парках его часто нет
    let kind: String         // тип из тега highway: residential, footway…
    let coords: [Double]     // широта, долгота, широта, долгота…

    /// Типы дорог. В файле хранится номер в этом списке, поэтому порядок менять нельзя:
    /// он должен совпадать со списком KINDS в build_country.py.
    static let kinds = [
        "residential", "living_street", "pedestrian", "unclassified", "road",
        "tertiary", "tertiary_link", "secondary", "secondary_link", "primary", "primary_link",
        "service", "footway", "cycleway", "path", "track",
    ]
}

/// Чтение улиц коммуны.
///
/// Как устроены данные (все числа — младший байт первым):
///   «VSTR» — метка формата, 4 байта
///   версия UInt32, число названий UInt32
///   названия: длина UInt16 и сами буквы (UTF-8)
///   число линий UInt32
///   каждая линия: номер Int64, номер названия Int32 (−1 — без названия),
///                 тип UInt8, число точек UInt32,
///                 точки: широта Int32, долгота Int32 (градусы × 1 000 000).
///   В версии 2 первая точка записана как есть, а остальные — разницей от предыдущей:
///   так данные сжимаются в 2–3 раза лучше.
nonisolated enum StreetsCodec {
    static let magic: UInt32 = 0x5254_5356       // байты «V», «S», «T», «R»

    /// nil — данные чужие или битые.
    static func decode(_ data: Data) -> [StreetWay]? {
        data.withUnsafeBytes { bytes -> [StreetWay]? in
            var reader = ByteReader(bytes: bytes)
            guard reader.read(UInt32.self) == magic,
                  let version = reader.read(UInt32.self), version == 1 || version == 2,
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
                var lat: Int64 = 0
                var lon: Int64 = 0
                for _ in 0..<pointCount {
                    guard let a = reader.read(Int32.self), let b = reader.read(Int32.self) else { return nil }
                    if version == 2 {
                        lat += Int64(a)       // разница от предыдущей точки
                        lon += Int64(b)
                    } else {
                        lat = Int64(a)
                        lon = Int64(b)
                    }
                    coords.append(Double(lat) / 1_000_000)   // миллионные доли градуса → градусы
                    coords.append(Double(lon) / 1_000_000)
                }
                let name = nameIndex >= 0 && Int(nameIndex) < names.count ? names[Int(nameIndex)] : nil
                let kindName = Int(kind) < StreetWay.kinds.count ? StreetWay.kinds[Int(kind)] : "unknown"
                ways.append(StreetWay(id: id, name: name, kind: kindName, coords: coords))
            }
            return ways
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
