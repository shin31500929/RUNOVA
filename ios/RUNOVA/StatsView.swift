import Charts
import RunCore
import SwiftUI

/// 週・月・年ごとの走行距離と平均ペース。端末内の記録から計算するので、圏外でも見られる。
struct StatsView: View {
    let runs: [RunSummary]
    @State private var unit = StatsUnit.week
    @State private var selection: String?

    var body: some View {
        let all = Stats.buckets(of: runs, by: unit, minimumCount: unit.chartCount)
        let shown = Array(all.suffix(unit.chartCount))
        let selected = shown.first { $0.key == selection } ?? shown.last!
        List {
            Section {
                Picker("期間", selection: $unit) {
                    ForEach(StatsUnit.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                summary(selected)
                    .listRowSeparator(.hidden)
                chart(shown, selected: selected)
            }
            Section("これまでの記録") {
                ForEach(all.reversed().filter { $0.runCount > 0 }) { bucket in
                    LabeledContent {
                        VStack(alignment: .trailing) {
                            Text("\(Format.km(bucket.distanceM)) km").foregroundStyle(.primary)
                            Text("\(Format.pace(bucket.averagePaceS)) /km").font(.caption)
                        }
                    } label: {
                        Text(unit.title(bucket))
                        Text("\(bucket.runCount)回")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .monospacedDigit()
        .navigationTitle("集計")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: unit) { selection = nil }
    }

    private func summary(_ bucket: StatsBucket) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(unit.title(bucket)).font(.subheadline).foregroundStyle(.secondary)
            Text("\(Format.km(bucket.distanceM)) km").font(.largeTitle.bold())
            HStack(spacing: 24) {
                figure("平均ペース", "\(Format.pace(bucket.averagePaceS)) /km")
                figure("時間", Format.duration(ms: bucket.movingMs))
                figure("回数", "\(bucket.runCount)回")
            }
        }
    }

    private func figure(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ buckets: [StatsBucket], selected: StatsBucket) -> some View {
        // 透明にすると目盛りの線が透けるので、背景の色と混ぜる
        let faded = Color.accentColor.mix(with: Color(.secondarySystemGroupedBackground), by: 0.6)
        // 重ならない間隔で、最新の期間には必ず付ける
        let labeled = Set(stride(from: buckets.count - 1, through: 0, by: -unit.labelStride).map { buckets[$0].key })
        return Chart(buckets) { bucket in
            BarMark(x: .value("期間", bucket.key), y: .value("距離", bucket.distanceM / 1000), width: .ratio(0.7))
                .foregroundStyle(bucket == selected ? Color.accentColor : faded)
                .cornerRadius(4)
                .accessibilityLabel(unit.title(bucket))
                .accessibilityValue("\(Format.km(bucket.distanceM))キロメートル")
        }
        // 指を離しても、選んだ期間を表示したままにする
        .chartXSelection(value: Binding { selection } set: { if let key = $0 { selection = key } })
        // 標準では長押ししないと選べないため、タップで選べるようにする
        .chartGesture { chart in SpatialTapGesture().onEnded { chart.selectXValue(at: $0.location.x) } }
        .chartXScale(domain: buckets.map(\.key))
        .chartYScale(domain: 0...max(1, (buckets.map(\.distanceM).max() ?? 0) / 1000 * 1.1))
        .chartXAxis {
            AxisMarks { value in
                if let key = value.as(String.self), labeled.contains(key), let bucket = buckets.first(where: { $0.key == key }) {
                    AxisValueLabel { Text(unit.axisLabel(bucket)) }
                }
            }
        }
        .chartYAxisLabel("km")
        .frame(height: 200)
        .padding(.vertical, 8)
    }
}

private extension StatsBucket {
    var key: String { start.formatted(.iso8601.year().month().day()) }
}

extension StatsUnit {
    fileprivate var name: String {
        switch self {
        case .week: "週"
        case .month: "月"
        case .year: "年"
        }
    }
    fileprivate var chartCount: Int { self == .year ? 5 : 12 }
    fileprivate var labelStride: Int {
        switch self {
        case .week: 3
        case .month: 2
        case .year: 1
        }
    }

    func title(_ bucket: StatsBucket) -> String {
        let first = parts(bucket.start), last = parts(bucket.end)
        switch self {
        case .week:
            let end = first.year == last.year ? "\(last.month!)/\(last.day!)" : "\(last.year!)/\(last.month!)/\(last.day!)"
            return "\(first.year!)/\(first.month!)/\(first.day!)〜\(end)"
        case .month: return "\(first.year!)年\(first.month!)月"
        case .year: return "\(first.year!)年"
        }
    }

    fileprivate func axisLabel(_ bucket: StatsBucket) -> String {
        let first = parts(bucket.start)
        switch self {
        case .week: return "\(first.month!)/\(first.day!)"
        case .month: return "\(first.month!)月"
        case .year: return "\(first.year!)"
        }
    }

    private func parts(_ day: Date) -> DateComponents { Stats.calendar.dateComponents([.year, .month, .day], from: day) }
}
