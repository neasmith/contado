//
//  TrackAnalyzer.swift
//  viision
//
//  Делит трек на куски: велосипед / пешком / транспорт / метро / остановка / без GPS.
//

import Foundation

/// Чем был кусок трека. Строкой — чтобы хранить в файле правок (RideEdits.swift).
nonisolated enum SegmentKind: String, Codable, Sendable {
    case bike       // на велосипеде
    case walk       // пешком
    case vehicle    // транспорт, пока GPS работает: автобус, трамвай, машина
    case transit    // GPS пропал и появился далеко: метро, поезд
    case stop       // стоял на месте от 3 минут
    case gap        // GPS пропал, как двигался — неизвестно

    var isMoving: Bool { self == .bike || self == .walk || self == .vehicle }
}

/// Вид активности целиком.
nonisolated enum ActivityMode: Sendable {
    case bike, foot, run
}

/// Непрерывный кусок одного вида. Индексы — номера точек в треке (оба включительно).
nonisolated struct Segment: Sendable {
    var kind: SegmentKind
    var startIndex: Int
    var endIndex: Int
    var distance: Double = 0    // метры, заполняется в конце анализа
    var locked = false          // в куске есть твоя правка: его не перекрашиваем в соседа
}

/// Твои правки, которые меняет анализ (их готовит RideEdits.analysisEdits).
nonisolated struct AnalysisEdits: Sendable {
    var gapSteps: Set<Int> = []     // шаги, где вырезан плохой GPS: точно «без GPS»
    var kinds: [(from: Double, to: Double, kind: SegmentKind)] = []   // время — секунды с 1970 года
}

/// Итог анализа одного трека.
nonisolated struct TrackAnalysis: Sendable {
    let mode: ActivityMode
    let segments: [Segment]
    let movingTime: TimeInterval   // без остановок, пауз и дыр в записи
}

/// Пороги скорости (км/ч) для одного вида активности.
nonisolated struct SpeedRules {
    let slowKind: SegmentKind     // кем считаем медленное движение
    let slowBelow: Double
    let fastKind: SegmentKind     // кем считаем быстрое
    let fastFrom: Double          // между slowBelow и fastFrom вид не меняется
    let transitFrom: Double       // прыжок без GPS быстрее этого — метро или поезд
}

/// Все пороги в одном месте. Подобраны на треках Komoot (точка примерно каждые 10 м пути).
nonisolated enum Thresholds {
    static let speedWindow: TimeInterval = 30       // скорость считаем за ±30 с вокруг точки
    static let gap: TimeInterval = 60               // шаг дольше минуты — дыра в записи
    static let stopRadius = 50.0                    // м: «одно место»
    static let stopMinDuration: TimeInterval = 180  // остановка — от 3 минут
    static let stopMaxSpeed = 1.0                   // км/ч: внутри остановки почти не двигаемся
    static let pauseMaxSpeed = 1.5                  // км/ч: дыра медленнее этого — значит, стоял
    static let transitMinDistance = 300.0           // м: прыжок короче — точно не метро
    static let smallJump = 100.0                    // м: после дыры сдвинулся меньше — значит, стоял
    static let stayJump = 500.0                     // м: после долгой стоянки GPS может «прыгнуть» на пару сотен метров

    static func speedRules(for mode: ActivityMode) -> SpeedRules {
        switch mode {
        case .bike: SpeedRules(slowKind: .walk, slowBelow: 6.5, fastKind: .bike, fastFrom: 8, transitFrom: 45)
        case .foot: SpeedRules(slowKind: .walk, slowBelow: 9, fastKind: .vehicle, fastFrom: 12, transitFrom: 10)
        case .run: SpeedRules(slowKind: .walk, slowBelow: 17, fastKind: .vehicle, fastFrom: 22, transitFrom: 10)
        }
    }

    /// Куски движения короче этого вливаем в соседей.
    static func minDuration(of kind: SegmentKind) -> TimeInterval? {
        switch kind {
        case .walk: 60
        case .bike: 45
        case .vehicle: 90
        default: nil
        }
    }
}

nonisolated enum TrackAnalyzer {
    static func analyze(points: [TrackPoint], activityType: String?,
                        edits: AnalysisEdits = AnalysisEdits()) -> TrackAnalysis {
        let n = points.count
        guard n >= 2 else { return TrackAnalysis(mode: .foot, segments: [], movingTime: 0) }
        let steps = n - 1

        // Время каждой точки в секундах и путь от начала до каждой точки.
        let t = points.map { $0.time.timeIntervalSince1970 }
        var cum = [Double](repeating: 0, count: n)
        for i in 1..<n { cum[i] = cum[i - 1] + points[i - 1].distance(to: points[i]) }

        let speed = smoothedSpeeds(t: t, cum: cum)
        let mode = activityMode(from: activityType) ?? guessMode(speed: speed, t: t)
        let rules = Thresholds.speedRules(for: mode)
        let defaultKind: SegmentKind = mode == .bike ? .bike : .walk

        // 1. Остановки: для каждой точки — номер остановки или -1.
        let stopID = findStops(points: points, t: t, cum: cum)

        // 2. Вид каждого шага.
        var kinds = [SegmentKind](repeating: .gap, count: steps)
        var isPause = [Bool](repeating: false, count: steps)
        var previous = defaultKind
        for k in 0..<steps {
            if stopID[k] >= 0 && stopID[k] == stopID[k + 1] {    // оба конца шага в одной остановке
                kinds[k] = .stop
                continue
            }
            let seconds = t[k + 1] - t[k]
            let meters = cum[k + 1] - cum[k]
            if seconds > Thresholds.gap {                         // дыра в записи
                let kmh = meters / seconds * 3.6
                // Стоял: сдвинулся совсем чуть-чуть, либо медленно и недалеко.
                let stood = meters < Thresholds.smallJump
                    || (kmh < Thresholds.pauseMaxSpeed && meters < Thresholds.stayJump)
                if stood {
                    if seconds >= Thresholds.stopMinDuration { kinds[k] = .stop } else { isPause[k] = true }
                } else if meters >= Thresholds.transitMinDistance && kmh >= rules.transitFrom {
                    kinds[k] = .transit
                } else {
                    kinds[k] = .gap                               // пропал GPS, а ты двигался
                }
                continue
            }
            let kmh = speed[k]
            let kind: SegmentKind
            if kmh < rules.slowBelow {
                kind = rules.slowKind
            } else if kmh >= rules.fastFrom {
                kind = rules.fastKind
            } else {
                kind = previous                                   // между порогами — без изменений
            }
            kinds[k] = kind
            previous = kind
        }

        // 3. Короткая пауза (светофор, фото) получает вид соседа: предыдущего, а если его нет — следующего.
        for k in 0..<steps where isPause[k] {
            if k > 0 && (kinds[k - 1].isMoving || kinds[k - 1] == .stop) {
                kinds[k] = kinds[k - 1]
            } else {
                let next = (k + 1..<steps).first { !isPause[$0] && kinds[$0].isMoving }
                kinds[k] = next.map { kinds[$0] } ?? defaultKind
            }
        }

        // 3b. Твои правки: где вырезан плохой GPS — «без GPS», где выбрал вид — твой вид.
        //     Такие шаги потом не перекрашиваются в соседей.
        var locked = [Bool](repeating: false, count: steps)
        for k in edits.gapSteps where k < steps {
            kinds[k] = .gap
            locked[k] = true
        }
        for change in edits.kinds {
            for k in 0..<steps where t[k] >= change.from - 0.01 && t[k + 1] <= change.to + 0.01 {
                kinds[k] = change.kind
                locked[k] = true
            }
        }

        // 4. Склеиваем шаги одного вида в куски, слишком короткие вливаем в соседей.
        var segments: [Segment] = []
        var start = 0
        for k in 1...steps where k == steps || kinds[k] != kinds[start] {
            segments.append(Segment(kind: kinds[start], startIndex: start, endIndex: k,
                                    locked: locked[start..<k].contains(true)))
            start = k
        }
        segments = mergeShortSegments(segments, t: t)

        // 5. Длина каждого куска и время в движении (без пауз и дыр).
        var moving: TimeInterval = 0
        for i in segments.indices {
            let s = segments[i]
            segments[i].distance = cum[s.endIndex] - cum[s.startIndex]
            guard s.kind.isMoving else { continue }
            for k in s.startIndex..<s.endIndex where !isPause[k] && t[k + 1] - t[k] <= Thresholds.gap {
                moving += t[k + 1] - t[k]
            }
        }
        return TrackAnalysis(mode: mode, segments: segments, movingTime: moving)
    }

    /// Вид активности по <type> из файла; nil — если не узнали.
    static func activityMode(from type: String?) -> ActivityMode? {
        guard let type = type?.lowercased() else { return nil }
        if ["bike", "bicycle", "cycling", "mtb", "ride"].contains(where: { type.contains($0) }) { return .bike }
        if ["jog", "run"].contains(where: { type.contains($0) }) { return .run }
        if ["hik", "walk", "nordic", "mountaineering"].contains(where: { type.contains($0) }) { return .foot }
        return nil
    }

    /// Не узнали по типу — угадываем: средняя скорость в движении выше 11 км/ч — велосипед.
    private static func guessMode(speed: [Double], t: [Double]) -> ActivityMode {
        let moving = speed.indices
            .filter { t[$0 + 1] - t[$0] <= Thresholds.gap && speed[$0] > 1.5 }
            .map { speed[$0] }
            .sorted()
        guard !moving.isEmpty else { return .foot }
        return moving[moving.count / 2] > 11 ? .bike : .foot
    }

    /// Скорость каждого шага (км/ч), сглаженная за ±30 с. Окно не перескакивает через дыры в записи.
    private static func smoothedSpeeds(t: [Double], cum: [Double]) -> [Double] {
        let n = t.count
        var speed = [Double](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) {
            var lo = k                                            // расширяем окно назад
            while lo > 0 && t[k] - t[lo - 1] <= Thresholds.speedWindow && t[lo] - t[lo - 1] <= Thresholds.gap {
                lo -= 1
            }
            var hi = k + 1                                        // и вперёд
            while hi < n - 1 && t[hi + 1] - t[k + 1] <= Thresholds.speedWindow && t[hi + 1] - t[hi] <= Thresholds.gap {
                hi += 1
            }
            let span = t[hi] - t[lo]
            speed[k] = span > 0 ? (cum[hi] - cum[lo]) / span * 3.6 : 0
        }
        return speed
    }

    /// Остановка: точки держатся в радиусе 50 м дольше 3 минут, а внутри почти нет движения
    /// (иначе это медленная прогулка по площади, а не стояние).
    private static func findStops(points: [TrackPoint], t: [Double], cum: [Double]) -> [Int] {
        let n = points.count
        var stopID = [Int](repeating: -1, count: n)
        var nextID = 0
        var i = 0
        while i < n - 1 {
            var j = i                                             // идём вперёд, пока точки рядом с точкой i
            while j + 1 < n && points[i].distance(to: points[j + 1]) <= Thresholds.stopRadius {
                j += 1
            }
            let duration = t[j] - t[i]
            let kmh = duration > 0 ? (cum[j] - cum[i]) / duration * 3.6 : .infinity
            if duration >= Thresholds.stopMinDuration && kmh < Thresholds.stopMaxSpeed {
                for k in i...j { stopID[k] = nextID }
                nextID += 1
                i = j + 1
            } else {
                i += 1
            }
        }
        return stopID
    }

    /// Самый короткий «слишком короткий» кусок движения отдаём более длинному соседу (тоже движению),
    /// и так, пока такие есть. Остановки и дыры не трогаем.
    private static func mergeShortSegments(_ input: [Segment], t: [Double]) -> [Segment] {
        var segments = input
        func duration(_ s: Segment) -> Double { t[s.endIndex] - t[s.startIndex] }
        func movingNeighbours(of i: Int) -> [Int] {
            [i - 1, i + 1].filter { $0 >= 0 && $0 < segments.count && segments[$0].kind.isMoving }
        }

        while true {
            var shortest: Int?
            for i in segments.indices where !segments[i].locked {
                guard let minimum = Thresholds.minDuration(of: segments[i].kind),
                      duration(segments[i]) < minimum,
                      !movingNeighbours(of: i).isEmpty else { continue }
                if let s = shortest, duration(segments[s]) <= duration(segments[i]) { continue }
                shortest = i
            }
            guard let i = shortest else { break }

            // Перекрашиваем в вид более длинного соседа…
            let neighbour = movingNeighbours(of: i).max { duration(segments[$0]) < duration(segments[$1]) }!
            segments[i].kind = segments[neighbour].kind

            // …и склеиваем соседние куски одного вида.
            var merged: [Segment] = []
            for s in segments {
                if let last = merged.last, last.kind == s.kind {
                    merged[merged.count - 1].endIndex = s.endIndex
                    merged[merged.count - 1].locked = last.locked || s.locked
                } else {
                    merged.append(s)
                }
            }
            segments = merged
        }
        return segments
    }
}
