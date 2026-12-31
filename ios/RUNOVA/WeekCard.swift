import RunCore
import SwiftUI

/// 今週の距離、時間、回数と、曜日ごとの距離。集計と同じ記録から出す
struct WeekCard: View {
    let runs: [RunSummary]

    var body: some View {
        let week = Stats.buckets(of: runs, by: .week).last!
        let days = Stats.dailyDistances(of: runs, in: week)
        VStack(spacing: 12) {
            HStack {
                Text("今週のランニング").font(.headline)
                Spacer()
                Text("\(Self.label(week.start))〜\(Self.label(week.end))").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            FigureColumns {
                Figure(name: "距離", value: Format.km(week.distanceM), unit: "km")
                Figure(name: "時間", value: Format.duration(ms: week.movingMs))
                Figure(name: "回数", value: "\(week.runCount)", unit: "回")
            }
            let longest = max(1, days.max() ?? 0)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(zip(["月", "火", "水", "木", "金", "土", "日"], days)), id: \.0) { name, meters in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: meters > 0 ? 5 : 1.5)
                            .fill(meters > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.systemFill)))
                            .frame(width: 22, height: meters > 0 ? max(8, 40 * meters / longest) : 3)
                        Text(name).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(16)
        .card()
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private static func label(_ day: Date) -> String {
        let parts = Stats.calendar.dateComponents([.month, .day], from: day)
        return "\(parts.month!)/\(parts.day!)"
    }
}
