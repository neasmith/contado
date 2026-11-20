//
//  RideEdits.swift
//  Contado
//
//  Правки поездки: обрезать начало или конец, пометить кусок как плохой GPS, поменять вид куска.
//  GPX не меняется никогда: правки лежат отдельно (Documents/edits.json), а поездка
//  каждый раз собирается заново из исходных точек с правками (Track.edited).
//  Всё привязано ко времени точек, а не к номерам: номера меняются, время — нет.
//

import Foundation

/// Правки одной поездки.
nonisolated struct RideEdits: Codable, Sendable, Equatable {
    var start: Date?                // обрезано начало: время первой оставшейся точки
    var end: Date?                  // обрезан конец: время последней оставшейся точки
    var bad: [TimeSpan] = []        // плохой GPS: точки между концами выкинуты, между концами — пропуск
    var kinds: [KindChange] = []    // вид куска, который выбрал ты (поздние правки важнее ранних)

    var isEmpty: Bool { start == nil && end == nil && bad.isEmpty && kinds.isEmpty }

    /// Короткий признак правок: поменялся — поездку надо пересчитать (Places).
    var key: String {
        guard !isEmpty else { return "" }
        func seconds(_ date: Date?) -> String { date.map { String(Int($0.timeIntervalSince1970)) } ?? "-" }
        let spans = bad.map { "\(seconds($0.from))-\(seconds($0.to))" }
        let changes = kinds.map { "\(seconds($0.from))-\(seconds($0.to))\($0.kind.rawValue)" }
        return "#e\(seconds(start))-\(seconds(end))|" + (spans + changes).joined(separator: ",")
    }

    /// Время сравниваем с запасом: в файле оно хранится дробным числом.
    static let slack: TimeInterval = 0.01

    /// Точки, которые остаются: без обрезанного и без плохого GPS (концы плохого куска остаются).
    func keep(_ points: [TrackPoint]) -> [TrackPoint] {
        guard start != nil || end != nil || !bad.isEmpty else { return points }
        let first = start.map { $0.timeIntervalSince1970 - Self.slack } ?? -.infinity
        let last = end.map { $0.timeIntervalSince1970 + Self.slack } ?? .infinity
        let spans = bad.map { ($0.from.timeIntervalSince1970 + Self.slack, $0.to.timeIntervalSince1970 - Self.slack) }
        return points.filter { point in
            let t = point.time.timeIntervalSince1970
            guard t >= first, t <= last else { return false }
            return !spans.contains { t > $0.0 && t < $0.1 }
        }
    }

    /// Что передать анализу: где точно «без GPS» и где какой вид.
    func analysisEdits(for points: [TrackPoint]) -> AnalysisEdits {
        var result = AnalysisEdits()
        for span in bad {
            let from = span.from.timeIntervalSince1970, to = span.to.timeIntervalSince1970
            // Шаг между двумя оставшимися точками, которые обрамляют вырезанный кусок.
            if let k = points.indices.dropLast().first(where: {
                abs(points[$0].time.timeIntervalSince1970 - from) < Self.slack
                    && abs(points[$0 + 1].time.timeIntervalSince1970 - to) < Self.slack
            }) {
                result.gapSteps.insert(k)
            }
        }
        result.kinds = kinds.map { (from: $0.from.timeIntervalSince1970, to: $0.to.timeIntervalSince1970, kind: $0.kind) }
        return result
    }
}

/// Отрезок времени: от и до (оба — время точек поездки).
nonisolated struct TimeSpan: Codable, Sendable, Equatable {
    let from: Date
    let to: Date
}

/// Вид куска, который выбрал ты.
nonisolated struct KindChange: Codable, Sendable, Equatable {
    let from: Date
    let to: Date
    let kind: SegmentKind
}

/// Documents/edits.json: номер поездки → её правки.
nonisolated struct EditsFile: Codable, Sendable {
    var rides: [String: RideEdits] = [:]

    static var url: URL { URL.documentsDirectory.appending(path: "edits.json") }

    static func load() -> EditsFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(EditsFile.self, from: data) else { return EditsFile() }
        return file
    }

    func save() {
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}
