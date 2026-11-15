//
//  CalendarPanel.swift
//  viision
//
//  Календарь в панели Activities (кнопка с календарём рядом с Komoot и «+»): сетка месяца
//  (дни с поездками — кружками, ярче — больше километров) или год (столбики километров по месяцам),
//  итоги за выбранное время и список поездок.
//  Пока календарь открыт, карта показывает только поездки выбранного месяца, года или дня.
//

import SwiftUI
import Charts

/// Что выбрано в календаре: месяц или год, и, может быть, один день внутри месяца.
struct CalendarPeriod: Equatable {
    enum Scope: String, CaseIterable, Identifiable {
        case month, year
        var id: Self { self }
        var title: String { self == .month ? "Month" : "Year" }
    }

    var scope: Scope = .month
    var anchor: Date = .now     // любой день внутри выбранного месяца или года
    var day: Date?              // выбранный день (только в режиме месяца)

    /// Неделя — с понедельника, как в Италии.
    static var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    /// Выбранное время целиком: день, месяц или год.
    var interval: DateInterval {
        let calendar = Self.calendar
        let unit: Calendar.Component = day != nil ? .day : (scope == .month ? .month : .year)
        let date = day ?? anchor
        return calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: date, duration: 86_400)
    }

    /// Поездка, начавшаяся в это время, — внутри.
    func contains(_ date: Date) -> Bool {
        let range = interval
        return date >= range.start && date < range.end
    }

    /// Короткий признак для карты: поменялся — перерисовать.
    var key: String { "\(scope.rawValue)-\(Int(interval.start.timeIntervalSince1970))" }
}

/// Километры по видам — для итогов. Восстановленные пропуски считаются видом всей поездки.
extension Track {
    var bikeMeters: Double { analysis.distance(of: .bike) + (analysis.mode == .bike ? restoredDistance : 0) }
    var footMeters: Double { analysis.distance(of: .walk) + (analysis.mode == .bike ? 0 : restoredDistance) }
    /// Пройдено самому: на велосипеде и пешком (без транспорта и метро).
    var ownMeters: Double { bikeMeters + footMeters }
}

struct CalendarPanel: View {
    @Environment(TrackStore.self) private var store
    @Environment(AreaStore.self) private var areas
    @Binding var period: CalendarPeriod
    let onOpenRide: (Track) -> Void       // нажали на поездку — открыть её подробности
    let onClose: () -> Void               // «назад» к списку поездок

    private var calendar: Calendar { CalendarPeriod.calendar }

    var body: some View {
        let rides = store.tracks.filter { period.contains($0.startDate) }   // уже от новых к старым
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Button(action: onClose) {
                        Image(systemName: "chevron.left")
                            .font(.title3.weight(.semibold))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    Text("Calendar").font(.title2.bold())
                    Spacer()
                    Picker("Scope", selection: Binding(get: { period.scope },
                                                       set: { period.scope = $0; period.day = nil })) {
                        ForEach(CalendarPeriod.Scope.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
                navigator
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)

            List {
                Section {
                    if period.scope == .month {
                        MonthGrid(period: $period, tracks: store.tracks)
                    } else {
                        YearChart(year: period.anchor, tracks: store.tracks) { month in
                            period = CalendarPeriod(scope: .month, anchor: month, day: nil)
                        }
                    }
                }
                .listRowSeparator(.hidden)
                totals(rides)
                ridesSection(rides)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Части

    /// «‹ November 2026 ›» или «‹ 2026 ›»; выбранный день — под ним, с крестиком.
    private var navigator: some View {
        HStack(spacing: 12) {
            Button {
                step(-1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 28, height: 28)
            }
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
            Button {
                step(1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 28, height: 28)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
    }

    private var title: String {
        switch period.scope {
        case .month: return period.anchor.formatted(.dateTime.month(.wide).year())
        case .year: return period.anchor.formatted(.dateTime.year())
        }
    }

    /// На месяц или год вперёд или назад.
    private func step(_ direction: Int) {
        let unit: Calendar.Component = period.scope == .month ? .month : .year
        guard let next = calendar.date(byAdding: unit, value: direction, to: period.anchor) else { return }
        period.anchor = next
        period.day = nil
    }

    /// Итоги за выбранное время.
    @ViewBuilder
    private func totals(_ rides: [Track]) -> some View {
        Section(totalsTitle) {
            if rides.isEmpty {
                Text("No rides").foregroundStyle(.secondary)
            } else {
                let bike = rides.reduce(0) { $0 + $1.bikeMeters }
                let foot = rides.reduce(0) { $0 + $1.footMeters }
                let moving = rides.reduce(0) { $0 + $1.analysis.movingTime }
                let days = Set(rides.map { calendar.startOfDay(for: $0.startDate) }).count
                LabeledContent("Rides", value: days == rides.count || period.day != nil
                               ? "\(rides.count)" : "\(rides.count) · \(days) days")
                LabeledContent("Distance", value: Fmt.distance(bike + foot))
                if bike > 0 { kindRow(.bike, meters: bike) }
                if foot > 0 { kindRow(.walk, meters: foot) }
                LabeledContent("Moving time", value: Fmt.duration(moving))
                let ascent = rides.reduce(0) { $0 + $1.ascent }
                if ascent > 0 {
                    LabeledContent("Elevation gain", value: "↑ " + Fmt.elevation(ascent))
                }
                LabeledContent("Municipalities", value: municipalities(rides))
                if rides.count > 1, let longest = rides.max(by: { $0.ownMeters < $1.ownMeters }) {
                    LabeledContent("Longest", value: "\(store.name(of: longest)) · \(Fmt.distance(longest.ownMeters))")
                }
            }
        }
    }

    private var totalsTitle: String {
        if let day = period.day { return day.formatted(date: .complete, time: .omitted) }
        return period.scope == .month ? "This month" : "This year"
    }

    private func kindRow(_ kind: SegmentKind, meters: Double) -> some View {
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

    /// «14 · 5 new»: коммуны за это время и сколько из них впервые. Пока Places считает — «Counting…».
    private func municipalities(_ rides: [Track]) -> String {
        guard !areas.rideVisits.isEmpty else { return "Counting…" }
        let here = areas.comuni(of: rides)
        let start = period.interval.start
        let before = areas.comuni(of: store.tracks.filter { $0.startDate < start })
        let new = here.subtracting(before).count
        return new > 0 ? "\(here.count) · \(new) new" : "\(here.count)"
    }

    /// Поездки выбранного дня или месяца; в году — месяцы.
    @ViewBuilder
    private func ridesSection(_ rides: [Track]) -> some View {
        if period.scope == .month && !rides.isEmpty {
            Section(rides.count == 1 ? "Ride" : "Rides") {
                ForEach(rides) { track in
                    Button {
                        onOpenRide(track)
                    } label: {
                        TrackRow(track: track, name: store.name(of: track))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Сетка месяца

/// Месяц: семь столбцов с понедельника. День с поездками — кружок цвета поездок,
/// ярче — больше километров. Нажатие — выбрать день (ещё раз — снять).
private struct MonthGrid: View {
    @Binding var period: CalendarPeriod
    let tracks: [Track]

    private var calendar: Calendar { CalendarPeriod.calendar }

    var body: some View {
        let days = monthDays
        let byDay = Dictionary(grouping: tracks.filter { sameMonth($0.startDate) }) {
            calendar.startOfDay(for: $0.startDate)
        }
        let most = byDay.values.map { rides in rides.reduce(0) { $0 + $1.ownMeters } }.max() ?? 1
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(weekdaySymbols.indices, id: \.self) { i in
                    Text(weekdaySymbols[i])
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                ForEach(days.indices, id: \.self) { i in
                    if let day = days[i] {
                        let rides = byDay[day] ?? []
                        DayCell(day: day, rides: rides, most: most,
                                isSelected: period.day.map { calendar.isDate($0, inSameDayAs: day) } ?? false) {
                            guard !rides.isEmpty else { return }
                            let selected = period.day.map { calendar.isDate($0, inSameDayAs: day) } ?? false
                            period.day = selected ? nil : day
                        }
                    } else {
                        Color.clear.frame(height: 36)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// Дни месяца по клеткам: пустые клетки до первого числа — nil.
    private var monthDays: [Date?] {
        guard let month = calendar.dateInterval(of: .month, for: period.anchor),
              let count = calendar.range(of: .day, in: .month, for: period.anchor)?.count else { return [] }
        let weekday = calendar.component(.weekday, from: month.start)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        var result: [Date?] = Array(repeating: nil, count: offset)
        for i in 0..<count {
            result.append(calendar.date(byAdding: .day, value: i, to: month.start))
        }
        return result
    }

    /// «M T W T F S S» — с понедельника.
    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols    // с воскресенья
        let start = calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    private func sameMonth(_ date: Date) -> Bool {
        calendar.isDate(date, equalTo: period.anchor, toGranularity: .month)
    }
}

/// Клетка дня.
private struct DayCell: View {
    let day: Date
    let rides: [Track]
    let most: Double           // больше всего километров за день в этом месяце — для яркости
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        let meters = rides.reduce(0) { $0 + $1.ownMeters }
        let strength = rides.isEmpty ? 0 : 0.3 + 0.7 * min(1, meters / max(most, 1))
        let isToday = Calendar.current.isDateInToday(day)
        Button(action: onTap) {
            Text(day.formatted(.dateTime.day()))
                .font(.callout.monospacedDigit().weight(isToday ? .bold : .regular))
                .foregroundStyle(strength > 0.6 ? Color.white : Color.primary)
                .frame(width: 34, height: 34)
                .background {
                    if !rides.isEmpty {
                        Circle().fill(color.opacity(strength))
                    }
                }
                .overlay {
                    if isSelected {
                        Circle().stroke(Color.orange, lineWidth: 2.5)
                    }
                }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(rides.isEmpty)
    }

    /// Цвет дня: велосипедный, если в этот день хоть немного ехал на велосипеде, иначе пеший.
    private var color: Color {
        rides.contains { $0.bikeMeters > 0 } ? SegmentKind.bike.color : SegmentKind.walk.color
    }
}

// MARK: - Год

/// Год: столбики километров по месяцам и список месяцев (нажатие — открыть месяц).
private struct YearChart: View {
    let year: Date
    let tracks: [Track]
    let onOpenMonth: (Date) -> Void

    private var calendar: Calendar { CalendarPeriod.calendar }

    private struct MonthTotal: Identifiable {
        let month: Date
        let meters: Double
        let rides: Int
        var id: Date { month }
    }

    var body: some View {
        let months = monthTotals
        VStack(alignment: .leading, spacing: 12) {
            Chart(months) { item in
                BarMark(x: .value("Month", item.month, unit: .month),
                        y: .value("km", item.meters / 1000))
                    .foregroundStyle(SegmentKind.bike.color)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                }
            }
            .frame(height: 140)

            ForEach(months.filter { $0.rides > 0 }) { item in
                Button {
                    onOpenMonth(item.month)
                } label: {
                    HStack {
                        Text(item.month.formatted(.dateTime.month(.wide)))
                        Spacer()
                        Text("\(Fmt.distance(item.meters)) · \(item.rides == 1 ? "1 ride" : "\(item.rides) rides")")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    /// Двенадцать месяцев выбранного года: километры (свои) и число поездок.
    private var monthTotals: [MonthTotal] {
        guard let start = calendar.dateInterval(of: .year, for: year)?.start else { return [] }
        return (0..<12).compactMap { i -> MonthTotal? in
            guard let month = calendar.date(byAdding: .month, value: i, to: start) else { return nil }
            let rides = tracks.filter { calendar.isDate($0.startDate, equalTo: month, toGranularity: .month) }
            return MonthTotal(month: month, meters: rides.reduce(0) { $0 + $1.ownMeters }, rides: rides.count)
        }
    }
}
