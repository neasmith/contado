//
//  RideEditCard.swift
//  Contado
//
//  Правка части поездки на экране: какая часть выбрана (PartEdit) и карточка в панели снизу.
//  Часть выбирается оранжевыми ручками на карте (их тащат вдоль поездки) или нажатием на поездку.
//  Что можно сделать с частью: поменять вид, перерисовать путь (плохой GPS: часть станет пропуском —
//  и сразу восстановление пути), обрезать начало или конец поездки.
//

import SwiftUI

/// Часть поездки, которую сейчас правят: от точки from до точки to (номера в track.points).
struct PartEdit {
    let trackID: String
    var from: Int
    var to: Int

    /// Короткий признак для карты: изменился — перерисовать.
    var mapKey: String { "\(trackID)-\(from)-\(to)" }
}

/// Что сделал палец с ручками части на карте.
enum PartGesture {
    case from(Int)      // начало части — теперь точка номер N
    case to(Int)        // конец части — теперь точка номер N
}

/// Что сделать с выбранной частью.
enum PartAction {
    case kind(SegmentKind)  // поменять вид
    case badGPS             // плохой GPS: точки внутри не считаются, между концами — пропуск
    case trim               // обрезать: часть у начала или у конца поездки уходит
}

/// Карточка в панели, пока правишь часть поездки.
struct PartEditCard: View {
    let track: Track
    let part: PartEdit
    let onAction: (PartAction) -> Void
    let onCancel: () -> Void

    /// Виды, которые можно выбрать (остановки и пропуски приложение находит само).
    private let kinds: [SegmentKind] = [.bike, .walk, .vehicle, .transit]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Edit part").font(.title3.bold())
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
            }
            Text(summary)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("Drag the orange handles along the ride, or tap the ride to pick a section.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Menu {
                    ForEach(kinds, id: \.self) { kind in
                        Button(kind.title, systemImage: kind.symbol) { onAction(.kind(kind)) }
                    }
                } label: {
                    Label("Type", systemImage: "arrow.triangle.swap")
                }
                .menuStyle(.button)
                // Перерисовать путь (плохой GPS) — только в середине: у начала и конца это просто обрезка.
                Button("Redraw route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    onAction(.badGPS)
                }
                    .disabled(atStart || atEnd)
                Button(trimTitle, systemImage: "scissors") { onAction(.trim) }
                    .disabled(atStart == atEnd)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Text("Your GPX file isn't changed. Undo all edits from the pencil menu.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var atStart: Bool { part.from == 0 }
    private var atEnd: Bool { part.to == track.points.count - 1 }

    private var trimTitle: String {
        if atStart && !atEnd { return "Trim start" }
        if atEnd && !atStart { return "Trim end" }
        return "Trim"
    }

    /// «14:05–14:32 · 27 min · 3.2 km».
    private var summary: String {
        let points = track.points
        guard points.indices.contains(part.from), points.indices.contains(part.to), part.from < part.to else { return "" }
        let start = points[part.from].time, end = points[part.to].time
        var meters = 0.0
        for k in part.from..<part.to { meters += points[k].distance(to: points[k + 1]) }
        let from = Fmt.time(start, trackStart: track.startDate)
        let to = Fmt.time(end, trackStart: track.startDate)
        return "\(from)–\(to) · \(Fmt.duration(end.timeIntervalSince(start))) · \(Fmt.distance(meters))"
    }
}
