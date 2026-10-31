//
//  Track.swift
//  viision
//
//  Что такое точка и трек. Только данные, без экранов.
//

import Foundation

/// Одна точка GPS из файла: где и когда.
nonisolated struct TrackPoint: Sendable, LatLon {
    let latitude: Double
    let longitude: Double
    let elevation: Double?   // высота в метрах, бывает не у всех файлов
    let time: Date           // время записи; файлы без времени не принимаем

    /// Расстояние до другой точки в метрах.
    /// Формула гаверсинусов: считаем Землю шаром радиусом 6371 км.
    func distance(to other: TrackPoint) -> Double {
        let earthRadius = 6_371_000.0
        let toRadians = Double.pi / 180
        let dLat = (other.latitude - latitude) * toRadians
        let dLon = (other.longitude - longitude) * toRadians
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * toRadians) * cos(other.latitude * toRadians) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(a)))
    }
}

/// Одна активность = один GPX-файл.
nonisolated struct Track: Sendable, Identifiable {
    let id: String              // имя файла в папке приложения, оно уникально
    let fileURL: URL            // где лежит наша копия файла
    let name: String            // <name> из файла, например "Southeast of Bologna"
    let activityType: String?   // <type>: racebike, hike…
    let points: [TrackPoint]    // не пустой: пустые файлы отсекает чтение
    let distance: Double        // метры: сумма расстояний между соседними точками
    let analysis: TrackAnalysis // на какие куски делится трек
    let mapPieces: [MapPiece]   // куски движения и дыры, упрощённые для карты
    let stops: [StopPoint]      // остановки: рисуем точками, а не линиями

    init(fileURL: URL, name: String, activityType: String?, points: [TrackPoint]) {
        self.id = fileURL.lastPathComponent
        self.fileURL = fileURL
        self.name = name
        self.activityType = activityType
        self.points = points

        var total = 0.0
        for i in points.indices.dropFirst() {
            total += points[i - 1].distance(to: points[i])
        }
        self.distance = total

        // Делим на куски один раз, при загрузке (это и так происходит в фоне).
        let analysis = TrackAnalyzer.analyze(points: points, activityType: activityType)
        self.analysis = analysis

        var pieces: [MapPiece] = []
        var stops: [StopPoint] = []
        for (index, segment) in analysis.segments.enumerated() {
            let slice = points[segment.startIndex...segment.endIndex]
            if segment.kind == .stop {
                // Остановка — одна точка в середине места, где стоял.
                let latitude = slice.reduce(0) { $0 + $1.latitude } / Double(slice.count)
                let longitude = slice.reduce(0) { $0 + $1.longitude } / Double(slice.count)
                stops.append(StopPoint(id: index, latitude: latitude, longitude: longitude,
                                       start: points[segment.startIndex].time,
                                       end: points[segment.endIndex].time))
            } else {
                // Каждый кусок упрощаем отдельно, чтобы границы кусков не сдвинулись.
                pieces.append(MapPiece(id: index, kind: segment.kind,
                                       points: LineSimplifier.simplify(Array(slice), tolerance: 5)))
            }
        }
        self.mapPieces = pieces
        self.stops = stops
    }

    var startDate: Date { points.first?.time ?? .distantPast }
    var endDate: Date { points.last?.time ?? .distantPast }
    var duration: TimeInterval { endDate.timeIntervalSince(startDate) }

    /// Признак копии: та же секунда старта и то же число точек.
    /// Тот же маршрут в другой день сюда не попадёт: у него другое время старта.
    var duplicateKey: String {
        "\(Int(startDate.timeIntervalSince1970))-\(points.count)"
    }
}

/// Кусок линии для карты: вид и упрощённые точки.
nonisolated struct MapPiece: Sendable, Identifiable {
    let id: Int
    let kind: SegmentKind
    let points: [TrackPoint]
}

/// Остановка: где и сколько стоял.
nonisolated struct StopPoint: Sendable, Identifiable {
    let id: Int
    let latitude: Double
    let longitude: Double
    let start: Date
    let end: Date

    var duration: TimeInterval { end.timeIntervalSince(start) }
}
