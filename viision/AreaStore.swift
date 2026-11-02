import Foundation
import Observation

/// Режим Streets: границы (провинция → коммуны → кварталы), проценты пройденных улиц
/// и какую область пользователь сейчас смотрит. Все данные карты лежат внутри приложения.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading
        case counting
        case calculating(done: Int, total: Int)
        case ready
        case failed(String)
    }

    var status: Status = .loading
    var regions: [Region] = []
    /// Упрощённые контуры и точки подписей для карты.
    var outlines: [Int64: AreaOutline] = [:]
    /// Номер области → сколько поездок через неё прошло.
    var visits: [Int64: Int] = [:]
    /// Номер области → сколько в ней пройдено улиц.
    var coverage: [Int64: AreaCoverage] = [:]
    /// Область, которую выбрал пользователь. Запоминается между запусками.
    var focusID: Int64? = {
        let saved = UserDefaults.standard.integer(forKey: "areaFocusID")
        return saved == 0 ? nil : Int64(saved)
    }()

    /// Вся работа идёт одной задачей, которая живёт сама по себе:
    /// переключение режимов её не прерывает.
    @ObservationIgnored private var pipeline: Task<Void, Never>?
    /// Для каких поездок эта задача запущена (или уже закончена).
    @ObservationIgnored private var pipelineIDs: [String] = []

    var province: Region? { regions.first { $0.level == 6 } }

    /// Что сейчас на экране. Пока пользователь ничего не выбрал —
    /// коммуна, где больше всего поездок: обычно это свой город.
    var focus: Region? {
        if let focusID, let chosen = regions.first(where: { $0.id == focusID }) {
            return chosen
        }
        guard !visits.isEmpty || status == .ready else { return nil }
        if let best = regions.filter({ $0.level == 8 }).max(by: { rides(in: $0) < rides(in: $1) }),
           rides(in: best) > 0 {
            return best
        }
        return province
    }

    func setFocus(_ region: Region) {
        focusID = region.id
        UserDefaults.standard.set(Int(region.id), forKey: "areaFocusID")
    }

    func parent(of region: Region) -> Region? {
        guard let parentID = region.parentID else { return nil }
        return regions.first { $0.id == parentID }
    }

    /// Части области по алфавиту. Этот порядок задаёт и цвета на карте.
    func children(of region: Region) -> [Region] {
        regions.filter { $0.parentID == region.id }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func rides(in region: Region) -> Int { visits[region.id] ?? 0 }

    /// Запустить подсчёт для этих поездок.
    /// Если для тех же поездок уже идёт или закончено — ничего не делает.
    func start(tracks: [Track]) {
        let ids = tracks.map(\.id).sorted()
        if pipeline != nil, ids == pipelineIDs { return }
        pipeline?.cancel()
        pipelineIDs = ids
        pipeline = Task { await run(tracks: tracks, ids: ids) }
    }

    private func run(tracks: [Track], ids: [String]) async {
        let started = Date()

        // 1. Границы — из файла внутри приложения.
        if regions.isEmpty {
            status = .loading
            let found = await Task.detached { () -> [Region]? in
                RegionsFile.removeOldDownloads()
                return RegionsFile.load()
            }.value
            guard let loaded = found else {
                status = .failed("Map data is missing. Add the OSM folder to the app.")
                pipeline = nil
                return
            }
            outlines = await Task.detached { AreaOutline.outlines(for: loaded) }.value
            regions = loaded
        }
        guard let province = self.province else { return }

        // 2. Сколько поездок прошло через каждую область — это быстро.
        status = .counting
        let regions = self.regions
        let counted = await Task.detached { RegionVisits.count(tracks: tracks, regions: regions) }.value
        guard !Task.isCancelled else { return }
        visits = counted

        // 3. Проценты. Что уже посчитано для этих же поездок и этих же данных — берём из файла.
        let cache = await Task.detached { CoverageFile.load() }.value
        let sameData = cache?.dataVersion == StreetsFile.dataVersion
        if coverage.isEmpty, sameData, let cache { coverage = cache.areas }   // пока считаем — показываем старое
        var fresh: [Int64: AreaCoverage] = sameData && cache?.trackIDs == ids ? (cache?.areas ?? [:]) : [:]
        let comuni = calculationOrder(children(of: province))
        let todo = comuni.filter { fresh[$0.id] == nil }

        if !todo.isEmpty {
            let samples = await Task.detached { TrackSamples.make(from: tracks, inside: province) }.value
            for (index, comune) in todo.enumerated() {
                guard !Task.isCancelled else { return }
                status = .calculating(done: index, total: todo.count)
                let districts = children(of: comune)
                let computed = await Task.detached { () -> [Int64: AreaCoverage]? in
                    guard let ways = StreetsFile.load(comune.id) else { return nil }
                    return StreetCoverage.compute(comune: comune, districts: districts, ways: ways, samples: samples)
                }.value
                guard !Task.isCancelled else { return }
                guard let result = computed else {
                    print("Streets: no data file for \(comune.name)")
                    continue
                }
                fresh.merge(result) { $1 }
                coverage.merge(result) { $1 }
            }
        }

        // 4. Провинция — сумма коммун.
        var total = AreaCoverage()
        for comune in comuni {
            if let result = fresh[comune.id] { total.add(result) }
        }
        fresh[province.id] = total
        coverage[province.id] = total
        let snapshot = CoverageCache(trackIDs: ids, dataVersion: StreetsFile.dataVersion, areas: fresh)
        await Task.detached { _ = try? CoverageFile.save(snapshot) }.value
        status = .ready
        print("Areas: ready in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, calculated \(todo.count) municipalities")
    }

    /// Порядок подсчёта: сначала свой город, потом где больше поездок, потом остальные.
    private func calculationOrder(_ comuni: [Region]) -> [Region] {
        let home: Int64? = focus.flatMap { $0.level == 8 ? $0.id : $0.parentID }
        return comuni.sorted { a, b in
            if (a.id == home) != (b.id == home) { return a.id == home }
            if rides(in: a) != rides(in: b) { return rides(in: a) > rides(in: b) }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
