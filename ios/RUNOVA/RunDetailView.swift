import CoreLocation
import MapKit
import RunCore
import SwiftUI

struct RunDetailView: View {
    let run: RunState
    let file: URL
    let status: ServerSync.Status?

    var body: some View {
        List {
            if !run.segments.isEmpty {
                Map {
                    ForEach(Array(run.segments.enumerated()), id: \.offset) { _, segment in
                        MapPolyline(coordinates: segment.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                            .stroke(.blue, lineWidth: 5)
                    }
                }
                .frame(height: 280)
                .listRowInsets(EdgeInsets())
            }
            Section("結果") {
                LabeledContent("距離", value: "\(Format.km(run.distanceM)) km")
                LabeledContent("時間", value: Format.duration(ms: run.movingMs))
                LabeledContent("平均ペース", value: "\(Format.pace(run.averagePaceS)) /km")
                LabeledContent("目標", value: run.goalReached ? "達成" : "途中終了")
                if let status { LabeledContent("サーバー", value: status.label.text) }
                if !run.heartRates.isEmpty {
                    LabeledContent("平均心拍数", value: "\(run.heartRates.map(\.bpm).reduce(0, +) / run.heartRates.count) bpm")
                }
                if !run.cadences.isEmpty {
                    LabeledContent("平均ケイデンス", value: "\(Int(run.cadences.map(\.spm).reduce(0, +)) / run.cadences.count) spm")
                }
            }
            Section("スコア") {
                if let score = run.score {
                    LabeledContent("合計", value: "\(score.total)点").bold()
                    LabeledContent("ペース維持（70点）", value: score.pace.formatted())
                    LabeledContent("安定性（20点）", value: score.stability?.formatted() ?? "対象外")
                    LabeledContent("目標達成度（10点）", value: score.goal.formatted())
                } else {
                    Text("1 km未満の記録にはスコアが付きません").foregroundStyle(.secondary)
                }
            }
            Section("区間") {
                ForEach(run.splits, id: \.number) { split in
                    LabeledContent("\(split.number)（\(Int(split.distanceM.rounded())) m）",
                                   value: "\(Format.pace(split.paceS)) /km\(split.isValid ? "" : " · GPS欠け")")
                }
            }
            diagnostics
        }
        .monospacedDigit()
        .navigationTitle(run.header.startedAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: file) }
    }

    /// 試走で計測の質を確かめるための値。製品版では外す。
    private var diagnostics: some View {
        Section("計測の診断") {
            LabeledContent("位置の数", value: "\(run.fixCount)（精度不足 \(run.weakFixCount)）")
            LabeledContent("最長の欠け", value: "\(run.longestGapMs / 1000)秒")
            LabeledContent("心拍数の数", value: "\(run.heartRates.count)")
            LabeledContent("ケイデンスの数", value: "\(run.cadences.count)")
            LabeledContent("異常終了からの再開", value: "\(run.recoveries)回")
            if let system = run.systemDistanceM { LabeledContent("ヘルスケアの距離", value: "\(Format.km(system)) km") }
            if let first = run.batteries.first, let last = run.batteries.last {
                LabeledContent("電池", value: "\(Int((first.level * 100).rounded()))% → \(Int((last.level * 100).rounded()))%")
            }
        }
    }
}
