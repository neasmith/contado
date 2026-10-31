//
//  TrackDetails.swift
//  viision
//
//  Подробности одной поездки в панели: цифры, полоска пропорций и хронология кусков.
//

import SwiftUI

struct TrackDetails: View {
    @Environment(TrackStore.self) private var store
    @State private var isRenaming = false
    @State private var draftName = ""

    let track: Track
    let focusedSegment: Int?          // кусок, выбранный в хронологии
    let onBack: () -> Void            // «назад к списку»
    let onFocus: (Int) -> Void        // нажали на кусок номер N

    private var analysis: TrackAnalysis { track.analysis }

    var body: some View {
        VStack(spacing: 0) {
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

                Button {
                    draftName = store.names.custom[track.id] ?? ""
                    isRenaming = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)

                // Отдаём оригинальный GPX: AirDrop, «Файлы», Komoot…
                ShareLink(item: track.fileURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            List {
                Section {
                    LabeledContent("Distance", value: Fmt.distance(track.distance))
                    LabeledContent("Moving time", value: Fmt.duration(analysis.movingTime))
                    LabeledContent("Total time", value: Fmt.duration(track.duration))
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
                    LabeledContent("Stops", value: stopsSummary)
                    ModeBar(analysis: analysis)
                        .padding(.vertical, 4)
                }

                Section("Timeline") {
                    ForEach(analysis.segments.indices, id: \.self) { index in
                        Button {
                            onFocus(index)
                        } label: {
                            SegmentRow(segment: analysis.segments[index], track: track)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(index == focusedSegment ? Color.orange.opacity(0.18) : Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .alert("Rename", isPresented: $isRenaming) {
            TextField(store.name(of: track), text: $draftName)
            Button("Save") { store.rename(track, to: draftName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave empty to use the automatic name.")
        }
    }

    private var stopsSummary: String {
        let long = track.stops.filter { $0.duration >= 600 }.count
        return "\(track.stops.count) · \(long) over 10 min"
    }
}

/// Одна строка хронологии: значок, вид, длительность и длина, время начала.
private struct SegmentRow: View {
    let segment: Segment
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: segment.kind.symbol)
                .foregroundStyle(segment.kind.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(segment.kind.title)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Fmt.time(start, trackStart: track.startDate))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())   // нажимается вся строка
    }

    private var start: Date { track.points[segment.startIndex].time }
    private var end: Date { track.points[segment.endIndex].time }

    private var details: String {
        let duration = Fmt.duration(end.timeIntervalSince(start))
        return segment.kind == .stop ? duration : "\(duration) · \(Fmt.distance(segment.distance))"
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
