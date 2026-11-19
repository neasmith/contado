//
//  RecordingCard.swift
//  viision
//
//  Панель снизу, пока идёт запись: время, скорость, расстояние и Stop во всю ширину.
//  Stop спрашивает, сохранить запись или выбросить (если записать ничего не успели — просто выбрасывает).
//

import SwiftUI

struct RecordingCard: View {
    let recorder: RideRecorder
    let isSaving: Bool
    let problem: String?                // запись не сохранилась — почему
    let onSave: () -> Void
    let onDiscard: () -> Void
    @State private var askStop = false

    var body: some View {
        VStack(spacing: 14) {
            // Время идёт и без новых точек — обновляем раз в секунду.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(alignment: .top, spacing: 0) {
                    stat(elapsed(at: context.date), unit: nil, label: "Time")
                    stat(speed(at: context.date), unit: "km/h", label: "Speed")
                    stat(String(format: "%.2f", recorder.distance / 1000), unit: "km", label: "Distance")
                }
            }

            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(isWarning ? Color.orange : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .onTapGesture {
                        if recorder.isDenied || (recorder.isApproximate && recorder.line.isEmpty) {
                            RideRecorder.openSettings()
                        }
                    }
            }

            Button {
                if recorder.line.count < 2 { onDiscard() } else { askStop = true }
            } label: {
                Text("Stop")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.red)
            .disabled(isSaving)
            .confirmationDialog("Stop recording?", isPresented: $askStop, titleVisibility: .visible) {
                Button("Save ride", action: onSave)
                Button("Discard", role: .destructive, action: onDiscard)
                Button("Keep recording", role: .cancel) {}
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Одна цифра: крупно значение, рядом единица, под ним подпись.
    private func stat(_ value: String, unit: String?, label: String) -> some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
                if let unit {
                    Text(unit)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// «0:42:07» — с начала записи, вместе с остановками.
    private func elapsed(at date: Date) -> String {
        guard let start = recorder.startDate else { return "0:00:00" }
        return Duration.seconds(max(0, date.timeIntervalSince(start))).formatted(.time(pattern: .hourMinuteSecond))
    }

    /// Скорость от GPS. Точек давно нет (стоишь — iOS приостанавливает GPS) — значит, 0.
    private func speed(at date: Date) -> String {
        guard let fix = recorder.lastFix else { return "–" }
        guard date.timeIntervalSince(fix) < 10, let speed = recorder.speed else { return "0.0" }
        return String(format: "%.1f", speed * 3.6)
    }

    /// Строка под цифрами: что сейчас происходит, если что-то не так.
    private var note: String? {
        if isSaving { return "Saving…" }
        if let problem { return problem }
        if recorder.isDenied { return "Location is off for Contado. Tap to open Settings." }
        if recorder.isApproximate && recorder.line.isEmpty {
            return "Precise Location is off for Contado. Tap to open Settings."
        }
        if recorder.line.isEmpty { return "Waiting for GPS…" }
        return nil
    }

    private var isWarning: Bool {
        problem != nil || recorder.isDenied || (recorder.isApproximate && recorder.line.isEmpty)
    }
}
