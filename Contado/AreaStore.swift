import Foundation
import Observation

/// Режим Places — где ты был: скачанные страны (страна → регионы → провинции → коммуны)
/// и сколько из них ты посетил. Человек сам выбирает, какие страны скачать (как в Organic Maps):
/// приложение ставится без стран. Данные лёгкие: общий файл страны и границы её коммун.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading                                  // общие файлы и границы коммун
        case counting                                 // поездки по областям
        case ready
        case failed(String)
    }

    /// Как показывать части области в Places: у страны — регионы, провинции или коммуны,
    /// у региона — провинции или коммуны. Как они называются, у каждой страны своё (levelName).
    enum PlaceGrouping: String, CaseIterable, Identifiable {
        case regions, provinces, comuni

        var id: Self { self }

        var level: Int {
            switch self {
            case .regions: return 4
            case .provinces: return 6
            case .comuni: return 8
            }
        }
    }

    /// Сколько частей посещено внутри области (коммун, провинций или регионов).
    struct PlaceStats: Equatable {
        var visited = 0
        var total = 0
    }

    var status: Status = MapFiles.installed().isEmpty ? .ready : .loading
    /// Все области всех скачанных стран с контурами.
    private(set) var regions: [Region] = []
    /// Упрощённые контуры и точки подписей для карты. Готовятся лениво: сразу — только страны,
    /// регионы и провинции, а коммуны — когда их показывают (ensureOutlines).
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
    /// Что открыто в Places. nil — список твоих стран.
    var placeFocusID: Int64? = {
        let saved = UserDefaults.standard.object(forKey: "placeFocusID") as? Int
        return saved.map(Int64.init)
    }()
    /// Выбранная группировка в Places: уровень области («2» — страна, «4» — регион) → группировка.
    private(set) var placeGroupings: [String: String] = {
        UserDefaults.standard.dictionary(forKey: "placeGrouping") as? [String: String] ?? [:]
    }()

    // MARK: Страны

    /// Скачанные страны (коды, «IT»).
    private(set) var installed: [String] = MapFiles.installed()
    /// Какие страны сейчас качаются.
    private(set) var downloading: Set<String> = []
    /// Не скачалась: код → что случилось.
    private(set) var downloadErrors: [String: String] = [:]
    /// Список стран с GitHub (последний скачанный — с телефона, пока качается свежий).
    private(set) var catalog: CountryCatalog? = MapFiles.savedCatalog()
    private(set) var catalogError: String?
    private(set) var isLoadingCatalog = false
    @ObservationIgnored private var catalogLoadedAt: Date?
    /// Где какая коммуна — для названий поездок. Готов, когда загружены границы коммун всех скачанных стран.
    private(set) var placeFinder: PlaceFinder?
    /// Растёт, когда placeFinder собран заново (скачали или удалили страну) — пора подобрать названия.
    private(set) var placeFinderVersion = 0
    @ObservationIgnored private var finderKey = ""
    /// В каких странах из списка твои поездки: код → сколько поездок.
    private(set) var ridesByCountry: [String: Int] = [:]
    @ObservationIgnored private var ridesByCountryKey = ""

    // Справочники, чтобы не перебирать тысячи областей на каждом шаге.
    private var byID: [Int64: Region] = [:]
    private var childrenByID: [Int64: [Region]] = [:]
    /// Номер страны → её код; код → общий файл.
    private var codeByCountryID: [Int64: String] = [:]
    private var indexes: [String: MapIndex] = [:]
    @ObservationIgnored private var comuniShapes: [String: [Region]] = [:]
    /// Для каких стран (и каких версий данных) собраны области и есть ли в них границы коммун.
    @ObservationIgnored private var regionsKey = ""
    @ObservationIgnored private var visitsKey = ""
    @ObservationIgnored private var pendingOutlines: Set<Int64> = []      // контуры, которые сейчас готовятся
    /// Части областей для Places уже посчитаны: у страны это тысячи коммун, сортировать их на каждом кадре дорого.
    @ObservationIgnored private var partsCache: [String: [Region]] = [:]
    /// Рамки контуров для нажатий на карту — считаем один раз.
    @ObservationIgnored private var boxCache: [Int64: GeoBox] = [:]

    /// Вся работа идёт одной задачей, которая живёт сама по себе:
    /// переключение режимов её не прерывает.
    @ObservationIgnored private var pipeline: Task<Void, Never>?
    @ObservationIgnored private var pipelineKey = ""
    @ObservationIgnored private var tracks: [Track] = []
    @ObservationIgnored private var cleanedUp = false

    // MARK: - Области

    /// Скачанные страны по алфавиту (обновляются вместе с областями).
    private(set) var countries: [Region] = []

    var hasCountries: Bool { !installed.isEmpty }

    /// Поездки уже разложены по областям (для календаря и обзора). Без стран — нечего раскладывать.
    var isCounted: Bool { !visitsKey.isEmpty }

    func area(_ id: Int64) -> Region? { byID[id] }

    func parent(of region: Region) -> Region? { region.parentID.flatMap { byID[$0] } }

    /// Страна, в которой лежит область (у страны — она сама).
    func country(of region: Region) -> Region? {
        var current: Region? = region
        while let area = current, area.level != 2 { current = parent(of: area) }
        return current
    }

    /// Код страны области: «IT».
    func countryCode(of region: Region) -> String? {
        country(of: region).flatMap { codeByCountryID[$0.id] }
    }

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

    /// Куда смотреть камере: на область, на основную часть страны (без заморских земель),
    /// на все страны сразу (nil — список стран).
    func cameraBox(for focus: Region?) -> GeoBox? {
        guard let focus else {
            return countries.compactMap { cameraBox(for: $0) }.reduce(GeoBox?.none) { $0?.union($1) ?? $1 }
        }
        if focus.level == 2, let code = codeByCountryID[focus.id], let box = indexes[code]?.cameraBox {
            return box.padded(fraction: 0.05, meters: 0)
        }
        return shaped(focus)?.box
    }

    // MARK: - Названия

    /// Как называются области этого уровня в стране области: «Region», «Departments», «Counties» (нижний
    /// уровень в США). Нет названия в файле страны — общее: Regions, Provinces, Municipalities.
    func levelName(_ level: Int, in region: Region, plural: Bool) -> String {
        if level == 2 { return plural ? "Countries" : "Country" }
        let names = countryCode(of: region).flatMap { indexes[$0]?.levelNames } ?? []
        if let name = names.first(where: { $0.level == level }) { return plural ? name.many : name.one }
        switch level {
        case 4: return plural ? "Regions" : "Region"
        case 6: return plural ? "Provinces" : "Province"
        default: return plural ? "Municipalities" : "Municipality"
        }
    }

    /// Название области в Places: провинции Италии — «Province of Bologna», чтобы не путать с коммуной.
    func displayName(_ region: Region) -> String {
        guard region.level == 6, let code = countryCode(of: region),
              let name = indexes[code]?.levelNames.first(where: { $0.level == 6 }), name.prefix == true else {
            return region.name
        }
        return "\(name.one) of \(region.name)"
    }

    // MARK: - Places

    /// Что открыто в Places; nil — список твоих стран.
    var placeFocus: Region? { placeFocusID.flatMap { byID[$0] } }

    func setPlaceFocus(_ region: Region?) {
        placeFocusID = region?.id
        if let region {
            UserDefaults.standard.set(Int(region.id), forKey: "placeFocusID")
        } else {
            UserDefaults.standard.removeObject(forKey: "placeFocusID")
        }
    }

    /// Какие группировки можно выбрать у области. У провинции и у региона без провинций
    /// (Валле-д'Аоста) выбора нет — там сразу коммуны. У страны без провинций (Нидерланды) —
    /// регионы или коммуны, у страны без регионов (Словения) — сразу коммуны.
    func groupingOptions(of region: Region) -> [PlaceGrouping] {
        switch region.level {
        case 2:
            let hasRegions = children(of: region).contains { $0.level == 4 }
            let hasProvinces = !provinces(in: region).filter { $0.level == 6 }.isEmpty
            let options: [PlaceGrouping] = (hasRegions ? [.regions] : []) + (hasProvinces ? [.provinces] : []) + [.comuni]
            return options.count > 1 ? options : []
        case 4: return children(of: region).contains { $0.level == 6 } ? [.provinces, .comuni] : []
        default: return []
        }
    }

    /// Выбранная группировка (по умолчанию — первая: регионы у страны, провинции у региона).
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

    /// Части области в Places — по выбранной группировке. nil — твои страны.
    func placeParts(of region: Region?) -> [Region] {
        guard let region else { return countries }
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

    /// Что рисовать на карте в Places. Коммуны всей страны (и больших регионов Франции, где их по 5 тысяч) —
    /// только посещённые: тысячи границ разом карта не потянет, да и смотреть на них незачем.
    /// Ломбардия (1 500 коммун) рисуется целиком, как раньше.
    func placeMapParts(of region: Region?) -> [Region] {
        let parts = placeParts(of: region)
        if let region, parts.first?.level == 8, parts.count > (region.level == 2 ? 500 : 2000) {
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
            // Регион без провинций (Валле-д'Аоста) считается за провинцию, но если провинций нет
            // во всей стране (Нидерланды), то и строки про них нет.
            parts = provinces(in: region)
            guard parts.contains(where: { $0.level == 6 }) else { return nil }
        case .regions:
            guard region.level == 2 else { return nil }
            parts = children(of: region).filter { $0.level == 4 }
        }
        guard !parts.isEmpty else { return nil }
        return PlaceStats(visited: parts.filter { rides(in: $0) > 0 }.count, total: parts.count)
    }

    /// Сколько поездок прошло хоть по одной из твоих стран.
    var ridesInCountries: Int { rideVisits.values.filter { !$0.isEmpty }.count }

    /// Сколько посещено коммун во всех твоих странах и в скольких странах ты был.
    var worldStats: (municipalities: Int, countries: Int) {
        let list = countries
        return (list.reduce(0) { $0 + (stats[$1.id]?.visited ?? 0) }, list.filter { rides(in: $0) > 0 }.count)
    }

    /// Провинции внутри области. У региона без провинций (Валле-д'Аоста) вместо них — сам регион.
    private func provinces(in region: Region) -> [Region] {
        if region.level == 4 { return children(of: region).filter { $0.level == 6 } }
        var result = children(of: region).filter { $0.level == 6 }     // у страны без регионов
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

    // MARK: - Скачать и удалить страну

    /// Свежий список стран с GitHub. Не вышло — остаётся сохранённый.
    /// maxAge — не качать заново, если скачивали недавно (по умолчанию — час; потянул список вниз — 0).
    func loadCatalog(maxAge: TimeInterval = 3600) async {
        guard !isLoadingCatalog else { return }
        if let last = catalogLoadedAt, catalog != nil, Date().timeIntervalSince(last) < maxAge { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            catalog = try await MapFiles.downloadCatalog()
            catalogError = nil
            catalogLoadedAt = Date()
        } catch {
            catalogError = "Couldn't load the list of countries. \(error.localizedDescription)"
        }
    }

    /// Нескачанная страна под точкой — по грубым контурам из списка стран.
    /// Нажали на неё на карте в списке стран — приложение предлагает её скачать.
    func catalogCountry(at latitude: Double, _ longitude: Double) -> CatalogCountry? {
        for country in catalog?.countries ?? [] where !installed.contains(country.code) {
            if RegionShape(rings: Rings.decode(country.outline)).contains(latitude: latitude, longitude: longitude) {
                return country
            }
        }
        return nil
    }

    /// В каких странах списка твои поездки — для порядка в списке стран.
    func countRidesByCountry(tracks: [Track]) async {
        guard let countries = catalog?.countries else { return }
        let key = "\(tracks.map(\.id).joined(separator: ","))|\(catalog?.date ?? "")"
        guard key != ridesByCountryKey else { return }
        ridesByCountryKey = key
        ridesByCountry = await Task.detached { CountryRides.count(tracks: tracks, countries: countries) }.value
    }

    /// Дата данных скачанной страны (для «есть обновление»).
    func dataDate(of code: String) -> String? { indexes[code]?.date }

    /// Скачать страну (или обновить уже скачанную) и сразу посчитать поездки по ней.
    func download(_ code: String) {
        guard !downloading.contains(code) else { return }
        downloading.insert(code)
        downloadErrors[code] = nil
        Task {
            do {
                let index = try await MapFiles.install(code)
                // Обновили страну — её старые контуры на карте больше не годятся.
                let old = Set(indexes[code]?.areas.map(\.id) ?? [])
                outlines = outlines.filter { !old.contains($0.key) }
                indexes[code] = index
                comuniShapes[code] = nil
                regionsKey = ""
                installed = MapFiles.installed()
            } catch {
                downloadErrors[code] = error.localizedDescription
            }
            downloading.remove(code)
            restart()
        }
    }

    /// Удалить страну с телефона. Открыта область в ней — Places возвращается к списку стран.
    func delete(_ code: String) {
        if let focus = placeFocus, countryCode(of: focus) == code { setPlaceFocus(nil) }
        MapFiles.remove(code)
        VisitsFile.remove(country: code)
        indexes[code] = nil
        comuniShapes[code] = nil
        regionsKey = ""
        installed = MapFiles.installed()
        restart()
    }

    // MARK: - Подсчёт

    /// Запустить работу для этих поездок.
    /// Если для тех же поездок и тех же стран уже идёт или закончено — ничего не делает.
    /// Поездку узнаём по visitKey: после восстановления пропуска он другой, и поездка пересчитается.
    func start(tracks: [Track]) {
        let ids = tracks.map(\.visitKey).sorted()
        let key = ids.joined(separator: ",") + "|" + installed.joined(separator: ",")
        if pipeline != nil, key == pipelineKey { return }
        pipeline?.cancel()
        self.tracks = tracks
        pipelineKey = key
        pipeline = Task { await run(tracks: tracks, ids: ids) }
    }

    /// Начать заново с теми же поездками: по кнопке «Try again», после скачивания или удаления страны.
    func restart() {
        pipeline?.cancel()
        pipeline = nil
        start(tracks: tracks)
    }

    private func run(tracks: [Track], ids: [String]) async {
        let started = Date()
        let codes = installed

        // 0. Стран нет — нечего показывать и считать.
        // (Проверки «если не пусто» — чтобы зря не перерисовывать Places при каждой новой поездке.)
        guard !codes.isEmpty else {
            if !indexes.isEmpty { indexes = [:] }
            comuniShapes = [:]
            if !regions.isEmpty {
                setRegions([], codes: [:])
                outlines = [:]
                visits = [:]
                rideVisits = [:]
                stats = [:]
            }
            regionsKey = "none"
            visitsKey = ""
            if placeFinder != nil {
                placeFinder = nil
                finderKey = ""
                placeFinderVersion += 1
            }
            if status != .ready { status = .ready }
            return
        }

        // 1. Общие файлы стран — с телефона.
        for code in indexes.keys where !codes.contains(code) { indexes[code] = nil }
        for code in comuniShapes.keys where !codes.contains(code) { comuniShapes[code] = nil }
        for code in codes where indexes[code] == nil {
            status = .loading
            guard let index = await Task.detached(operation: { MapFiles.loadIndex(code) }).value else {
                guard !Task.isCancelled else { return }
                status = .failed("The map of \(countryName(code)) is damaged. Delete it in Countries and download it again.")
                return
            }
            guard !Task.isCancelled else { return }
            indexes[code] = index
        }
        let dates = codes.map { "\($0):\(indexes[$0]?.date ?? "")" }.joined(separator: ",")

        // 2. Сразу — список областей (контуры есть у стран, регионов и провинций) и посещённые
        //    из файлов, если все поездки там уже посчитаны. Places готов, пока грузятся границы коммун.
        if !regionsKey.hasPrefix(dates) {
            await buildRegions(codes: codes, key: dates + "|quick")
            guard !Task.isCancelled else { return }
            await countVisits(tracks: tracks, ids: ids, allowCounting: false)
            guard !Task.isCancelled else { return }
            if isCounted { status = .ready }
        }

        // 3. Границы коммун (тяжелее), все области с контурами и поездки по ним.
        for code in codes where comuniShapes[code] == nil {
            let file = indexes[code]?.comuniFile ?? MapFiles.comuniName(code)
            let shapes = await Task.detached { MapLoader.comuni(file: file) }.value
            guard !Task.isCancelled else { return }
            guard let shapes else {
                status = .failed("The map of \(countryName(code)) is damaged. Delete it in Countries and download it again.")
                return
            }
            comuniShapes[code] = shapes
        }
        if regionsKey != dates + "|full" {
            await buildRegions(codes: codes, key: dates + "|full")
            guard !Task.isCancelled else { return }
        }
        // Где какая коммуна — для названий поездок.
        if finderKey != regionsKey {
            let all = regions
            let finder = await Task.detached { PlaceFinder(regions: all) }.value
            guard !Task.isCancelled else { return }
            placeFinder = finder
            finderKey = regionsKey
            placeFinderVersion += 1
        }
        await countVisits(tracks: tracks, ids: ids)
        guard !Task.isCancelled else { return }
        status = .ready

        // 4. Один раз за запуск — уборка того, что осталось от прежних версий.
        if !cleanedUp {
            cleanedUp = true
            var keep: Set<String> = []
            for code in codes + Array(downloading) {
                keep.insert(MapFiles.indexName(code))
                keep.insert(MapFiles.comuniName(code))
            }
            await Task.detached { AreaStore.removeLeftovers(keepMaps: keep) }.value
        }

        print("Areas: \(codes.joined(separator: " ")) ready in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    }

    /// Название страны по коду: из списка стран или по-английски из системы.
    func countryName(_ code: String) -> String {
        catalog?.countries.first { $0.code == code }?.name
            ?? Locale(identifier: "en").localizedString(forRegionCode: code) ?? code
    }

    /// Все области всех стран: у кого загружены границы коммун — с ними.
    /// Контуры стран, регионов и провинций готовятся сразу, коммун — когда их покажут.
    private func buildRegions(codes: [String], key: String) async {
        let parts = codes.compactMap { code in indexes[code].map { (code, $0, comuniShapes[code] ?? []) } }
        let (all, countryCodes) = await Task.detached { () -> ([Region], [Int64: String]) in
            var all: [Region] = []
            var countryCodes: [Int64: String] = [:]
            for (code, index, comuni) in parts {
                let list = MapLoader.regions(index: index, comuni: comuni)
                if let country = list.first(where: { $0.level == 2 }) { countryCodes[country.id] = code }
                all += list
            }
            return (all, countryCodes)
        }.value
        guard !Task.isCancelled else { return }
        let ids = Set(all.map(\.id))
        var kept = outlines.filter { ids.contains($0.key) }      // контуры удалённых стран — долой
        let top = all.filter { $0.level <= 6 && kept[$0.id] == nil }
        if !top.isEmpty {
            let made = await Task.detached { AreaOutline.outlines(for: top) }.value
            guard !Task.isCancelled else { return }
            kept.merge(made) { $1 }
        }
        setRegions(all, codes: countryCodes)
        outlines = kept
        regionsKey = key
    }

    /// Поездки по областям и посещённые коммуны.
    /// Через какие коммуны (и области выше) прошла каждая поездка — хранится в файле у каждой страны:
    /// считаем только новые поездки, удалённые просто выпадают.
    /// allowCounting = false — только взять готовое из файлов, ничего не считать
    /// (при запуске, пока границы коммун ещё не загружены).
    private func countVisits(tracks: [Track], ids: [String], allowCounting: Bool = true) async {
        let codes = installed.filter { indexes[$0] != nil }
        let key = "\(ids.joined(separator: ","))|" + codes.map { "\($0):\(indexes[$0]?.date ?? "")" }.joined(separator: ",")
        guard key != visitsKey else { return }

        let wanted = Set(ids)
        var perRide: [String: [Int64]] = [:]
        for id in ids { perRide[id] = [] }
        for code in codes {
            guard let index = indexes[code] else { continue }
            let version = index.date
            let saved = await Task.detached { VisitsFile.load(country: code, dataVersion: version) }.value
            var rides = saved.filter { wanted.contains($0.key) }
            let missing = tracks.filter { rides[$0.visitKey] == nil }
            if !missing.isEmpty {
                guard allowCounting, let comuni = comuniShapes[code] else { return }
                status = .counting
                let found = await Task.detached { () -> [String: [Int64]] in
                    let base = MapLoader.regions(index: index, comuni: comuni)
                    return RegionVisits.perTrack(tracks: missing, regions: base)
                }.value
                guard !Task.isCancelled else { return }
                rides.merge(found) { $1 }
            }
            if rides.count != saved.count || !missing.isEmpty {
                let file = VisitsFile(dataVersion: version, rides: rides)
                await Task.detached { file.save(country: code) }.value
            }
            for (ride, list) in rides { perRide[ride, default: []] += list }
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
    private func setRegions(_ all: [Region], codes: [Int64: String]) {
        regions = all
        regionsVersion += 1
        boxCache = [:]
        partsCache = [:]
        codeByCountryID = codes
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [Int64: [Region]] = [:]
        for area in all {
            if let parent = area.parentID { children[parent, default: []].append(area) }
        }
        for key in children.keys {
            children[key]?.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        childrenByID = children
        countries = all.filter { $0.level == 2 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Открытой области больше нет (страну удалили) — Places возвращается к списку стран.
        if let id = placeFocusID, byID[id] == nil, !all.isEmpty || installed.isEmpty { setPlaceFocus(nil) }
    }

    /// Уборка после прежних версий: файлы провинций (их качали для Cities), один общий файл
    /// посещённых коммун (теперь у каждой страны свой) и посчитанные проценты улиц,
    /// привязка поездок к улицам и тепловая карта — всё это больше не нужно.
    nonisolated private static func removeLeftovers(keepMaps: Set<String>) {
        MapFiles.removeAll(except: keepMaps)
        let folder = URL.documentsDirectory.appending(path: "Areas", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            let name = file.lastPathComponent
            if name == "coverage.json" || name == "visits.json" || name.hasPrefix("covered-") || name.hasPrefix("matched-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
        UserDefaults.standard.removeObject(forKey: "myCities")
        UserDefaults.standard.removeObject(forKey: "citiesInitialized")
    }
}
