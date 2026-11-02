import SwiftUI

/// Панель режима Streets: выбранная область, сколько в ней пройдено улиц, и её части.
/// Нажатие на часть — перейти внутрь, стрелка сверху — на уровень выше.
/// Здесь же скачиваются регионы: подсказка, где есть поездки, кнопка у области
/// и «скачать всю Италию» на уровне страны. Скачанный регион удаляется свайпом.
struct AreasPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
            if let focus = areas.focus {
                list(for: focus)
            } else {
                Spacer()
            }
        }
        // Запуск подсчёта, когда поездки загрузились или их стало больше/меньше.
        .task(id: "\(store.isBusy)-\(store.tracks.count)") {
            guard !store.isBusy else { return }
            areas.start(tracks: store.tracks)
        }
    }

    // MARK: - Шапка

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let focus = areas.focus {
                if let parent = areas.parent(of: focus) {
                    Button {
                        areas.setFocus(parent)
                    } label: {
                        Label(parent.displayName, systemImage: "chevron.left")
                            .font(.subheadline)
                    }
                }
                Text(focus.displayName).font(.title2.bold())
                numbers(for: focus)
                downloadButton(for: focus)
            } else {
                Text("Streets").font(.title2.bold())
            }
            suggestion
            downloadLine
            statusLine
        }
    }

    /// Процент и километры. У нескачанной области — только общая длина улиц.
    @ViewBuilder
    private func numbers(for focus: Region) -> some View {
        if let result = areas.coverage[focus.id] {
            if areas.isDownloaded(focus) {
                Text("\(percentText(result)) of streets").font(.headline)
                Text("\(km(result.covered)) of \(km(result.total)) km · \(result.streetsDone) of \(result.streets) streets done · \(ridesText(areas.rides(in: focus)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(km(result.total)) km of streets · \(ridesText(areas.rides(in: focus))) · not downloaded")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("\(focus.kindTitle) · \(ridesText(areas.rides(in: focus)))")
                .foregroundStyle(.secondary)
        }
    }

    /// «Скачать регион» — если выбранная область в нескачанном регионе.
    @ViewBuilder
    private func downloadButton(for focus: Region) -> some View {
        if !areas.isDownloading, let region = areas.regionOf(focus), !areas.isDownloaded(focus) {
            Button {
                areas.download([region])
            } label: {
                Label("Download \(region.name) · \(megabytes(areas.packageSize(of: region)))",
                      systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
    }

    /// Подсказка: есть поездки в регионах без данных.
    @ViewBuilder
    private var suggestion: some View {
        let missing = areas.suggested
        if !missing.isEmpty, !areas.isDownloading, areas.focus?.level == 2 {
            VStack(alignment: .leading, spacing: 4) {
                Text(missing.count == 1
                     ? "Your rides are in 1 region without street data."
                     : "Your rides are in \(missing.count) regions without street data.")
                    .font(.subheadline)
                Button {
                    areas.download(missing)
                } label: {
                    Label("Download \(missing.count == 1 ? "it" : "them") · \(megabytes(missing.reduce(0) { $0 + areas.packageSize(of: $1) }))",
                          systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var downloadLine: some View {
        if let state = areas.downloadState {
            HStack(spacing: 8) {
                ProgressView()
                Text(state.total == 1
                     ? "Downloading \(state.name)…"
                     : "Downloading \(state.name) (\(state.done + 1) of \(state.total))…")
            }
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
        if let error = areas.downloadError {
            Text(error).foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch areas.status {
        case .loading:
            Text("Loading the map of Italy…").foregroundStyle(.secondary)
        case .counting:
            Text("Counting rides…").foregroundStyle(.secondary)
        case .calculating(let done, let total):
            Text("Calculating streets: \(min(done + 1, total)) of \(total) municipalities…")
                .foregroundStyle(.secondary)
        case .ready:
            EmptyView()
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Try again") {
                areas.start(tracks: store.tracks)
            }
        }
    }

    // MARK: - Список частей

    private func list(for focus: Region) -> some View {
        let children = areas.children(of: focus).filter { $0.level <= 10 }
        // Номер цвета — по алфавитному порядку, как на карте.
        let colorIndex = Dictionary(uniqueKeysWithValues: children.enumerated().map { ($0.element.id, $0.offset) })
        // Сверху — где больше пройдено.
        let visited = children.filter { areas.rides(in: $0) > 0 }
            .sorted { (percentValue($0), areas.rides(in: $0)) > (percentValue($1), areas.rides(in: $1)) }
        let notVisited = children.filter { areas.rides(in: $0) == 0 }
        let missingRegions = areas.allRegions.filter { !areas.downloaded.contains($0.id) }

        return List {
            if children.isEmpty {
                Text("No smaller areas here.").foregroundStyle(.secondary)
            } else {
                Section(focus.childrenTitle) {
                    ForEach(visited) { row($0, color: colorIndex[$0.id] ?? 0) }
                    if !notVisited.isEmpty {
                        DisclosureGroup("Not visited · \(notVisited.count)") {
                            ForEach(notVisited) { row($0, color: colorIndex[$0.id] ?? 0) }
                        }
                    }
                }
            }
            // На уровне страны — скачать всё, как в Organic Maps.
            if focus.level == 2, !missingRegions.isEmpty, !areas.isDownloading {
                Section {
                    Button {
                        areas.download(missingRegions)
                    } label: {
                        Label("Download all \(focus.name) · \(megabytes(missingRegions.reduce(0) { $0 + areas.packageSize(of: $1) }))",
                              systemImage: "arrow.down.circle")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func row(_ region: Region, color index: Int) -> some View {
        Button {
            areas.setFocus(region)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(AreaPalette.color(index))
                    .frame(width: 10, height: 10)
                Text(region.name)
                Spacer()
                rowValue(region)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .tint(.primary)
        // Скачанный регион можно удалить свайпом влево.
        .swipeActions {
            if region.level == 4, areas.downloaded.contains(region.id) {
                Button("Delete", role: .destructive) { areas.delete(region) }
            }
        }
    }

    /// Справа в строке: процент, а у нескачанного региона — размер файла.
    @ViewBuilder
    private func rowValue(_ region: Region) -> some View {
        if areas.isDownloaded(region), let result = areas.coverage[region.id] {
            Text(percentText(result)).monospacedDigit().foregroundStyle(.secondary)
        } else if region.level == 4 {
            Label(megabytes(areas.packageSize(of: region)), systemImage: "arrow.down.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }

    // MARK: - Форматы

    private func percentValue(_ region: Region) -> Double {
        areas.isDownloaded(region) ? (areas.coverage[region.id]?.percent ?? -1) : -1
    }

    private func percentText(_ result: AreaCoverage) -> String {
        String(format: "%.1f%%", result.percent)
    }

    private func km(_ meters: Double) -> String {
        let value = meters / 1000
        if value < 10 { return String(format: "%.1f", value) }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    private func megabytes(_ bytes: Int) -> String {
        let value = Double(bytes) / 1_000_000
        return value < 10 ? String(format: "%.1f MB", value) : String(format: "%.0f MB", value)
    }

    private func ridesText(_ count: Int) -> String {
        switch count {
        case 0: return "no rides"
        case 1: return "1 ride"
        default: return "\(count) rides"
        }
    }
}

extension Region {
    var displayName: String { level == 6 ? "Province of \(name)" : name }

    var kindTitle: String {
        switch level {
        case 2: return "Country"
        case 4: return "Region"
        case 6: return "Province"
        case 8: return "Municipality"
        default: return "District"
        }
    }

    var childrenTitle: String {
        switch level {
        case 2: return "Regions"
        case 4: return "Provinces"
        case 6: return "Municipalities"
        default: return "Districts"
        }
    }
}
