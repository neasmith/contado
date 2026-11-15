import Foundation
import Observation

/// Улицы города для карты в Cities: все (серым) и пройденные куски (цветом).
nonisolated struct CityStreets: Sendable {
    let cityID: Int64
    let all: [[GeoPoint]]
    let covered: [[GeoPoint]]
}

/// Режимы Places и Cities.
///   Places — где ты был: все области Италии (страна → регионы → провинции → коммуны)
///            и сколько коммун ты посетил. Данные лёгкие и качаются сами.
///   Cities — «Мои города»: проценты пройденных улиц только для выбранных городов.
///            Для каждого города качается файл его провинции.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading                                  // общий файл и границы коммун
        case counting                                 // поездки по областям
        case calculating(done: Int, total: Int)       // проценты улиц моих городов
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

    /// Сколько коммун посещено внутри области (у страны, регионов и провинций).
    struct PlaceStats: Equatable {
        var visited = 0
        var total = 0
    }

    var status: Status = .loading
    /// Город, для которого сейчас качается файл провинции.
    var downloading: String?
    var downloadError: String?
    /// Все области с контурами (у кварталов — только в скачанных провинциях).
    private(set) var regions: [Region] = []
    /// Упрощённые контуры и точки подписей для карты. Готовятся лениво: сразу — только страна,
    /// регионы и провинции (их около 130), а коммуны и кварталы — когда их показывают (ensureOutlines).
    private(set) var outlines: [Int64: AreaOutline] = [:]
    /// Растёт, когда области собраны заново (поменялись границы) — по нему камера и карта
    /// понимают, что пора обновиться.
    private(set) var regionsVersion = 0
    /// Номер области → сколько поездок через неё прошло.
    private(set) var visits: [Int64: Int] = [:]
    /// Номер страны, региона или провинции → посещённые коммуны.
    private(set) var stats: [Int64: PlaceStats] = [:]
    /// Номер города или его квартала → сколько пройдено улиц.
    private(set) var coverage: [Int64: AreaCoverage] = [:]
    /// «Мои города» — номера коммун по порядку добавления.
    private(set) var cities: [Int64] = {
        (UserDefaults.standard.array(forKey: "myCities") as? [Int]).map { $0.map { Int64($0) } } ?? []
    }()
    /// Что открыто в Places. nil — вся страна.
    var placeFocusID: Int64? = {
        let saved = UserDefaults.standard.integer(forKey: "placeFocusID")
        return saved == 0 ? nil : Int64(saved)
    }()
    /// Выбранная группировка в Places: уровень области («2» — страна, «4» — регион) → группировка.
    private(set) var placeGroupings: [String: String] = {
        UserDefaults.standard.dictionary(forKey: "placeGrouping") as? [String: String] ?? [:]
    }()
    /// Что открыто в Cities: город или его квартал. nil — список городов.
    var cityFocusID: Int64?
    /// Коммуна, на которую нажали в Cities, но её нет в «Моих городах» — для карточки «Add to My cities».
    var cityCandidateID: Int64?
    /// Улицы открытого в Cities города (nil — город не открыт или его файл ещё не скачан).
    private(set) var cityStreets: CityStreets?
    /// Тепловые карты городов: улицы, по которым ездил, и сколько поездок по каждой (StreetHeat.swift).
    /// На карте — только города, которые сейчас в «Моих городах» (myHeat).
    private(set) var heat: [Int64: CityHeat] = [:]
    /// Растёт при каждом изменении тепловых карт — по нему карта понимает, что пора перерисовать.
    private(set) var heatVersion = 0
    /// Поездки для Activities без кусков внутри городов с тепловой картой: там вместо них улицы.
    private(set) var outside: OutsidePieces?

    // Справочники, чтобы не перебирать тысячи областей на каждом шаге.
    private var byID: [Int64: Region] = [:]
    private var childrenByID: [Int64: [Region]] = [:]
    @ObservationIgnored private var index: MapIndex?
    @ObservationIgnored private var indexByID: [Int64: IndexArea] = [:]
    @ObservationIgnored private var comuniShapes: [Region] = []
    @ObservationIgnored private var packageAreas: [Int64: [Region]] = [:]   // провинция → её коммуны и кварталы
    @ObservationIgnored private var visitsKey = ""
    @ObservationIgnored private var regionsKey = ""
    @ObservationIgnored private var pendingOutlines: Set<Int64> = []      // контуры, которые сейчас готовятся
    @ObservationIgnored private var lastPackageIDs: Set<Int64> = []       // области из файлов провинций
    /// Части областей для Places уже посчитаны: у Италии это тысячи коммун, сортировать их на каждом кадре дорого.
    @ObservationIgnored private var partsCache: [String: [Region]] = [:]
    /// Рамки контуров для нажатий на карту и список всех коммун — считаем один раз.
    @ObservationIgnored private var boxCache: [Int64: GeoBox] = [:]
    @ObservationIgnored private var allComuni: [Region]?

    /// Вся работа идёт одной задачей, которая живёт сама по себе:
    /// переключение режимов её не прерывает.
    @ObservationIgnored private var streetsTask: Task<Void, Never>?
    @ObservationIgnored private var outsideTask: Task<Void, Never>?
    @ObservationIgnored private var outsideKey = ""
    @ObservationIgnored private var pipeline: Task<Void, Never>?
    @ObservationIgnored private var pipelineIDs: [String] = []
    @ObservationIgnored private var tracks: [Track] = []

    // MARK: - Области

    var country: Region? { regions.first { $0.level == 2 } }

    func area(_ id: Int64) -> Region? { byID[id] }

    func parent(of region: Region) -> Region? { region.parentID.flatMap { byID[$0] } }

    /// Части области по алфавиту. Этот порядок задаёт и цвета на карте.
    func children(of region: Region) -> [Region] { childrenByID[region.id] ?? [] }

    func rides(in region: Region) -> Int { visits[region.id] ?? 0 }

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

    /// Части области в Places — по выбранной группировке. Без кварталов.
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

    // MARK: - Cities

    var cityRegions: [Region] { cities.compactMap { byID[$0] } }

    var cityFocus: Region? { cityFocusID.flatMap { byID[$0] } }

    func isCity(_ region: Region) -> Bool { cities.contains(region.id) }

    /// Город, к которому относится область: сам город или город квартала.
    func cityOf(_ area: Region) -> Region? {
        switch area.level {
        case 8: return area
        case 10: return parent(of: area)
        default: return nil
        }
    }

    /// Тепловые карты моих городов — для карты в Activities.
    var myHeat: [CityHeat] { cities.compactMap { heat[$0] } }
    var heatKey: String { "\(heatVersion)-\(cities)" }

    func addCity(_ comune: Region) {
        guard comune.level == 8, !cities.contains(comune.id) else { return }
        cities.append(comune.id)
        saveCities()
        restart()
    }

    func removeCity(_ comune: Region) {
        cities.removeAll { $0 == comune.id }
        if let focus = cityFocus, cityOf(focus)?.id == comune.id { cityFocusID = nil }
        saveCities()
        restart()
    }

    /// Подсказки для «Add city»: коммуны, где больше всего поездок.
    var suggestedCities: [Region] {
        regions.filter { $0.level == 8 && rides(in: $0) > 0 && !cities.contains($0.id) }
            .sorted { rides(in: $0) > rides(in: $1) }
    }

    /// Поиск коммуны по названию.
    func searchCities(_ text: String) -> [Region] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return Array(regions.lazy.filter { $0.level == 8 && $0.name.localizedStandardContains(query) }.prefix(50))
    }

    private func saveCities() {
        UserDefaults.standard.set(cities.map { Int($0) }, forKey: "myCities")
    }

    /// Подготовить улицы для карты: все — из файла провинции, пройденные — из файла
    /// пройденных кусков. Вызывается, когда в Cities открыли город или квартал.
    /// force — перечитать, даже если этот город уже загружен (после нового подсчёта).
    func loadStreets(for focus: Region?, force: Bool = false) {
        guard let focus, let city = cityOf(focus) else {
            streetsTask?.cancel()
            cityStreets = nil
            return
        }
        if !force, cityStreets?.cityID == city.id { return }
        guard let owner = packageOwner(of: city), let file = indexByID[owner.id]?.package,
              MapFiles.has(file) else {
            cityStreets = nil
            return
        }
        let cityID = city.id
        streetsTask?.cancel()
        streetsTask = Task {
            let loaded = await Task.detached { () -> CityStreets? in
                guard let package = MapPackage(url: MapFiles.url(file)),
                      let ways = package.streets(comune: cityID) else { return nil }
                // Все улицы — тонкой линией, поэтому упрощаем до 2 м: на глаз то же, а точек меньше.
                let all: [[GeoPoint]] = ways.compactMap { way in
                    let points = stride(from: 0, to: way.coords.count - 1, by: 2).map {
                        GeoPoint(latitude: way.coords[$0], longitude: way.coords[$0 + 1])
                    }
                    return points.count >= 2 ? LineSimplifier.simplify(points, tolerance: 2) : nil
                }
                let covered = CoveredFile.load(city: cityID)?.lines ?? []
                return CityStreets(cityID: cityID, all: all, covered: covered)
            }.value
            guard !Task.isCancelled else { return }
            cityStreets = loaded
        }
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

    /// Любая коммуна Италии под точкой (нажатие в Cities на город не из списка).
    func comune(at latitude: Double, _ longitude: Double) -> Region? {
        if allComuni == nil { allComuni = regions.filter { $0.level == 8 } }
        return area(at: latitude, longitude, among: allComuni ?? [])
    }

    var cityCandidate: Region? { cityCandidateID.flatMap { byID[$0] } }

    private func shapeBox(_ area: Region) -> GeoBox? {
        if let cached = boxCache[area.id] { return cached }
        guard let box = GeoBox(around: area.rings.joined()) else { return nil }
        boxCache[area.id] = box
        return box
    }

    /// Провинция (или регион без провинций), чей файл нужен этому городу.
    private func packageOwner(of comune: Region) -> Region? {
        var current: Region? = parent(of: comune)
        while let area = current, indexByID[area.id]?.package == nil { current = parent(of: area) }
        return current
    }

    // MARK: - Подсчёт

    /// Запустить работу для этих поездок.
    /// Если для тех же поездок уже идёт или закончено — ничего не делает.
    func start(tracks: [Track]) {
        let ids = tracks.map(\.id).sorted()
        if pipeline != nil, ids == pipelineIDs { return }
        pipeline?.cancel()
        self.tracks = tracks
        pipelineIDs = ids
        pipeline = Task { await run(tracks: tracks, ids: ids) }
    }

    /// Начать заново с теми же поездками: после добавления или удаления города
    /// или по кнопке «Try again».
    func restart() {
        pipeline?.cancel()
        pipeline = nil
        start(tracks: tracks)
    }

    private func run(tracks: [Track], ids: [String]) async {
        let started = Date()

        // 0. Тепловые карты моих городов — сразу из файлов, ещё до всех загрузок.
        await loadHeat()
        guard !Task.isCancelled else { return }
        updateOutside()

        // 1. Общий файл страны: с телефона, а в первый раз — с GitHub.
        if index == nil {
            status = .loading
            do {
                let loaded = try await loadIndex()
                guard loaded.comuniFile != nil else { throw MapError.outdated }
                index = loaded
                indexByID = Dictionary(loaded.areas.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
            // Проценты улиц моих городов — тоже сразу из сохранённого, если поездки те же.
            let version = index.date
            if let saved = await Task.detached(operation: { CoverageFile.load() }).value,
               saved.dataVersion == version, saved.trackIDs == ids, coverage.isEmpty {
                coverage = saved.areas
            }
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
        await rebuildRegions(index: index)
        guard !Task.isCancelled else { return }
        await countVisits(tracks: tracks, ids: ids)
        guard !Task.isCancelled else { return }
        status = .ready     // Places готов; дальше — только мои города

        // 4. В первый раз «Мои города» — город, где больше всего поездок.
        if !UserDefaults.standard.bool(forKey: "citiesInitialized") {
            UserDefaults.standard.set(true, forKey: "citiesInitialized")
            if cities.isEmpty, let home = suggestedCities.first {
                cities = [home.id]
                saveCities()
            }
        }

        // 5. Файлы провинций для моих городов: лишние удаляем, недостающие качаем.
        var needed: [(city: Region, owner: Int64, file: String)] = []
        for city in cityRegions {
            guard let area = packageOwner(of: city), let file = indexByID[area.id]?.package else { continue }
            needed.append((city: city, owner: area.id, file: file))
        }
        var keep: Set<String> = [MapFiles.indexName]
        if let comuniFile = index.comuniFile { keep.insert(comuniFile) }
        for item in needed { keep.insert(item.file) }
        MapFiles.removeAll(except: keep)
        let before = packageAreas.count
        packageAreas = packageAreas.filter { entry in needed.contains { $0.owner == entry.key } }
        downloadError = nil

        var changed = packageAreas.count != before
        for (city, ownerID, file) in needed where packageAreas[ownerID] == nil {
            if !MapFiles.has(file) {
                downloading = city.name
                do {
                    try await MapFiles.download(file)
                } catch {
                    guard !Task.isCancelled else { return }
                    downloading = nil
                    downloadError = "Couldn't download the streets of \(city.name). \(error.localizedDescription)"
                    continue
                }
            }
            downloading = nil
            let loaded = await Task.detached { MapLoader.simplifiedAreas(package: file) }.value
            guard !Task.isCancelled else { return }
            packageAreas[ownerID] = loaded ?? []
            changed = true
        }
        downloading = nil
        if changed {
            // Появились точные контуры городов и их кварталы.
            await rebuildRegions(index: index)
            guard !Task.isCancelled else { return }
            await countVisits(tracks: tracks, ids: ids)
            guard !Task.isCancelled else { return }
        }

        // 6. Проценты улиц моих городов. Что уже посчитано для этих же поездок
        //    и этих же данных — берём из файла.
        let cache = await Task.detached { CoverageFile.load() }.value
        var fresh: [Int64: AreaCoverage] = cache?.dataVersion == index.date && cache?.trackIDs == ids
            ? (cache?.areas ?? [:]) : [:]
        coverage = fresh
        // Считаем заново, если нет процентов или нет свежего файла пройденных кусков.
        let version = index.date
        let cityIDs = needed.map { $0.city.id }
        let freshCovered = await Task.detached { () -> Set<Int64> in
            Set(cityIDs.filter { CoveredFile.isFresh(city: $0, trackIDs: ids, dataVersion: version) })
        }.value
        let todo = needed.filter { fresh[$0.city.id] == nil || !freshCovered.contains($0.city.id) }
        for (number, (city, _, file)) in todo.enumerated() {
            guard !Task.isCancelled else { return }
            status = .calculating(done: number, total: todo.count)
            let districtIDs = children(of: city).filter { $0.level == 10 }.map(\.id)
            let outline = city
            let result = await Task.detached { () -> (areas: [Int64: AreaCoverage], heat: CityHeat)? in
                guard let package = MapPackage(url: MapFiles.url(file)),
                      let full = package.areas(),
                      let exact = full.first(where: { $0.id == outline.id }),
                      let ways = package.streets(comune: outline.id) else { return nil }
                let districts = full.filter { districtIDs.contains($0.id) }
                // Поездки, привязанные к улицам раньше, берём из файла; привязываем только новые.
                let known = MatchFile.load(city: outline.id, dataVersion: version)
                let rides = tracks.map { track -> StreetCoverage.RideInput in
                    if let pieces = known[track.id] {
                        return StreetCoverage.RideInput(id: track.id, chains: [], known: pieces)
                    }
                    return StreetCoverage.RideInput(id: track.id, chains: TrackSamples.chains(of: track, inside: exact),
                                                    known: nil)
                }
                let computed = StreetCoverage.compute(comune: exact, districts: districts, ways: ways, rides: rides)
                MatchFile(dataVersion: version, rule: CoveredFile.currentVersion, rides: computed.matched)
                    .save(city: outline.id)
                // Граница города — для обрезки сырых треков в Activities; 10 м на глаз не видно.
                let border = exact.rings.map { LineSimplifier.simplify($0, tolerance: 10) }
                CoveredFile(trackIDs: ids, dataVersion: version, lines: computed.covered,
                            counts: computed.counts, border: border,
                            version: CoveredFile.currentVersion).save(city: outline.id)
                let cityHeat = CityHeat(cityID: outline.id, lines: computed.covered, counts: computed.counts,
                                        border: border)
                return (areas: computed.areas, heat: cityHeat)
            }.value
            guard !Task.isCancelled else { return }
            if let result {
                fresh.merge(result.areas) { $1 }
                coverage = fresh
                heat[city.id] = result.heat
                heatVersion += 1
                updateOutside()
                // Город открыт на карте — показываем новые пройденные куски.
                if cityStreets?.cityID == city.id || cityFocus.flatMap(cityOf)?.id == city.id {
                    loadStreets(for: city, force: true)
                }
            }
        }
        let snapshot = CoverageCache(trackIDs: ids, dataVersion: index.date, areas: fresh)
        await Task.detached { _ = try? CoverageFile.save(snapshot) }.value
        // Город открыли, пока его файл ещё качался, — теперь улицы можно показать.
        loadStreets(for: cityFocus)

        status = .ready
        print("Areas: ready in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, "
              + "\(cities.count) cities, \(todo.count) calculated")
    }

    // MARK: - Тепловая карта

    /// Тепловые карты моих городов из сохранённых файлов. Если поездки с тех пор поменялись,
    /// показываем пока старую — шаг 6 пересчитает город и заменит её.
    private func loadHeat() async {
        let missing = cities.filter { heat[$0] == nil }
        guard !missing.isEmpty else { return }
        let loaded = await Task.detached { () -> [CityHeat] in
            missing.compactMap { id in CoveredFile.load(city: id).flatMap { CityHeat(cityID: id, file: $0) } }
        }.value
        guard !loaded.isEmpty else { return }
        for item in loaded { heat[item.cityID] = item }
        heatVersion += 1
    }

    /// Пересчитать куски поездок вне городов с тепловой картой (в фоне), если поменялись
    /// поездки или тепловые карты.
    private func updateOutside() {
        let shown = myHeat
        let key = "\(pipelineIDs.hashValue)-\(heatKey)"
        guard key != outsideKey else { return }
        outsideKey = key
        outsideTask?.cancel()
        guard !shown.isEmpty else {
            outside = nil
            return
        }
        let tracks = self.tracks
        let borders = shown.map(\.border)
        outsideTask = Task {
            let pieces = await Task.detached { StreetHeat.outside(tracks: tracks, borders: borders) }.value
            guard !Task.isCancelled else { return }
            outside = OutsidePieces(key: key, pieces: pieces)
        }
    }

    /// Общий файл: сохранённый, если он нового формата (с файлом коммун), иначе свежий с GitHub.
    private func loadIndex() async throws -> MapIndex {
        if let saved = await Task.detached(operation: { MapFiles.loadIndex() }).value, saved.comuniFile != nil {
            return saved
        }
        let data = try await MapFiles.downloadIndex()
        return try await Task.detached { try JSONDecoder().decode(MapIndex.self, from: data) }.value
    }

    /// Собирает все области заново. Если файлы провинций те же — ничего не делает.
    private func rebuildRegions(index: MapIndex) async {
        let key = "\(packageAreas.keys.sorted())"
        guard key != regionsKey || regions.isEmpty else { return }
        let comuni = comuniShapes
        let packages = packageAreas
        let all = await Task.detached { MapLoader.regions(index: index, comuni: comuni, packageAreas: packages) }.value
        guard !Task.isCancelled else { return }

        // Контуры не готовим заново для всей Италии. Страна, регионы и провинции готовы с запуска;
        // у коммун и кварталов, чьи границы поменялись (подгрузился или убран файл провинции),
        // старые контуры выбрасываем — они подготовятся заново, когда их покажут.
        let packageIDs = Set(packages.values.flatMap { $0.map(\.id) })
        let changed = packageIDs.union(lastPackageIDs)
        var kept = outlines.filter { !changed.contains($0.key) }
        let top = all.filter { $0.level <= 6 && kept[$0.id] == nil }
        if !top.isEmpty {
            let made = await Task.detached { AreaOutline.outlines(for: top) }.value
            guard !Task.isCancelled else { return }
            kept.merge(made) { $1 }
        }
        setRegions(all)
        outlines = kept
        regionsKey = key
        lastPackageIDs = packageIDs
    }

    /// Поездки по областям и посещённые коммуны.
    /// Через какие коммуны (и области выше) прошла каждая поездка — хранится в файле:
    /// считаем только новые поездки, удалённые просто выпадают. Коммуны берём по упрощённым
    /// границам из файла коммун, поэтому скачанные файлы провинций на это не влияют.
    /// Кварталы моих городов (их точные границы есть только в файлах провинций) — их немного,
    /// считаем каждый раз.
    /// allowCounting = false — только взять готовое из файла, ничего не считать
    /// (при запуске, пока границы коммун ещё не загружены).
    private func countVisits(tracks: [Track], ids: [String], allowCounting: Bool = true) async {
        guard let index else { return }
        let districts = regions.filter { $0.level == 10 && $0.hasShape }
        let key = "\(ids.joined(separator: ","))|\(index.date)|\(districts.map(\.id))"
        guard key != visitsKey else { return }

        let version = index.date
        let wanted = Set(ids)
        let saved = await Task.detached { VisitsFile.load(dataVersion: version) }.value
        var perRide = saved.filter { wanted.contains($0.key) }
        let missing = tracks.filter { perRide[$0.id] == nil }
        if !missing.isEmpty {
            guard allowCounting, !comuniShapes.isEmpty else { return }
            status = .counting
            let comuni = comuniShapes
            let found = await Task.detached { () -> [String: [Int64]] in
                let base = MapLoader.regions(index: index, comuni: comuni, packageAreas: [:]).filter { $0.level <= 8 }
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
        if allowCounting, !districts.isEmpty {
            let all = tracks
            counted = await Task.detached { RegionVisits.count(tracks: all, regions: districts) }.value
            guard !Task.isCancelled else { return }
        }
        for regionIDs in perRide.values {
            for id in regionIDs { counted[id, default: 0] += 1 }
        }
        visits = counted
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
        allComuni = nil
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
}
