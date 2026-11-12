//
//  StreetHeat.swift
//  viision
//
//  Тепловая карта в Activities. Внутри «Моих городов» вместо сырых треков рисуем улицы,
//  по которым ездил, цветом по числу поездок. GPS ошибается на 5–15 м, и поездки по одной
//  улице ложатся пучком параллельных линий; улицы же лежат ровно. Какие кусочки улиц пройдены
//  и сколькими поездками — считает StreetCoverage.swift вместе с процентами для Cities.
//  Здесь — то, что нужно карте: обрезать сырые треки по границам городов
//  и найти поездки рядом с местом, где нажали на улицу.
//

import Foundation

/// Тепловая карта одного города: пройденные куски улиц, сколько поездок по каждому и граница города.
nonisolated struct CityHeat: Sendable {
    let cityID: Int64
    let lines: [[GeoPoint]]
    let counts: [Int]               // тот же порядок, что у lines
    let border: [[GeoPoint]]

    /// Из сохранённого файла пройденных кусков. Файл старой версии (без чисел) не годится.
    init?(cityID: Int64, file: CoveredFile) {
        guard let counts = file.counts, let border = file.border, counts.count == file.lines.count else { return nil }
        self.init(cityID: cityID, lines: file.lines, counts: counts, border: border)
    }

    init(cityID: Int64, lines: [[GeoPoint]], counts: [Int], border: [[GeoPoint]]) {
        self.cityID = cityID
        self.lines = lines
        self.counts = counts
        self.border = border
    }
}

/// Куски поездок для Activities без того, что внутри городов с тепловой картой.
/// key — для чего посчитано: по нему карта понимает, что пора перерисовать.
nonisolated struct OutsidePieces: Sendable {
    let key: String
    let pieces: [String: [MapPiece]]    // номер поездки → её куски вне городов
}

nonisolated enum StreetHeat {
    /// Обрезает велосипедные и пешие куски по границам городов: внутри города их заменяет
    /// тепловая карта. Куски на машине, поезде и дыры в записи оставляем как есть —
    /// по улицам считаются только велосипед и пешком.
    static func outside(tracks: [Track], borders: [[[GeoPoint]]]) -> [String: [MapPiece]] {
        let shapes = borders.map { RegionShape(rings: $0) }
        func inside(_ latitude: Double, _ longitude: Double) -> Bool {
            shapes.contains { $0.contains(latitude: latitude, longitude: longitude) }
        }

        var result: [String: [MapPiece]] = [:]
        for track in tracks {
            var pieces: [MapPiece] = []
            for piece in track.mapPieces {
                guard piece.kind == .bike || piece.kind == .walk else {
                    pieces.append(piece)
                    continue
                }
                var run: [TrackPoint] = []
                func finish() {
                    if run.count >= 2 { pieces.append(MapPiece(id: piece.id, kind: piece.kind, points: run)) }
                    run = []
                }
                var previous: (point: TrackPoint, inside: Bool)?
                for point in piece.points {
                    let isInside = inside(point.latitude, point.longitude)
                    if let previous, previous.inside != isInside {
                        // Пересекли границу: доводим линию точно до неё, чтобы между треком
                        // и тепловой картой не было щели (точки на прямых бывают через сотни метров).
                        let edge = crossing(from: previous.point, to: point, inside: inside)
                        if isInside {
                            run.append(edge)
                            finish()
                        } else {
                            run = [edge]
                        }
                    }
                    if !isInside { run.append(point) }
                    previous = (point: point, inside: isInside)
                }
                finish()
            }
            result[track.id] = pieces
        }
        return result
    }

    /// Точка на границе между двумя точками по разные стороны от неё — делением отрезка пополам.
    private static func crossing(from a: TrackPoint, to b: TrackPoint,
                                 inside: (Double, Double) -> Bool) -> TrackPoint {
        let aInside = inside(a.latitude, a.longitude)
        var low = 0.0, high = 1.0
        for _ in 0..<14 {           // отрезок в 1 км — точность меньше 10 см
            let middle = (low + high) / 2
            let latitude = a.latitude + (b.latitude - a.latitude) * middle
            let longitude = a.longitude + (b.longitude - a.longitude) * middle
            if inside(latitude, longitude) == aInside { low = middle } else { high = middle }
        }
        let f = (low + high) / 2
        return TrackPoint(latitude: a.latitude + (b.latitude - a.latitude) * f,
                          longitude: a.longitude + (b.longitude - a.longitude) * f,
                          elevation: nil,
                          time: a.time.addingTimeInterval(b.time.timeIntervalSince(a.time) * f))
    }

    /// Поездки, которые проходили рядом с точкой: для нажатия на улицу тепловой карты.
    /// radius — в метрах. Перебираем все точки всех поездок: это доли миллисекунды на тысячу точек.
    static func rides(nearLatitude latitude: Double, longitude: Double,
                      in tracks: [Track], radius: Double) -> [Track] {
        let ky = StreetCoverage.metersPerDegree
        let kx = ky * cos(latitude * .pi / 180)
        let dLat = radius / ky, dLon = radius / kx
        let radius2 = radius * radius
        return tracks.filter { track in
            track.points.contains { p in
                guard abs(p.latitude - latitude) <= dLat, abs(p.longitude - longitude) <= dLon else { return false }
                let dx = (p.longitude - longitude) * kx
                let dy = (p.latitude - latitude) * ky
                return dx * dx + dy * dy <= radius2
            }
        }
    }
}
