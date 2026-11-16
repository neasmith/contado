//
//  TrackDetails.swift
//  viision
//
//  Подробности одной поездки в панели: цифры, полоска пропорций и хронология кусков.
//  У кусков «без GPS» — кнопки восстановления пути (GapRestore.swift), у выбранного куска — правка
//  (RideEditCard.swift).
//

import SwiftUI
import Charts

struct TrackDetails: View {
    @Environment(TrackStore.self) private var store
    @State private var isRenaming = false
    @State private var draftName = ""
    @State private var removingGap: Int?   // кусок, у которого спрашиваем «убрать восстановленный путь?»
    @State private var isUndoingEdits = false   // спрашиваем «отменить все правки?»
    @State private var isDeleting = false       // спрашиваем «удалить поездку?»

    let track: Track
    let focusedSegment: Int?          // кусок, выбранный в хронологии
    let onBack: () -> Void            // «назад к списку»
    let onFocus: (Int) -> Void        // нажали на кусок номер N
    let onRestoreGap: (Int) -> Void   // «Restore» / «Edit» у куска «без GPS» номер N
    let onRestoreAllGaps: () -> Void  // все невосстановленные пропуски подряд
    let onEditPart: (Int?) -> Void    // править часть поездки: кусок номер N (nil — часть в середине)

    private var analysis: TrackAnalysis { track.analysis }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)

            // Выбрали кусок на карте — список сам прокручивается к нему.
            ScrollViewReader { proxy in
                List {
                    // Пропуски легко пропустить в длинной хронологии — одна кнопка проводит по всем подряд.
                    if gapsLeft > 0 {
                        Button {
                            onRestoreAllGaps()
                        } label: {
                            Label(gapsLeft == 1 ? "Restore 1 GPS gap" : "Restore \(gapsLeft) GPS gaps",
                                  systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .listRowSeparator(.hidden)
                    }
                    numbers
                    timeline
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: focusedSegment) {
                    guard let index = focusedSegment else { return }
                    withAnimation { proxy.scrollTo(Self.rowID(index), anchor: .center) }
                }
            }
        }
        .alert("Rename", isPresented: $isRenaming) {
            TextField(store.name(of: track), text: $draftName)
            Button("Save") { store.rename(track, to: draftName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave empty to use the automatic name.")
        }
        .confirmationDialog("Remove the restored route?",
                            isPresented: Binding(get: { removingGap != nil }, set: { if !$0 { removingGap = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let index = removingGap { store.removeRestoration(of: index, in: track) }
                removingGap = nil
            }
        } message: {
            Text("The gap will show as a straight line again. Your GPX file isn't changed either way.")
        }
    }

    // MARK: - Части экрана

    /// Назад, название и дата, правка (меню) и «поделиться».
    private var header: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)

            VStack(alignment: .leading, spacing: 2) {
                Text(store.name(of: track))
                    .font(.title3.bold())
                    .lineLimit(2)
                Text(track.startDate.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            // Карандаш: переименовать, поправить часть поездки, отменить все правки.
            Menu {
                Button("Rename", systemImage: "character.cursor.ibeam") {
                    draftName = store.names.custom[track.id] ?? ""
                    isRenaming = true
                }
                Button("Edit part of the ride", systemImage: "scissors") {
                    onEditPart(focusedSegment)
                }
                if !track.edits.isEmpty {
                    Button("Undo all edits", systemImage: "arrow.uturn.backward", role: .destructive) {
                        isUndoingEdits = true
                    }
                }
                // Удаление — здесь, а не свайпом по строке списка: свайп листает панель.
                Button("Delete ride", systemImage: "trash", role: .destructive) {
                    isDeleting = true
                }
            } label: {
                Image(systemName: "pencil")
                    .font(.title3.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .confirmationDialog("Undo all edits of this ride?", isPresented: $isUndoingEdits,
                                titleVisibility: .visible) {
                Button("Undo all edits", role: .destructive) {
                    Task { await store.setEdits(RideEdits(), for: track.id) }
                }
            } message: {
                Text("Trims, bad GPS marks and type changes go back to how the ride was recorded.")
            }
            .confirmationDialog("Delete this ride?", isPresented: $isDeleting, titleVisibility: .visible) {
                Button("Delete ride", role: .destructive) {
                    store.delete(track)
                }
            } message: {
                Text("The ride, its edits and restored gaps are removed from this iPhone. Komoot isn't touched.")
            }

            // Отдаём оригинальный GPX: AirDrop, «Файлы», Komoot…
            ShareLink(item: track.fileURL) {
                Image(systemName: "square.and.arrow.up")
                    .font(.title3.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
        }
    }

    /// Цифры поездки и полоска пропорций.
    private var numbers: some View {
        Section {
            LabeledContent("Distance", value: Fmt.distance(track.distance))
            LabeledContent("Moving time", value: Fmt.duration(analysis.movingTime))
            LabeledContent("Total time", value: Fmt.duration(track.duration))
            if track.ascent > 0 || track.descent > 0 {
                LabeledContent("Elevation", value: "↑ \(Fmt.elevation(track.ascent))   ↓ \(Fmt.elevation(track.descent))")
            }
            ForEach(SegmentKind.travelKinds, id: \.self) { kind in
                let meters = analysis.distance(of: kind)
                if meters > 0 {
                    LabeledContent {
                        Text(Fmt.distance(meters))
                    } label: {
                        Label {
                            Text(kind.title)
                        } icon: {
                            Image(systemName: kind.symbol).foregroundStyle(kind.color)
                        }
                    }
                }
            }
            if track.restoredDistance > 0 {
                LabeledContent("Restored", value: Fmt.distance(track.restoredDistance))
            }
            LabeledContent("Stops", value: stopsSummary)
            ModeBar(analysis: analysis)
                .padding(.vertical, 4)
            ElevationProfile(track: track)
        }
    }

    /// Хронология: кусок за куском, со временем «с — по». Нажатие — показать кусок на карте;
    /// у выбранного куска — «Edit this part», у пропусков — восстановление пути.
    private var timeline: some View {
        Section("Timeline") {
            ForEach(analysis.segments.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        onFocus(index)
                    } label: {
                        SegmentRow(segment: analysis.segments[index], track: track,
                                   restored: track.restoration(of: index))
                    }
                    .buttonStyle(.plain)
                    if analysis.segments[index].kind == .gap {
                        gapActions(index)
                            .padding(.leading, 40)
                    }
                    if index == focusedSegment {
                        Button("Edit this part", systemImage: "scissors") { onEditPart(index) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.leading, 40)
                    }
                }
                .id(Self.rowID(index))
                .listRowBackground(index == focusedSegment ? Color.orange.opacity(0.18) : Color.clear)
            }
        }
    }

    /// Метка строки хронологии — чтобы прокрутить к ней.
    private static func rowID(_ index: Int) -> String { "segment-\(index)" }

    /// Кнопки у куска «без GPS»: восстановить путь, а если уже восстановлен — поправить или убрать.
    /// Свой стиль у кнопок — чтобы в строке списка каждая нажималась отдельно.
    private func gapActions(_ index: Int) -> some View {
        HStack(spacing: 8) {
            if track.restoration(of: index) != nil {
                Button("Edit route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    onRestoreGap(index)
                }
                Button("Remove", systemImage: "trash", role: .destructive) {
                    removingGap = index
                }
            } else {
                Button("Restore route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    onRestoreGap(index)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    /// Сколько пропусков ещё не восстановлено.
    private var gapsLeft: Int { track.openGaps.count }

    private var stopsSummary: String {
        let long = track.stops.filter { $0.duration >= 600 }.count
        return "\(track.stops.count) · \(long) over 10 min"
    }
}

/// Одна строка хронологии: значок, вид, длительность и длина, время начала и конца.
/// Восстановленный пропуск — «Restored · by bike» и длина восстановленного пути.
private struct SegmentRow: View {
    let segment: Segment
    let track: Track
    let restored: RestoredGap?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: restored == nil ? segment.kind.symbol : "point.topleft.down.to.point.bottomright.curvepath")
                .foregroundStyle(restored == nil ? segment.kind.color : rideColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // Расписание: с какого по какое время.
            Text("\(Fmt.time(start, trackStart: track.startDate))–\(Fmt.time(end, trackStart: track.startDate))")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())   // нажимается вся строка
    }

    private var start: Date { track.points[segment.startIndex].time }
    private var end: Date { track.points[segment.endIndex].time }

    private var details: String {
        let duration = Fmt.duration(end.timeIntervalSince(start))
        if let restored { return "\(duration) · \(Fmt.distance(restored.length))" }
        return segment.kind == .stop ? duration : "\(duration) · \(Fmt.distance(segment.distance))"
    }

    private var title: String {
        guard let restored else { return segment.kind.title }
        switch restored.source {
        case .bike: return "Restored · bike route"
        case .walk: return "Restored · walking route"
        case .straight: return "Restored · straight line"
        }
    }

    /// Цвет поездки — им же восстановленный кусок нарисован на карте.
    private var rideColor: Color {
        (track.analysis.mode == .bike ? SegmentKind.bike : SegmentKind.walk).color
    }
}

/// Профиль высоты, как в Komoot: высота по пройденному расстоянию. Нет высот в файле — ничего.
private struct ElevationProfile: View {
    let track: Track

    var body: some View {
        let profile = Elevation.profile(points: track.points)
        if profile.count >= 2, let low = profile.map(\.meters).min(), let high = profile.map(\.meters).max() {
            // Немного места сверху и снизу, чтобы линия не липла к краям.
            let pad = max(10, (high - low) * 0.1)
            let color = (track.analysis.mode == .bike ? SegmentKind.bike : SegmentKind.walk).color
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Elevation profile").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(Fmt.elevation(low)) – \(Fmt.elevation(high))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Chart(profile) { point in
                    AreaMark(x: .value("km", point.km),
                             yStart: .value("Base", low - pad),
                             yEnd: .value("m", point.meters))
                        .foregroundStyle(color.opacity(0.25))
                    LineMark(x: .value("km", point.km), y: .value("m", point.meters))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                .chartYScale(domain: (low - pad)...(high + pad))
                .chartXAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let km = value.as(Double.self) { Text("\(Int(km)) km") }
                        }
                    }
                }
                .frame(height: 120)
            }
            .padding(.vertical, 4)
        }
    }
}

/// Полоска: какая часть пути на чём.
private struct ModeBar: View {
    let analysis: TrackAnalysis

    private struct Part: Identifiable {
        let kind: SegmentKind
        let meters: Double
        var id: SegmentKind { kind }
    }

    var body: some View {
        let parts = SegmentKind.travelKinds
            .map { Part(kind: $0, meters: analysis.distance(of: $0)) }
            .filter { $0.meters > 0 }
        let total = max(parts.reduce(0) { $0 + $1.meters }, 1)
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(parts) { part in
                    Capsule()
                        .fill(part.kind.color)
                        .frame(width: max(4, (geo.size.width - 8) * CGFloat(part.meters / total)))
                }
            }
        }
        .frame(height: 6)
    }
}

extension TrackAnalysis {
    /// Сколько метров пройдено кусками этого вида.
    func distance(of kind: SegmentKind) -> Double {
        segments.filter { $0.kind == kind }.reduce(0) { $0 + $1.distance }
    }
}

extension SegmentKind {
    /// Виды, которые показываем в цифрах и в полоске (всё, кроме остановок).
    static let travelKinds: [SegmentKind] = [.bike, .walk, .vehicle, .transit, .gap]

    var title: String {
        switch self {
        case .bike: "By bike"
        case .walk: "On foot"
        case .vehicle: "Vehicle"
        case .transit: "Metro or train"
        case .stop: "Stop"
        case .gap: "No GPS"
        }
    }

    var symbol: String {
        switch self {
        case .bike: "bicycle"
        case .walk: "figure.walk"
        case .vehicle: "bus"
        case .transit: "tram.fill.tunnel"
        case .stop: "pause.circle.fill"
        case .gap: "antenna.radiowaves.left.and.right.slash"
        }
    }
}

/// Форматирование цифр для экранов.
enum Fmt {
    static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(meters.rounded())) m" : String(format: "%.1f km", meters / 1000)
    }

    /// Высота или набор высоты: «1,240 m».
    static func elevation(_ meters: Double) -> String {
        "\(Int(meters.rounded()).formatted()) m"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds)) sec" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    /// Время начала куска; если день уже не тот, что на старте поездки, — с датой.
    static func time(_ date: Date, trackStart: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: trackStart) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
