//
//  GapEditCard.swift
//  viision
//
//  Восстановление пропуска на экране: что сейчас правится (GapEdit) и карточка в панели снизу.
//  Путь предлагает GapRouter, ты поправляешь его точками на карте и сохраняешь.
//

import SwiftUI

/// Пропуск, который сейчас восстанавливают.
struct GapEdit {
    let trackID: String
    let segment: Int                    // номер куска «без GPS» в analysis.segments
    var start: GeoPoint                 // где пропал GPS (последняя точка записи) — можно передвинуть
    var end: GeoPoint                   // где GPS вернулся — можно передвинуть
    let startTime: Date
    let endTime: Date
    let kind: SegmentKind               // .bike или .walk — цвет пути, как у всей поездки
    var via: [GeoPoint] = []            // твои промежуточные точки, по порядку вдоль пути
    var history: [[GeoPoint]] = []      // прежние точки (начало, твои, конец) — для «Undo»
    var route: [GeoPoint] = []          // предложенный путь
    var source: RouteSource = .straight
    var problem: String?                // почему путь — прямая, если сервер не ответил
    var isRouting = false
    var request = 0                     // номер последнего запроса: ответы на старые не берём

    /// Все точки по порядку: начало пропуска, твои, конец.
    var stops: [GeoPoint] { [start] + via + [end] }

    /// Вернуть точки, сохранённые для «Undo».
    mutating func restore(_ stops: [GeoPoint]) {
        guard stops.count >= 2, let first = stops.first, let last = stops.last else { return }
        start = first
        end = last
        via = Array(stops.dropFirst().dropLast())
    }

    /// Короткий признак для карты: изменился — путь или точки надо перерисовать.
    var mapKey: String {
        "\(trackID)-\(segment)-\(request)-\(isRouting)-\(via.count)-\(route.count)"
    }

    /// Что сохранить.
    var restored: RestoredGap {
        RestoredGap(start: startTime, end: endTime, points: route, via: via, source: source)
    }
}

/// Что сделал палец с точками пропуска на карте (нажатие на пустое место — обычный MapTap).
enum GapGesture {
    case remove(Int)              // нажал на свою точку номер N — убрать её
    case move(Int, GeoPoint)      // перетащил свою точку номер N сюда
    case insert(Int, GeoPoint)    // потянул за путь — новая точка, станет точкой номер N
    case moveStart(GeoPoint)      // перетащил начало пропуска (где пропал GPS)
    case moveEnd(GeoPoint)        // перетащил конец пропуска (где GPS вернулся)
}

/// Карточка в панели, пока восстанавливаешь пропуск.
/// В режиме «все пропуски подряд» (progress не nil) — ещё «2 of 5» и Skip, а Save сразу ведёт к следующему.
struct GapEditCard: View {
    let edit: GapEdit
    let progress: String?               // «2 of 5», если идём по всем пропускам подряд
    let onSave: () -> Void
    let onSkip: (() -> Void)?           // только в режиме «все подряд»
    let onCancel: () -> Void
    let onUndo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Restore route").font(.title3.bold())
                if let progress {
                    Text(progress)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if edit.isRouting { ProgressView() }
            }
            Text(status)
                .font(.subheadline)
                .foregroundStyle(edit.problem == nil ? Color.secondary : Color.orange)
            Text("Tap the map to add a point. Hold and drag any point, the ends or the route to move it. Tap your point to remove it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(progress == nil ? "Cancel" : "Stop", role: .cancel, action: onCancel)
                Button(action: onUndo) {
                    Image(systemName: "arrow.uturn.backward")
                }
                .accessibilityLabel("Undo")
                .disabled(edit.history.isEmpty)
                Spacer()
                if let onSkip {
                    Button("Skip", action: onSkip)
                }
                Button(progress == nil ? "Save" : "Save & next", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(edit.isRouting || edit.route.count < 2)
            }
            .buttonStyle(.bordered)
            // Условие сервера маршрутов: показать авторов данных и ссылку «поправить карту».
            HStack(spacing: 4) {
                Text("Routes: OSRM by FOSSGIS · © OpenStreetMap contributors ·")
                Link("Fix the map", destination: URL(string: "https://www.openstreetmap.org/fixthemap")!)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var status: String {
        if edit.isRouting && edit.route.isEmpty { return "Finding a route…" }
        if let problem = edit.problem { return problem }
        let distance = Fmt.distance(GeoPoint.length(of: edit.route))
        let points = edit.via.isEmpty ? "" : " · \(edit.via.count) point\(edit.via.count == 1 ? "" : "s")"
        switch edit.source {
        case .bike: return "By bike · \(distance)\(points)"
        case .walk: return "On foot · \(distance)\(points) · no bike route here"
        case .straight: return "Straight line · \(distance)\(points) · no route found"
        }
    }
}
