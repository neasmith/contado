import Foundation
import Observation

/// Режим Places — где ты был: все области Италии (страна → регионы → провинции → коммуны)
/// и сколько из них ты посетил. Данные лёгкие: общий файл страны и границы коммун качаются сами.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading                                  // общий файл и границы коммун
        case counting                                 // поездки по областям
        case ready
        case failed(String)
    }

    /// Как показывать части области в Places: у Италии — регионы, провинции или коммуны,
    /// у региона — провинции или коммуны.
    enum PlaceGrouping: String, CaseIterable, Identifiable {
        case regions, provinces, comuni

        var id: Self { self }

        var title: String {
            switch self {
            case .regions: return "Regions"
            case .provinces: return "Provinces"
            case .comuni: return "Municipalities"
            }
        }
    }

    /// Сколько частей посещено внутри области (коммун, провинций или регионов).
    struct PlaceStats: Equatable {
        var visited = 0
        var total = 0
    }

    var status: Status = .loading
    /// Все области с контурами.
    private(set) var regions: [Region] = []
    /// Упрощённые контуры и точки подписей для карты. Готовятся лениво: сразу — только страна,
    /// регионы и провинции (их около 130), а коммуны — когда их показывают (ensureOutlines).
    private(set) var outlines: [Int64: AreaOutline] = [:]
    /// Растёт, когда области собраны заново (поменялись границы) — по нему камера и карта
    /// понимают, что пора обновиться.
    private(set) var regionsVersion = 0
    /// Номер области → сколько поездок через неё прошло.
    private(set) var visits: [Int64: Int] = [:]
    /// Признак поездки (visitKey) → через какие области она прошла. Для календаря: коммуны за месяц.
    private(set) var rideVisits: [String: [Int64]] = [:]
    /// Номер страны, региона или провинции → посещённые коммуны.
    private(set) var stats: [Int64: PlaceStats] = [:]
    /// Что открыто в Places. nil — вся страна.
    var placeFocusID: Int64? = {
        let saved = UserDefaults.standard.integer(forKey: "placeFocusID")
        return saved == 0 ? nil : Int64(saved)
    }()
    /// Выбранная группировка в Places: уровень области («2» — страна, «4» — регион) → группировка.
    private(set) var placeGroupings: [String: String] = {
        UserDefaults.standard.dictionary(forKey: "placeGrouping") as? [String: String] ?? [:]
    }()

    // Справочники, чтобы не перебирать тысячи областей на каждом шаге.
    private var byID: [Int64: Region] = [:]
    private var childrenByID: [Int64: [Region]] = [:]
    @ObservationIgnored private var index: MapIndex?
    @ObservationIgnored private var comuniShapes: [Region] = []
    @ObservationIgnored private var hasComuniShapes = false              // области уже собраны с границами коммун
    @ObservationIgnored private var visitsKey = ""
    @ObservationIgnored private var pendingOutlines: Set<Int64> = []      // контуры, которые сейчас готовятся
    /// Части областей для Places уже посчитаны: у Италии это тысячи коммун, сортировать их на каждом кадре дорого.
    @ObservationIgnored private var partsCache: [String: [Region]] = [:]
    /// Рамки контуров для нажатий на карту — считаем один раз.
    @ObservationIgnored private var boxCache: [Int64: GeoBox] = [:]

    /// Вся работа идёт одной задачей, которая живёт сама по себе:
    /// переключение режимов её не прерывает.
    @ObservationIgnored private var pipeline: Task<Void, Never>?
    @ObservationIgnored private var pipelineIDs: [String] = []
    @ObservationIgnored private var tracks: [Track] = []
    @ObservationIgnored private var cleanedUp = false

    // MARK: - Области

    var country: Region? { regions.first { $0.level == 2 } }

    func area(_ id: Int64) -> Region? { byID[id] }

    func parent(of region: Region) -> Region? { region.parentID.flatMap { byID[$0] } }

    /// Части области по алфавиту. Этот порядок задаёт и цвета на карте.
    func children(of region: Region) -> [Region] { childrenByID[region.id] ?? [] }

    func rides(in region: Region) -> Int { visits[region.id] ?? 0 }

    /// Коммуны, через которые прошли эти поездки. Пока Places не посчитан — пусто.
    func comuni(of tracks: [Track]) -> Set<Int64> {
        var result = Set<Int64>()
        for track in tracks {
            for id in rideVisits[track.visitKey] ?? [] where byID[id]?.level == 8 {
                result.insert(id)
            }
        }
        return result
    }

    /// Сама область, если у неё есть контур, иначе ближайшая область выше, у которой он есть.
    func shaped(_ region: Region) -> Region? {
        var current: Region? = region
        while let area = current, !area.hasShape { current = parent(of: area) }
        return current
    }

    // MARK: - Places

    var placeFocus: Region? { placeFocusID.flatMap { byID[$0] } ?? country }

    func setPlaceFocus(_ region: Region) {
        placeFocusID = region.id
        UserDefaults.standard.set(Int(region.id), forKey: "placeFocusID")
    }

    /// Какие группировки можно выбрать у области. У провинции и у региона без провинций
    /// (Валле-д'Аоста) выбора нет — там сразу коммуны.
    func groupingOptions(of region: Region) -> [PlaceGrouping] {
        switch region.level {
        case 2: return [.regions, .provinces, .comuni]
        case 4: return children(of: region).contains { $0.level == 6 } ? [.provinces, .comuni] : []
        default: return []
        }
    }

    /// Выбранная группировка (по умолчанию — первая: регионы у Италии, провинции у региона).
    func grouping(of region: Region) -> PlaceGrouping? {
        let options = groupingOptions(of: region)
        if let saved = placeGroupings[String(region.level)].flatMap(PlaceGrouping.init(rawValue:)),
           options.contains(saved) {
            return saved
        }
        return options.first
    }

    func setGrouping(_ grouping: PlaceGrouping, of region: Region) {
        placeGroupings[String(region.level)] = grouping.rawValue
        UserDefaults.standard.set(placeGroupings, forKey: "placeGrouping")
    }

    /// Части области в Places — по выбранной группировке.
    func placeParts(of region: Region) -> [Region] {
        let chosen = grouping(of: region)
        let key = "\(region.id)-\(chosen?.rawValue ?? "")"
        if let cached = partsCache[key] { return cached }
        let parts: [Region]
        switch chosen {
        case .regions?:
            parts = children(of: region).filter { $0.level == 4 }
        case .provinces?:
            parts = provinces(in: region)
        case .comuni?:
            parts = sortedByName(descendants(of: region, level: 8))
        case nil:
            parts = children(of: region).filter { $0.level <= 8 }
        }
        partsCache[key] = parts
        return parts
    }

    /// Что рисовать на карте в Places. Коммуны всей Италии — только посещённые:
    /// 8 тысяч границ разом карта не потянет, да и смотреть на них незачем.
    func placeMapParts(of region: Region) -> [Region] {
        let parts = placeParts(of: region)
        if region.level == 2 && grouping(of: region) == .comuni {
            return parts.filter { rides(in: $0) > 0 }
        }
        return parts
    }

    /// Сколько посещено частей области одного вида: коммун, провинций или регионов.
    /// У области без таких частей — nil.
    func partStats(of region: Region, _ kind: PlaceGrouping) -> PlaceStats? {
        let parts: [Region]
        switch kind {
        case .comuni:
            return stats[region.id]
        case .provinces:
            guard region.level <= 4 else { return nil }
            parts = provinces(in: region)
        case .regions:
            guard region.level == 2 else { return nil }
            parts = children(of: region).filter { $0.level == 4 }
        }
        guard !parts.isEmpty else { return nil }
        return PlaceStats(visited: parts.filter { rides(in: $0) > 0 }.count, total: parts.count)
    }

    /// Провинции внутри области. У региона без провинций (Валле-д'Аоста) вместо них — сам регион.
    private func provinces(in region: Region) -> [Region] {
        if region.level == 4 { return children(of: region).filter { $0.level == 6 } }
        var result: [Region] = []
        for part in children(of: region) where part.level == 4 {
            let inside = children(of: part).filter { $0.level == 6 }
            result += inside.isEmpty ? [part] : inside
        }
        return sortedByName(result)
    }

    /// Все области нужного уровня внутри области, на любой глубине.
    private func descendants(of region: Region, level: Int) -> [Region] {
        var result: [Region] = []
        var queue = children(of: region)
        while let next = queue.popLast() {
            if next.level == level {
                result.append(next)
            } else if next.level < level {
                queue += children(of: next)
            }
        }
        return result
    }

    private func sortedByName(_ list: [Region]) -> [Region] {
        list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Посещённые области среди частей — их Places подсвечивает на карте.
    func visitedIDs(among areas: [Region]) -> Set<Int64> {
        Set(areas.filter { rides(in: $0) > 0 }.map(\.id))
    }

    /// Подготовить контуры для карты тем областям, которые сейчас на экране (ленивая подготовка).
    /// Считается в фоне; готовые контуры запоминаются и второй раз не считаются.
    func ensureOutlines(for areas: [Region]) {
        let missing = areas.filter { $0.hasShape && outlines[$0.id] == nil && !pendingOutlines.contains($0.id) }
        guard !missing.isEmpty else { return }
        let ids = Set(missing.map(\.id))
        pendingOutlines.formUnion(ids)
        let version = regionsVersion
        Task {
            let made = await Task.detached { AreaOutline.outlines(for: missing) }.value
            pendingOutlines.subtract(ids)
            // Пока считали, области собрали заново — эти контуры устарели, их попросят снова.
            guard version == regionsVersion else { return }
            outlines.merge(made) { $1 }
        }
    }

    /// Какая из областей под точкой (нажатие на карту). Проверяем по границам самих областей,
    /// поэтому для этого не нужно рисовать все коммуны. Сначала грубо — по рамке, потом точно.
    func area(at latitude: Double, _ longitude: Double, among areas: [Region]) -> Region? {
        for area in areas where area.hasShape {
            guard let box = shapeBox(area),
                  latitude >= box.minLatitude, latitude <= box.maxLatitude,
                  longitude >= box.minLongitude, longitude <= box.maxLongitude else { continue }
            if RegionShape(rings: area.rings).contains(latitude: latitude, longitude: longitude) {
                return area
            }
        }
        return nil
    }

    private func shapeBox(_ area: Region) -> GeoBox? {
        if let cached = boxCache[area.id] { return cached }
        guard let box = GeoBox(around: area.rings.joined()) else { return nil }
        boxCache[area.id] = box
        return box
    }

    // MARK: - Подсчёт

    /// Запустить работу для этих поездок.
    /// Если для тех же поездок уже идёт или закончено — ничего не делает.
    /// Поездку узнаём по visitKey: после восстановления пропуска он другой, и поездка пересчитается.
    func start(tracks: [Track]) {
        let ids = tracks.map(\.visitKey).sorted()
        if pipeline != nil, ids == pipelineIDs { return }
        pipeline?.cancel()
        self.tracks = tracks
        pipelineIDs = ids
        pipeline = Task { await run(tracks: tracks, ids: ids) }
    }

    /// Начать заново с теми же поездками: по кнопке «Try again».
    func restart() {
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
                let loaded = try await loadIndex()
                guard loaded.comuniFile != nil else { throw MapError.outdated }
                index = loaded
            } catch {
                guard !Task.isCancelled else { return }
                status = .failed("Couldn't download the map of Italy. \(error.localizedDescription)")
                pipeline = nil
                return
            }
        }
        guard let index = self.index else { return }

        // 2. Сразу — список областей (контуры есть у страны, регионов и провинций) и посещённые
        //    из файла, если все поездки там уже посчитаны. Places готов, пока грузятся границы коммун.
        if regions.isEmpty {
            let quick = index.areas.map(\.region)
            let shapes = await Task.detached { AreaOutline.outlines(for: quick) }.value
            guard !Task.isCancelled else { return }
            setRegions(quick)
            outlines = shapes
            await countVisits(tracks: tracks, ids: ids, allowCounting: false)
            guard !Task.isCancelled else { return }
            if !visitsKey.isEmpty { status = .ready }
        }

        // 3. Границы всех коммун (тяжелее), все области с контурами и поездки по ним.
        if comuniShapes.isEmpty {
            do {
                guard let comuniFile = index.comuniFile else { throw MapError.outdated }
                if !MapFiles.has(comuniFile) {
                    status = .loading
                    try await MapFiles.download(comuniFile)
                }
                comuniShapes = await Task.detached { MapLoader.comuni(file: comuniFile) }.value ?? []
            } catch {
                guard !Task.isCancelled else { return }
                status = .failed("Couldn't download the map of Italy. \(error.localizedDescription)")
                pipeline = nil
                return
            }
        }
        await buildRegions(index: index)
        guard !Task.isCancelled else { return }
        await countVisits(tracks: tracks, ids: ids)
        guard !Task.isCancelled else { return }
        status = .ready

        // 4. Один раз за запуск — уборка того, что осталось от прежних версий.
        if !cleanedUp {
            cleanedUp = true
            var keep: Set<String> = [MapFiles.indexName]
            if let comuniFile = index.comuniFile { keep.insert(comuniFile) }
            await Task.detached { AreaStore.removeLeftovers(keepMaps: keep) }.value
            UserDefaults.standard.removeObject(forKey: "myCities")
            UserDefaults.standard.removeObject(forKey: "citiesInitialized")
        }

        print("Areas: ready in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    }

    /// Общий файл: сохранённый, если он нового формата (с файлом коммун), иначе свежий с GitHub.
    private func loadIndex() async throws -> MapIndex {
        if let saved = await Task.detached(operation: { MapFiles.loadIndex() }).value, saved.comuniFile != nil {
            return saved
        }
        let data = try await MapFiles.downloadIndex()
        return try await Task.detached { try JSONDecoder().decode(MapIndex.self, from: data) }.value
    }

    /// Все области с границами коммун. Собираются один раз, когда загрузились границы коммун.
    private func buildRegions(index: MapIndex) async {
        guard !hasComuniShapes else { return }
        let comuni = comuniShapes
        let all = await Task.detached { MapLoader.regions(index: index, comuni: comuni) }.value
        guard !Task.isCancelled else { return }
        // Страна, регионы и провинции готовы с шага 2; контуры коммун подготовятся, когда их покажут.
        var kept = outlines
        let top = all.filter { $0.level <= 6 && kept[$0.id] == nil }
        if !top.isEmpty {
            let made = await Task.detached { AreaOutline.outlines(for: top) }.value
            guard !Task.isCancelled else { return }
            kept.merge(made) { $1 }
        }
        setRegions(all)
        outlines = kept
        hasComuniShapes = true
    }

    /// Поездки по областям и посещённые коммуны.
    /// Через какие коммуны (и области выше) прошла каждая поездка — хранится в файле:
    /// считаем только новые поездки, удалённые просто выпадают.
    /// allowCounting = false — только взять готовое из файла, ничего не считать
    /// (при запуске, пока границы коммун ещё не загружены).
    private func countVisits(tracks: [Track], ids: [String], allowCounting: Bool = true) async {
        guard let index else { return }
        let key = "\(ids.joined(separator: ","))|\(index.date)"
        guard key != visitsKey else { return }

        let version = index.date
        let wanted = Set(ids)
        let saved = await Task.detached { VisitsFile.load(dataVersion: version) }.value
        var perRide = saved.filter { wanted.contains($0.key) }
        let missing = tracks.filter { perRide[$0.visitKey] == nil }
        if !missing.isEmpty {
            guard allowCounting, !comuniShapes.isEmpty else { return }
            status = .counting
            let comuni = comuniShapes
            let found = await Task.detached { () -> [String: [Int64]] in
                let base = MapLoader.regions(index: index, comuni: comuni).filter { $0.level <= 8 }
                return RegionVisits.perTrack(tracks: missing, regions: base)
            }.value
            guard !Task.isCancelled else { return }
            perRide.merge(found) { $1 }
        }
        if perRide.count != saved.count || !missing.isEmpty {
            let file = VisitsFile(dataVersion: version, rides: perRide)
            await Task.detached { file.save() }.value
        }

        var counted: [Int64: Int] = [:]
        for regionIDs in perRide.values {
            for id in regionIDs { counted[id, default: 0] += 1 }
        }
        visits = counted
        rideVisits = perRide
        visitsKey = key

        // Посещённые коммуны — во все области выше: провинцию, регион, страну.
        var result: [Int64: PlaceStats] = [:]
        for comune in regions where comune.level == 8 {
            var current = parent(of: comune)
            while let area = current {
                result[area.id, default: PlaceStats()].total += 1
                if rides(in: comune) > 0 { result[area.id, default: PlaceStats()].visited += 1 }
                current = parent(of: area)
            }
        }
        stats = result
    }

    /// Запоминаем области и строим справочники.
    private func setRegions(_ all: [Region]) {
        regions = all
        regionsVersion += 1
        boxCache = [:]
        partsCache = [:]
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [Int64: [Region]] = [:]
        for area in all {
            if let parent = area.parentID { children[parent, default: []].append(area) }
        }
        for key in children.keys {
            children[key]?.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        childrenByID = children
    }

    /// Уборка после прежних версий: файлы провинций (их качали для Cities) и посчитанные
    /// проценты улиц, привязка поездок к улицам и тепловая карта — всё это больше не нужно.
    nonisolated private static func removeLeftovers(keepMaps: Set<String>) {
        MapFiles.removeAll(except: keepMaps)
        let folder = URL.documentsDirectory.appending(path: "Areas", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            let name = file.lastPathComponent
            if name == "coverage.json" || name.hasPrefix("covered-") || name.hasPrefix("matched-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
