import CoreLocation
import MapKit
import RunCore
import SwiftUI

struct RunDetailView: View {
    let summary: RunSummary
    let library: RunLibrary
    let status: ServerSync.Status?
    @State private var run: RunState?

    var body: some View {
        Group {
            if let run { RunDetail(run: run, library: library, status: status) } else { ProgressView() }
        }
        .navigationTitle(summary.header.startedAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        // GPS ログを消すと控えが変わるので、読み直す
        .task(id: summary) { if let loaded = await library.load(summary.header.id) { run = loaded } }
    }
}

private struct RunDetail: View {
    let run: RunState
    let library: RunLibrary
    let status: ServerSync.Status?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDeletion = false
    @State private var confirmsRouteDeletion = false
    @State private var deletionFailed = false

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
            deletion
        }
        .monospacedDigit()
        .alert("削除できませんでした", isPresented: $deletionFailed) {} message: { Text("もう一度お試しください") }
        .toolbar { ShareLink(item: library.file(for: run)) }
    }

    private var deletion: some View {
        Section {
            if run.isRouteDeleted {
                LabeledContent("GPSログ", value: "削除済み")
            } else {
                Button("GPSログだけを削除", role: .destructive) { confirmsRouteDeletion = true }
                    .confirmationDialog("GPSログを削除します", isPresented: $confirmsRouteDeletion, titleVisibility: .visible) {
                        Button("GPSログを削除", role: .destructive) { attempt { try library.deleteRoute(of: run) } }
                    } message: {
                        Text("地図は表示できなくなります。距離、時間、区間、スコアは残ります。元に戻せません。\(serverNote)")
                    }
            }
            Button("記録を削除", role: .destructive) { confirmsDeletion = true }
                .confirmationDialog("この記録を削除します", isPresented: $confirmsDeletion, titleVisibility: .visible) {
                    Button("記録を削除", role: .destructive) {
                        attempt {
                            try library.delete(run)
                            dismiss()
                        }
                    }
                } message: {
                    Text("履歴と集計からも消えます。元に戻せません。\(serverNote)")
                }
        } footer: {
            if run.header.device == .watch { Text("ヘルスケアに保存されたワークアウトは、ここでは削除されません。") }
        }
    }

    private var serverNote: String { status == nil ? "" : "サーバーからは、通信できるときに削除します。" }

    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { deletionFailed = true }
    }

    /// 試走で計測の質を確かめるための値。製品版では外す。
    private var diagnostics: some View {
        Section("計測の診断") {
            if !run.isRouteDeleted, !run.isRestored {
                LabeledContent("位置の数", value: "\(run.fixCount)（精度不足 \(run.weakFixCount)）")
                LabeledContent("最長の欠け", value: "\(run.longestGapMs / 1000)秒")
            }
            LabeledContent("心拍数の数", value: "\(run.heartRates.count)")
            LabeledContent("ケイデンスの数", value: "\(run.cadences.count)")
            if run.isRestored {
                LabeledContent("位置の欠けなど", value: "復元した記録にはありません")
            } else {
                LabeledContent("異常終了からの再開", value: "\(run.recoveries)回")
            }
            if let system = run.systemDistanceM { LabeledContent("ヘルスケアの距離", value: "\(Format.km(system)) km") }
            if let first = run.batteries.first, let last = run.batteries.last {
                LabeledContent("電池", value: "\(Int((first.level * 100).rounded()))% → \(Int((last.level * 100).rounded()))%")
            }
        }
    }
}
