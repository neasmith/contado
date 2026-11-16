//
//  Overview.swift
//  viision
//
//  Обзор сверху в панели Activities — его видно, когда панель поднята до половины экрана:
//  этот месяц и сравнение с прошлым «на этот же день», километры по месяцам за год
//  (нажатие на столбик — цифры месяца и переход в календарь), последняя поездка, коммуны.
//  Ниже — список всех поездок (ActivitiesPanel).
//

import SwiftUI
import Charts

struct ActivityOverview: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas
    let onSelect: (Track) -> Void          // открыть поездку
    let onOpenMonth: (Date) -> Void        // открыть месяц в календаре
    @State private var selectedMonth: Date?

    private var calendar: Calendar { CalendarPeriod.calendar }

    /// Итоги одного месяца.
    private struct MonthTotal: Identifiable {
        let month: Date             // первое число месяца
        let rides: [Track]
        var id: Date { month }
        var meters: Double { rides.reduce(0) { $0 + $1.ownMeters } }
        var ascent: Double { rides.reduce(0) { $0 + $1.ascent } }
    }

    var body: some View {
        let months = lastTwelveMonths
        if let current = months.last {
            thisMonth(current, previous: months.count > 1 ? months[months.count - 2] : nil)
            monthsChart(months)
            if let latest = store.tracks.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Latest ride").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Button {
                        onSelect(latest)
                    } label: {
                        TrackRow(track: latest, name: store.name(of: latest))
                    }
                    .buttonStyle(.plain)
                }
            }
            places(current)
        }
    }

    // MARK: - Этот месяц

    /// «November · 3 rides · 84 km · ↑ 440 m» и сравнение с прошлым месяцем на этот же день.
    private func thisMonth(_ current: MonthTotal, previous: MonthTotal?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(current.month.formatted(.dateTime.month(.wide)))
                .font(.title3.bold())
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                number(Fmt.distance(current.meters), "distance")
                number("\(current.rides.count)", current.rides.count == 1 ? "ride" : "rides")
                number(Fmt.elevation(current.ascent), "climbed")
            }
            if let previous {
                Text(comparison(current, previous))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func number(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Честное сравнение: прошлый месяц не целиком, а до того же числа.
    private func comparison(_ current: MonthTotal, _ previous: MonthTotal) -> String {
        let day = calendar.component(.day, from: .now)
        let previousSoFar = previous.rides
            .filter { calendar.component(.day, from: $0.startDate) <= day }
            .reduce(0) { $0 + $1.ownMeters }
        let name = previous.month.formatted(.dateTime.month(.wide))
        let difference = current.meters - previousSoFar
        if abs(difference) < 1000 { return "Same as \(name) by this day" }
        let amount = Fmt.distance(abs(difference))
        return difference > 0 ? "\(amount) more than \(name) by this day" : "\(amount) less than \(name) by this day"
    }

    // MARK: - Месяцы

    /// Километры по месяцам за год. Нажатие на столбик — цифры этого месяца и «Open in calendar».
    private func monthsChart(_ months: [MonthTotal]) -> some View {
        let shown = months.first { $0.month == selectedMonth } ?? months.last
        let average = months.dropLast().reduce(0) { $0 + $1.meters } / Double(max(1, months.count - 1)) / 1000
        return VStack(alignment: .leading, spacing: 8) {
            Text("Last 12 months").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Chart {
                ForEach(months) { item in
                    BarMark(x: .value("Month", item.month, unit: .month),
                            y: .value("km", item.meters / 1000))
                        .foregroundStyle(SegmentKind.bike.color.opacity(item.month == shown?.month ? 1 : 0.35))
                        .cornerRadius(3)
                }
                if average > 0 {
                    RuleMark(y: .value("Average", average))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plot = proxy.plotFrame else { return }
                            let x = location.x - geometry[plot].origin.x
                            guard let date: Date = proxy.value(atX: x),
                                  let month = calendar.dateInterval(of: .month, for: date)?.start else { return }
                            selectedMonth = month == selectedMonth ? nil : month
                        }
                }
            }
            .frame(height: 130)

            if let shown {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(shown.month.formatted(.dateTime.month(.wide).year()))
                            .font(.subheadline.weight(.semibold))
                        Text("\(Fmt.distance(shown.meters)) · \(shown.rides.count == 1 ? "1 ride" : "\(shown.rides.count) rides") · ↑ \(Fmt.elevation(shown.ascent))")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Calendar", systemImage: "calendar") { onOpenMonth(shown.month) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            Text("Dashed line — monthly average. Tap a bar to see the month.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    /// Двенадцать месяцев до этого включительно, по порядку.
    private var lastTwelveMonths: [MonthTotal] {
        guard let thisMonth = calendar.dateInterval(of: .month, for: .now)?.start else { return [] }
        return (0..<12).reversed().compactMap { back -> MonthTotal? in
            guard let month = calendar.date(byAdding: .month, value: -back, to: thisMonth) else { return nil }
            let rides = store.tracks.filter { calendar.isDate($0.startDate, equalTo: month, toGranularity: .month) }
            return MonthTotal(month: month, rides: rides)
        }
    }

    // MARK: - Коммуны

    /// «131 municipalities · 4 new this month». Пока Places считает или стран не скачано — ничего.
    @ViewBuilder
    private func places(_ current: MonthTotal) -> some View {
        if areas.hasCountries && areas.isCounted {
            let all = areas.comuni(of: store.tracks).count
            let before = areas.comuni(of: store.tracks.filter { $0.startDate < current.month })
            let new = areas.comuni(of: current.rides).subtracting(before).count
            Label {
                Text(new > 0 ? "\(all) municipalities visited · \(new) new this month" : "\(all) municipalities visited")
            } icon: {
                Image(systemName: "map")
            }
            .font(.subheadline)
        }
    }
}
