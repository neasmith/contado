import Foundation
import Observation

/// Режим Streets: все области страны (Италия → регионы → провинции → коммуны → кварталы),
/// скачанные регионы, проценты пройденных улиц и какую область пользователь сейчас смотрит.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading                                  // общий файл страны
        case counting                                 // поездки по областям
        case calculating(done: Int, total: Int)       // проценты улиц
        case ready
        case failed(String)
    }

    /// Что сейчас скачивается.
    struct DownloadState: Equatable {
        var name: String
        var done: Int
        var total: Int
    }

    var status: Status = .loading
    var downloadState: DownloadState?
    var downloadError: String?
    /// Все области. У коммун и кварталов нескачанных регионов контуров нет.
    private(set) var regions: [Region] = []
    /// Упрощённые контуры и точки подписей для карты.
    private(set) var outlines: [Int64: AreaOutline] = [:]
    /// Номер области → сколько поездок через неё прошло.
    private(set) var visits: [Int64: Int] = [:]
    /// Номер области → сколько в ней пройдено улиц (для нескачанных — 0 из общей длины).
    private(set) var coverage: [Int64: AreaCoverage] = [:]
    /// Регионы, чьи файлы скачаны.
    private(set) var downloaded: Set<Int64> = []
    /// Область, которую выбрал пользователь. Запоминается между запусками.
    var focusID: Int64? = {
        let saved = UserDefaults.standard.integer(forKey: "areaFocusID")
        return saved == 0 ? nil : Int64(saved)
    }()

    // Справочники, чтобы не перебирать тысячи областей на каждом шаге.
    @ObservationIgnored private var index: MapIndex?
    @ObservationIgnored private var indexByID: [Int64: IndexArea] = [:]
    private var byID: [Int64: Region] = [:]
    private var childrenByID: [Int64: [Region]] = [:]
    private var regionOwner: [Int64: Int64] = [:]     // область → её регион
    @ObservationIgnored private var packageAreas: [Int64: [Region]] = [:]  // контуры коммун скачанных регионов
    /// Посчитанные проценты коммун и кварталов (из них складываются все остальные).
    @ObservationIgnored private var computed: [Int64: AreaCoverage] = [:]

    /// Вся работа идёт одной задачей, которая живёт сама по себе:
    /// переключение режимов её не прерывает.
    @ObservationIgnored private var pipeline: Task<Void, Never>?
    @ObservationIgnored private var pipelineIDs: [String] = []
    @ObservationIgnored private var tracks: [Track] = []
    @ObservationIgnored private var downloader: Task<Void, Never>?

    // MARK: - Области

    var country: Region? { regions.first { $0.level == 2 } }

    /// Что сейчас на экране. Пока пользователь ничего не выбрал — самая мелкая область,
    /// где больше всего поездок: обычно это свой город.
    var focus: Region? {
        if let focusID, let chosen = byID[focusID] { return chosen }
        guard !visits.isEmpty || status == .ready else { return nil }
        for level in [8, 6, 4] {
            if let best = regions.filter({ $0.level == level }).max(by: { rides(in: $0) < rides(in: $1) }),
               rides(in: best) > 0 {
                return best
            }
        }
        return country
    }

    func setFocus(_ region: Region) {
        focusID = region.id
        UserDefaults.standard.set(Int(region.id), forKey: "areaFocusID")
    }

    func parent(of region: Region) -> Region? {
        region.parentID.flatMap { byID[$0] }
    }

    /// Части области по алфавиту. Этот порядок задаёт и цвета на карте.
    func children(of region: Region) -> [Region] { childrenByID[region.id] ?? [] }

    func rides(in region: Region) -> Int { visits[region.id] ?? 0 }

    /// Сама область, если у неё есть контур, иначе ближайшая область выше, у которой он есть.
    /// Нужна камере: к коммуне нескачанного региона летим, показывая её провинцию.
    func shaped(_ region: Region) -> Region? {
        var current: Region? = region
        while let area = current, !area.hasShape { current = parent(of: area) }
        return current
    }

    // MARK: - Скачивание

    /// Регион, в который входит область (у страны — нет).
    func regionOf(_ area: Region) -> Region? {
        if area.level == 4 { return area }
        return regionOwner[area.id].flatMap { byID[$0] }
    }

    /// Есть ли данные улиц: у страны — если скачан хоть один регион.
    func isDownloaded(_ area: Region) -> Bool {
        if area.level == 2 { return !downloaded.isEmpty }
        return regionOf(area).map { downloaded.contains($0.id) } ?? false
    }

    func packageSize(of region: Region) -> Int { indexByID[region.id]?.packageSize ?? 0 }

    var allRegions: [Region] { country.map { children(of: $0) } ?? [] }

    /// Регионы, где есть поездки, но улицы ещё не скачаны.
    var suggested: [Region] {
        allRegions.filter { rides(in: $0) > 0 && !downloaded.contains($0.id) }
    }

    var isDownloading: Bool { downloadState != nil }

    /// Скачать регионы по очереди. Когда всё скачано — пересчитать проценты.
    func download(_ targets: [Region]) {
        guard downloader == nil else { return }
        let queue = targets.filter { $0.level == 4 && !downloaded.contains($0.id) }
            .compactMap { region in indexByID[region.id]?.package.map { (region, $0) } }
        guard !queue.isEmpty else { return }
        downloadError = nil
        downloader = Task {
            for (number, (region, file)) in queue.enumerated() {
                downloadState = DownloadState(name: region.name, done: number, total: queue.count)
                do {
                    try await MapFiles.downloadPackage(file)
                    downloaded.insert(region.id)
                } catch {
                    downloadError = error.localizedDescription
                    break
                }
            }
            downloadState = nil
            downloader = nil
            restart()
        }
    }

    func delete(_ region: Region) {
        guard let file = indexByID[region.id]?.package else { return }
        MapFiles.deletePackage(file)
        downloaded.remove(region.id)
        packageAreas[region.id] = nil
        restart()
    }

    // MARK: - Подсчёт

    /// Запустить подсчёт для этих поездок.
    /// Если для тех же поездок уже идёт или закончено — ничего не делает.
    func start(tracks: [Track]) {
        let ids = tracks.map(\.id).sorted()
        if pipeline != nil, ids == pipelineIDs { return }
        pipeline?.cancel()
        self.tracks = tracks
        pipelineIDs = ids
        pipeline = Task { await run(tracks: tracks, ids: ids) }
    }

    /// Начать заново с теми же поездками: после скачивания или удаления региона.
    private func restart() {
        pipeline?.cancel()
        pipeline = nil
        start(tracks: tracks)
    }

    private func run(tracks: [Track], ids: [String]) async {
        let started = Date()

        // 1. Общий файл страны: с телефона, а в первый раз — с GitHub.
        if index == nil {
            status = .loading
            do {
                index = try await loadIndex()
            } catch {
                guard !Task.isCancelled else { return }
                status = .failed("Couldn't download the map of Italy. \(error.localizedDescription)")
                pipeline = nil
                return
            }
        }
        guard let index = self.index else { return }
        if indexByID.isEmpty {
            indexByID = Dictionary(index.areas.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        // 2. Все области + контуры коммун скачанных регионов.
        let packages = index.areas.filter { $0.level == 4 }
            .compactMap { item in item.package.map { (item.id, $0) } }
        let present = Set(packages.filter { MapFiles.hasPackage($0.1) }.map { $0.0 })
        for (regionID, file) in packages where present.contains(regionID) && packageAreas[regionID] == nil {
            let loaded = await Task.detached { MapLoader.simplifiedAreas(regionPackage: file) }.value
            guard !Task.isCancelled else { return }
            packageAreas[regionID] = loaded ?? []
        }
        packageAreas = packageAreas.filter { present.contains($0.key) }
        downloaded = present
        let areas = packageAreas
        let all = await Task.detached { MapLoader.regions(index: index, packageAreas: areas) }.value
        let shapes = await Task.detached { AreaOutline.outlines(for: all) }.value
        guard !Task.isCancelled else { return }
        setRegions(all)
        outlines = shapes

        // 3. Сколько поездок прошло через каждую область.
        status = .counting
        let counted = await Task.detached { RegionVisits.count(tracks: tracks, regions: all) }.value
        guard !Task.isCancelled else { return }
        visits = counted

        // 4. Проценты коммун скачанных регионов. Что уже посчитано для этих же поездок
        //    и этих же данных — берём из файла.
        let cache = await Task.detached { CoverageFile.load() }.value
        var fresh: [Int64: AreaCoverage] = cache?.dataVersion == index.date && cache?.trackIDs == ids
            ? (cache?.areas ?? [:]) : [:]
        computed = fresh
        aggregate()

        let work = present.compactMap { byID[$0] }.map { region in
            (region, comuni(in: region).filter { fresh[$0.id] == nil })
        }.filter { !$0.1.isEmpty }.sorted { rides(in: $0.0) > rides(in: $1.0) }   // свой регион первым
        let total = work.reduce(0) { $0 + $1.1.count }
        var done = 0
        // Пока считаем, панель обновляем не чаще двух раз в секунду: иначе она перерисовывается
        // после каждой коммуны и всё тормозит.
        var lastShown = Date.distantPast
        func show(force: Bool = false) {
            guard force || Date().timeIntervalSince(lastShown) > 0.5 else { return }
            lastShown = Date()
            status = .calculating(done: done, total: total)
            computed = fresh
            aggregate()
        }
        for (region, todo) in work {
            guard let file = indexByID[region.id]?.package else { continue }
            show()
            let samples = await Task.detached { TrackSamples.make(from: tracks, inside: region) }.value
            let occupied = Self.occupiedCells(samples)
            var needFull: [Region] = []
            // Коммуны, где поездок не было: улицы не читаем — 0 из общей длины по общему файлу.
            for comune in todo {
                if Self.touches(comune, occupied) {
                    needFull.append(comune)
                } else {
                    for area in [comune] + children(of: comune) {
                        fresh[area.id] = indexCoverage(area)
                    }
                    done += 1
                }
            }
            if !needFull.isEmpty {
                // Точные границы — из файла региона, один раз на регион.
                let ordered = needFull.sorted { rides(in: $0) > rides(in: $1) }
                let districtsOf = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, children(of: $0).map(\.id)) })
                let package = MapPackage(url: MapFiles.packageURL(file))
                let full = await Task.detached { package?.areas() ?? [] }.value
                let fullByID = Dictionary(full.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for comune in ordered {
                    guard !Task.isCancelled else { return }
                    show()
                    guard let exact = fullByID[comune.id], let package else { done += 1; continue }
                    let districts = (districtsOf[comune.id] ?? []).compactMap { fullByID[$0] }
                    let result = await Task.detached { () -> [Int64: AreaCoverage]? in
                        guard let ways = package.streets(comune: exact.id) else { return nil }
                        return StreetCoverage.compute(comune: exact, districts: districts, ways: ways, samples: samples)
                    }.value
                    guard !Task.isCancelled else { return }
                    if let result { fresh.merge(result) { $1 } }
                    done += 1
                }
            }
            show(force: true)
            let snapshot = CoverageCache(trackIDs: ids, dataVersion: index.date, areas: fresh)
            await Task.detached { _ = try? CoverageFile.save(snapshot) }.value
        }

        status = .ready
        print("Areas: ready in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, "
              + "\(present.count) regions downloaded, \(total) municipalities calculated")
    }

    private func loadIndex() async throws -> MapIndex {
        if let saved = await Task.detached(operation: { MapFiles.loadIndex() }).value {
            return saved
        }
        let data = try await MapFiles.downloadIndex()
        return try await Task.detached { try JSONDecoder().decode(MapIndex.self, from: data) }.value
    }

    /// Запоминаем области и строим справочники.
    private func setRegions(_ all: [Region]) {
        regions = all
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [Int64: [Region]] = [:]
        for area in all {
            if let parent = area.parentID { children[parent, default: []].append(area) }
        }
        for key in children.keys {
            children[key]?.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        childrenByID = children
        var owner: [Int64: Int64] = [:]
        for area in all where area.level > 4 {
            var current = area.parentID.flatMap { byID[$0] }
            while let step = current, step.level != 4 { current = step.parentID.flatMap { byID[$0] } }
            if let region = current { owner[area.id] = region.id }
        }
        regionOwner = owner
    }

    /// Все коммуны региона: через провинции и напрямую (в Валле-д'Аосте провинций нет).
    private func comuni(in region: Region) -> [Region] {
        var result: [Region] = []
        for child in children(of: region) {
            if child.level == 8 { result.append(child) }
            if child.level == 6 { result += children(of: child).filter { $0.level == 8 } }
        }
        return result
    }

    /// Нескачанная или нетронутая область: пройдено 0 из общей длины по общему файлу.
    private func indexCoverage(_ area: Region) -> AreaCoverage {
        let item = indexByID[area.id]
        return AreaCoverage(total: item?.total ?? 0, covered: 0, streets: item?.streets ?? 0, streetsDone: 0)
    }

    /// Проценты всех областей: у коммун и кварталов — посчитанные (или 0 из общей длины),
    /// у провинций, регионов и страны — суммы их частей.
    private func aggregate() {
        var result: [Int64: AreaCoverage] = [:]
        func value(_ area: Region) -> AreaCoverage {
            if let known = result[area.id] { return known }
            let answer: AreaCoverage
            if area.level >= 8 {
                if isDownloaded(area), let known = computed[area.id] {
                    answer = known
                } else {
                    answer = indexCoverage(area)
                }
            } else {
                var sum = AreaCoverage()
                for child in children(of: area) where child.level <= 8 { sum.add(value(child)) }
                answer = sum
            }
            result[area.id] = answer
            return answer
        }
        for area in regions { _ = value(area) }
        coverage = result
    }

    // MARK: - Быстрая проверка «были ли тут поездки»

    /// Клетки 0,01° × 0,01° (около 1 км), где есть точки треков.
    nonisolated private static func occupiedCells(_ samples: [TrackSample]) -> Set<Int64> {
        var cells = Set<Int64>()
        for sample in samples {
            cells.insert(cellKey(Int((sample.latitude * 100).rounded(.down)), Int((sample.longitude * 100).rounded(.down))))
        }
        return cells
    }

    nonisolated private static func cellKey(_ row: Int, _ column: Int) -> Int64 {
        Int64(row) << 32 | Int64(UInt32(bitPattern: Int32(column)))
    }

    /// Есть ли точки треков в прямоугольнике коммуны.
    nonisolated private static func touches(_ comune: Region, _ cells: Set<Int64>) -> Bool {
        guard comune.hasShape, !cells.isEmpty else { return false }
        let points = comune.rings.joined()
        let lats = points.map(\.latitude), lons = points.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return false }
        for row in Int((minLat * 100).rounded(.down))...Int((maxLat * 100).rounded(.down)) {
            for column in Int((minLon * 100).rounded(.down))...Int((maxLon * 100).rounded(.down)) {
                if cells.contains(cellKey(row, column)) { return true }
            }
        }
        return false
    }
}
