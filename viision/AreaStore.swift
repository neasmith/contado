import Foundation
import Observation

/// Границы (провинция → коммуны → кварталы) и сколько поездок прошло через каждую область.
@MainActor @Observable final class AreaStore {
    enum Status: Equatable {
        case loading, downloading, counting, ready
        case failed(String)
    }

    var status: Status = .loading
    var regions: [Region] = []
    var borders: [BorderLine] = []
    /// Номер области → сколько поездок через неё прошло.
    var visits: [Int64: Int] = [:]

    @ObservationIgnored private var isLoading = false
    /// Для каких поездок уже посчитано — чтобы не считать заново при каждом открытии.
    @ObservationIgnored private var countedIDs: [String] = []

    var province: Region? { regions.first { $0.level == 6 } }

    func children(of region: Region) -> [Region] {
        regions.filter { $0.parentID == region.id }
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
                borders = await Task.detached { BorderLine.lines(for: loaded) }.value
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
