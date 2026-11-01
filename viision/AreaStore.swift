import Foundation
import Observation

/// Границы (провинция → коммуны → кварталы), сколько поездок прошло через каждую область
/// и какую область пользователь сейчас смотрит.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading, downloading, counting, ready
        case failed(String)
    }

    var status: Status = .loading
    var regions: [Region] = []
    /// Упрощённые контуры и точки подписей для карты.
    var outlines: [Int64: AreaOutline] = [:]
    /// Номер области → сколько поездок через неё прошло.
    var visits: [Int64: Int] = [:]
    /// Область, которую выбрал пользователь. Запоминается между запусками.
    var focusID: Int64? = {
        let saved = UserDefaults.standard.integer(forKey: "areaFocusID")
        return saved == 0 ? nil : Int64(saved)
    }()

    @ObservationIgnored private var isLoading = false
    /// Для каких поездок уже посчитано — чтобы не считать заново при каждом открытии.
    @ObservationIgnored private var countedIDs: [String] = []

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

    /// Загружает границы (с диска или из OSM), потом пересчитывает поездки.
    func refresh(tracks: [Track]) async {
        if regions.isEmpty {
            guard !isLoading else { return }
            isLoading = true
            defer { isLoading = false }
            status = .loading
            do {
                let start = Date()
                let loaded = try await loadRegions()
                outlines = await Task.detached { AreaOutline.outlines(for: loaded) }.value
                regions = loaded
                print("Areas: \(loaded.count) regions in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
            } catch {
                status = Task.isCancelled ? .loading : .failed(error.localizedDescription)
                return
            }
        }

        let ids = tracks.map(\.id)
        guard ids != countedIDs else {
            status = .ready
            return
        }
        status = .counting
        let start = Date()
        let regions = self.regions
        let counted = await Task.detached { RegionVisits.count(tracks: tracks, regions: regions) }.value
        guard !Task.isCancelled else { return }
        visits = counted
        countedIDs = ids
        status = .ready
        print("Areas: visits counted in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    }

    private func loadRegions() async throws -> [Region] {
        if let saved = await Task.detached(operation: { RegionsFile.load() }).value {
            return saved
        }
        status = .downloading
        let data = try await Overpass.fetch(RegionBuilder.query)
        print("Areas: downloaded \(data.count / 1_000_000) MB")
        return try await Task.detached {
            let regions = try RegionBuilder.build(from: data)
            try RegionsFile.save(regions)
            return regions
        }.value
    }
}
