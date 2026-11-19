//
//  GPXReader.swift
//  viision
//
//  Читает GPX-файл и превращает его в Track.
//

import Foundation

/// Почему файл не подошёл. Тексты видит пользователь, поэтому по-английски.
nonisolated enum GPXError: LocalizedError {
    case unreadable
    case notGPX
    case noPoints
    case plannedRoute

    var errorDescription: String? {
        switch self {
        case .unreadable: "Couldn't open the file"
        case .notGPX: "This isn't a GPX file"
        case .noPoints: "The file has no track points"
        case .plannedRoute: "This is a planned route, not a recording"
        }
    }
}

nonisolated enum GPXReader {
    /// Читает файл и возвращает трек. Вызывать в фоне: на длинных треках это заметное время.
    static func read(_ fileURL: URL) throws -> Track {
        guard let data = try? Data(contentsOf: fileURL) else { throw GPXError.unreadable }

        let handler = GPXHandler()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true   // имена тегов приходят без префиксов
        parser.delegate = handler
        guard parser.parse() else { throw GPXError.notGPX }
        guard !handler.rawPoints.isEmpty else { throw GPXError.noPoints }

        // У записи время есть у каждой точки, у запланированного маршрута его может не быть.
        var points: [TrackPoint] = []
        points.reserveCapacity(handler.rawPoints.count)
        for raw in handler.rawPoints {
            guard let time = raw.time else { throw GPXError.plannedRoute }
            points.append(TrackPoint(latitude: raw.latitude, longitude: raw.longitude,
                                     elevation: raw.elevation, time: time))
        }

        // Komoot кладёт выдуманное время и в маршруты, поэтому проверяем «по поведению».
        // Наши записи (Recorder.swift) — всегда записи: их не проверяем.
        if handler.creator != RecordingFile.creator && looksLikePlannedRoute(points) { throw GPXError.plannedRoute }

        let name = handler.trackName
            ?? handler.metadataName
            ?? fileURL.deletingPathExtension().lastPathComponent
        return Track(fileURL: fileURL, name: name, activityType: handler.activityType, points: points)
    }

    /// У записи всегда есть стояние (светофоры, остановки) и точки идут часто, примерно каждые 10 м.
    /// У маршрута стояния нет вовсе, а точки стоят только на изгибах дороги, часто через 50+ м.
    static func looksLikePlannedRoute(_ points: [TrackPoint]) -> Bool {
        guard points.count > 1 else { return false }
        var standingStill: TimeInterval = 0
        var longSteps = 0
        for i in points.indices.dropFirst() {
            let meters = points[i - 1].distance(to: points[i])
            let seconds = points[i].time.timeIntervalSince(points[i - 1].time)
            if meters > 50 { longSteps += 1 }
            if seconds > 20 && meters / seconds * 3.6 < 1.5 { standingStill += seconds }  // медленнее 1,5 км/ч
        }
        let longShare = Double(longSteps) / Double(points.count - 1)
        return standingStill < 60 && longShare > 0.10
    }
}

/// Черновая точка: пока читаем, времени может ещё не быть.
nonisolated struct RawPoint {
    var latitude: Double
    var longitude: Double
    var elevation: Double?
    var time: Date?
}

/// «Слушатель» для XMLParser: парсер идёт по файлу и вызывает эти методы на каждом теге.
nonisolated final class GPXHandler: NSObject, XMLParserDelegate {
    private(set) var rawPoints: [RawPoint] = []
    private(set) var trackName: String?
    private(set) var metadataName: String?
    private(set) var activityType: String?
    private(set) var creator: String?        // <gpx creator="…">: кто сделал файл

    private var path: [String] = []      // где мы сейчас, например gpx → trk → trkseg → trkpt
    private var text = ""                 // текст внутри текущего тега
    private var collecting = false        // собираем текст только внутри нужных тегов
    private var current: RawPoint?        // точка, которую сейчас собираем

    private static let textTags: Set<String> = ["ele", "time", "name", "type"]

    // Тег открылся: <trkpt lat="44.50" lon="11.33">
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        path.append(elementName)
        if elementName == "gpx" {
            creator = attributeDict["creator"]
        } else if elementName == "trkpt" {
            if let lat = attributeDict["lat"].flatMap(Double.init),
               let lon = attributeDict["lon"].flatMap(Double.init) {
                current = RawPoint(latitude: lat, longitude: lon)
            }
        } else if Self.textTags.contains(elementName) {
            text = ""
            collecting = true
        }
    }

    // Текст внутри тега (может прийти в несколько кусков, поэтому склеиваем).
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting { text += string }
    }

    // Тег закрылся: </time>, </trkpt> и т. д.
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        defer { path.removeLast() }

        if elementName == "trkpt" {
            if let point = current { rawPoints.append(point) }
            current = nil
            return
        }
        guard Self.textTags.contains(elementName) else { return }
        collecting = false

        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = path.count >= 2 ? path[path.count - 2] : ""

        switch elementName {
        case "ele":
            current?.elevation = Double(value)      // вне точки current == nil, и строка ничего не делает
        case "time":
            current?.time = GPXTime.parse(value)
        case "name" where parent == "trk":
            if trackName == nil, !value.isEmpty { trackName = value }
        case "name" where parent == "metadata":
            if metadataName == nil, !value.isEmpty { metadataName = value }
        case "type" where parent == "trk":
            if activityType == nil, !value.isEmpty { activityType = value }
        default:
            break
        }
    }
}

/// Быстрый разбор времени. Строка всегда устроена одинаково — 2026-10-02T15:19:37.000Z, —
/// поэтому цифры просто берём по позициям. Необычный формат отдаём стандартному (медленному) способу.
nonisolated enum GPXTime {
    static func parse(_ string: String) -> Date? {
        fast(string) ?? slow(string)
    }

    private static func fast(_ string: String) -> Date? {
        let c = Array(string.utf8)   // байты строки: '0' = 48 … '9' = 57
        // Проверяем «скелет»: - на 4 и 7, T на 10, : на 13 и 16.
        guard c.count >= 19, c[4] == 45, c[7] == 45, c[10] == 84, c[13] == 58, c[16] == 58 else { return nil }

        /// Число из `length` цифр, начиная с позиции `from`.
        func number(_ from: Int, _ length: Int) -> Int? {
            var value = 0
            for i in from..<(from + length) {
                guard c[i] >= 48, c[i] <= 57 else { return nil }
                value = value * 10 + Int(c[i] - 48)
            }
            return value
        }

        guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2)
        else { return nil }

        // Доли секунды: .000 у Komoot, .123000 у komootgpx — сколько бы ни было цифр.
        var i = 19
        var fraction = 0.0
        if i < c.count, c[i] == 46 {                // '.'
            i += 1
            var scale = 0.1
            while i < c.count, c[i] >= 48, c[i] <= 57 {
                fraction += Double(c[i] - 48) * scale
                scale /= 10
                i += 1
            }
        }

        // Часовой пояс: Z — это UTC, иначе сдвиг вида +02:00 или -05:00.
        var offset = 0
        if i < c.count && c[i] != 90 {              // не 'Z'
            guard c[i] == 43 || c[i] == 45, c.count >= i + 6, c[i + 3] == 58,
                  let h = number(i + 1, 2), let m = number(i + 4, 2) else { return nil }
            offset = (c[i] == 43 ? 1 : -1) * (h * 3600 + m * 60)
        }

        let days = daysSince1970(year: year, month: month, day: day)
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    private static func slow(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    /// Сколько дней прошло с 1 января 1970 (так Date отсчитывает время).
    /// Известная формула (Говард Хиннант): учитывает високосные годы без таблиц.
    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shiftedMonth = (month + 9) % 12            // март = 0, … февраль = 11
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
