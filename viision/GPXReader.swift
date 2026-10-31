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

        // У записи время есть у каждой точки, у запланированного маршрута его нет.
        var points: [TrackPoint] = []
        points.reserveCapacity(handler.rawPoints.count)
        for raw in handler.rawPoints {
            guard let time = raw.time else { throw GPXError.plannedRoute }
            points.append(TrackPoint(latitude: raw.latitude, longitude: raw.longitude,
                                     elevation: raw.elevation, time: time))
        }
        
        // Komoot кладёт выдуманное время и в маршруты, поэтому проверяем «по поведению».
        if looksLikePlannedRoute(points) { throw GPXError.plannedRoute }
        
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

    private var path: [String] = []      // где мы сейчас, например gpx → trk → trkseg → trkpt
    private var text = ""                 // текст внутри текущего тега
    private var current: RawPoint?        // точка, которую сейчас собираем

    // Время бывает с долями секунды (Komoot: ...37.000Z) и без них (часто у Strava).
    private let timeWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let timePlain = ISO8601DateFormatter()

    // Тег открылся: <trkpt lat="44.50" lon="11.33">
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        path.append(elementName)
        text = ""
        if elementName == "trkpt",
           let lat = attributeDict["lat"].flatMap(Double.init),
           let lon = attributeDict["lon"].flatMap(Double.init) {
            current = RawPoint(latitude: lat, longitude: lon)
        }
    }

    // Текст внутри тега (может прийти в несколько кусков, поэтому склеиваем).
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    // Тег закрылся: </time>, </trkpt> и т. д.
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = path.count >= 2 ? path[path.count - 2] : ""

        switch elementName {
        case "trkpt":
            if let point = current { rawPoints.append(point) }
            current = nil
        case "ele":
            current?.elevation = Double(value)      // вне точки current == nil, и строка ничего не делает
        case "time":
            current?.time = timeWithFraction.date(from: value) ?? timePlain.date(from: value)
        case "name" where parent == "trk":
            if trackName == nil, !value.isEmpty { trackName = value }
        case "name" where parent == "metadata":
            if metadataName == nil, !value.isEmpty { metadataName = value }
        case "type" where parent == "trk":
            if activityType == nil, !value.isEmpty { activityType = value }
        default:
            break
        }

        path.removeLast()
        text = ""
    }
}
