//
//  Track.swift
//  Contado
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
    let points: [TrackPoint]    // не пустой: пустые файлы отсекает чтение; с правками — без вырезанного
    let originalPoints: [TrackPoint]    // все точки файла: из них поездка собирается заново после правок
    let edits: RideEdits                // правки поездки (RideEdits.swift); пустые — поездка как записана
    let distance: Double        // метры: сумма расстояний между соседними точками
    let analysis: TrackAnalysis // на какие куски делится трек
    let ascent: Double          // м: сколько набрал (Elevation.swift); 0 — в файле нет высот
    let descent: Double         // м: сколько потерял
    let recordedPieces: [MapPiece]          // куски движения и дыры, упрощённые для карты, — как записаны
    private(set) var mapPieces: [MapPiece]  // то же, но восстановленные пропуски — восстановленным путём
    private(set) var restored: [RestoredGap] = []   // восстановленные пропуски этой поездки (GapRestore.swift)
    let stops: [StopPoint]      // остановки: рисуем точками, а не линиями

    init(fileURL: URL, name: String, activityType: String?, points original: [TrackPoint],
         edits: RideEdits = RideEdits()) {
        self.id = fileURL.lastPathComponent
        self.fileURL = fileURL
        self.name = name
        self.activityType = activityType
        self.originalPoints = original
        self.edits = edits
        // Правки не дают выкинуть всё: если осталось меньше двух точек — поездка как записана.
        let kept = edits.keep(original)
        let points = kept.count >= 2 ? kept : original
        self.points = points

        var total = 0.0
        for i in points.indices.dropFirst() {
            total += points[i - 1].distance(to: points[i])
        }
        self.distance = total

        // Делим на куски один раз, при загрузке (это и так происходит в фоне).
        let analysis = TrackAnalyzer.analyze(points: points, activityType: activityType,
                                             edits: edits.analysisEdits(for: points))
        self.analysis = analysis
        let climb = Elevation.climb(points: points, segments: analysis.segments)
        self.ascent = climb.up
        self.descent = climb.down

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
        self.recordedPieces = pieces
        self.mapPieces = pieces
        self.stops = stops
    }

    /// Та же поездка с другими правками: собирается заново из всех точек файла.
    /// Восстановленные пропуски после этого надо наложить снова (applying).
    func edited(_ new: RideEdits?) -> Track {
        let edits = new ?? RideEdits()
        guard edits != self.edits else { return self }
        return Track(fileURL: fileURL, name: name, activityType: activityType, points: originalPoints, edits: edits)
    }

    /// Та же поездка, но с восстановленными пропусками. Восстановление, у которого больше нет
    /// своего пропуска (например, поменялся анализ), просто не используется.
    func applying(_ gaps: [RestoredGap]) -> Track {
        var copy = self
        var used: [RestoredGap] = []
        var pieces = recordedPieces
        let kind: SegmentKind = analysis.mode == .bike ? .bike : .walk   // цвет — как у всей поездки
        for i in pieces.indices where pieces[i].kind == .gap {
            let id = pieces[i].id
            guard let gap = gaps.first(where: { matches($0, segment: id) }),
                  let first = gap.points.first, let last = gap.points.last else { continue }
            used.append(gap)
            pieces[i] = MapPiece(id: id, kind: kind, points: gap.trackPoints, restored: true)   // пунктиром рисует карта
            // Концы пропуска можно передвинуть (последняя точка записи легла в реку) —
            // тогда соседние куски записи кончаются и начинаются там же, без скачка.
            // Соседний кусок делит с пропуском крайнюю точку (TrackAnalyzer), упрощение её не трогает.
            if i > 0, pieces[i - 1].id == id - 1 {
                pieces[i - 1] = pieces[i - 1].moving(pieces[i - 1].points.count - 1, to: first)
            }
            if i + 1 < pieces.count, pieces[i + 1].id == id + 1 {
                pieces[i + 1] = pieces[i + 1].moving(0, to: last)
            }
        }
        copy.mapPieces = pieces
        copy.restored = used
        return copy
    }

    /// Восстановленный путь для куска «без GPS» с этим номером, если он есть.
    func restoration(of index: Int) -> RestoredGap? {
        restored.first { matches($0, segment: index) }
    }

    /// Восстановление относится к куску, если совпадает время начала и конца пропуска.
    private func matches(_ gap: RestoredGap, segment index: Int) -> Bool {
        guard analysis.segments.indices.contains(index) else { return false }
        let segment = analysis.segments[index]
        guard segment.kind == .gap else { return false }
        return abs(points[segment.startIndex].time.timeIntervalSince(gap.start)) < 1
            && abs(points[segment.endIndex].time.timeIntervalSince(gap.end)) < 1
    }

    /// Пропуски поездки: куски «без GPS», номера кусков в analysis.segments.
    var gapIndices: [Int] {
        analysis.segments.indices.filter { analysis.segments[$0].kind == .gap }
    }

    /// Пропуски, которые ещё не восстановлены.
    var openGaps: [Int] {
        gapIndices.filter { restoration(of: $0) == nil }
    }

    /// Сколько метров восстановлено.
    var restoredDistance: Double { restored.reduce(0) { $0 + $1.length } }

    /// Признак поездки для подсчёта мест в Places: меняется, когда пропуск восстановили или убрали,
    /// — тогда поездка пересчитывается.
    var visitKey: String {
        guard !restored.isEmpty else { return id + edits.key }
        let parts = restored.map { "\(Int($0.start.timeIntervalSince1970))-\($0.points.count)-\(Int($0.length))" }
        return id + edits.key + "#" + parts.joined(separator: ",")
    }

    var startDate: Date { points.first?.time ?? .distantPast }
    var endDate: Date { points.last?.time ?? .distantPast }
    var duration: TimeInterval { endDate.timeIntervalSince(startDate) }

    /// Признак копии: та же секунда старта и то же число точек (как в файле, без правок).
    /// Тот же маршрут в другой день сюда не попадёт: у него другое время старта.
    var duplicateKey: String {
        "\(Int((originalPoints.first?.time ?? .distantPast).timeIntervalSince1970))-\(originalPoints.count)"
    }
}

/// Кусок линии для карты: вид и упрощённые точки. id — номер куска в analysis.segments.
nonisolated struct MapPiece: Sendable, Identifiable {
    let id: Int
    let kind: SegmentKind
    let points: [TrackPoint]
    var restored = false        // восстановленный пропуск: карта рисует его пунктиром

    /// Тот же кусок, но точка номер index — в другом месте (время и высота те же).
    func moving(_ index: Int, to point: GeoPoint) -> MapPiece {
        guard points.indices.contains(index) else { return self }
        var moved = points
        let old = moved[index]
        moved[index] = TrackPoint(latitude: point.latitude, longitude: point.longitude,
                                  elevation: old.elevation, time: old.time)
        return MapPiece(id: id, kind: kind, points: moved, restored: restored)
    }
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
