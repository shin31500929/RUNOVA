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
        .navigationTitle(summary.header.startedAt.runDate(in: summary.header.timeZone))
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
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Distance(meters: run.distanceM, size: .largeTitle)
                    HStack(spacing: 28) {
                        Figure(name: "時間", value: Format.duration(ms: run.movingMs))
                        Figure(name: "平均ペース", value: "\(Format.pace(run.averagePaceS)) /km")
                        Figure(name: "目標", value: run.goalReached ? "達成" : "途中終了")
                    }
                }
                .padding(.vertical, 8)
                if !run.heartRates.isEmpty {
                    LabeledContent("平均心拍数", value: "\(run.heartRates.map(\.bpm).reduce(0, +) / run.heartRates.count) bpm")
                }
                if !run.cadences.isEmpty {
                    LabeledContent("平均ケイデンス", value: "\(Int(run.cadences.map(\.spm).reduce(0, +)) / run.cadences.count) spm")
                }
                if let status { LabeledContent("サーバー", value: status.label.text) }
            }
            Section("スコア") {
                if let score = run.score {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(score.total)").font(.system(.largeTitle, design: .rounded, weight: .bold))
                        Text("/ 100点").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    ScoreRow(name: "ペース維持", points: score.pace, full: 70)
                    ScoreRow(name: "安定性", points: score.stability, full: 20)
                    ScoreRow(name: "目標達成度", points: score.goal, full: 10)
                } else {
                    Text("1 km未満の記録にはスコアが付きません").foregroundStyle(.secondary)
                }
            }
            let splits = run.splits
            if !splits.isEmpty {
                Section {
                    // 棒は速いほど長い
                    let fastest = splits.filter(\.isValid).map(\.paceS).min()
                    ForEach(splits, id: \.number) { SplitRow(split: $0, fastestPaceS: fastest) }
                } header: {
                    Text("区間")
                } footer: {
                    if splits.contains(where: { !$0.isValid }) { Text("「GPS欠け」の区間は、位置を長く受信できなかったため、スコアに使いません。") }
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
                    Text("一覧と集計からも消えます。元に戻せません。\(serverNote)")
                }
        } footer: {
            Text("ヘルスケアに保存されたワークアウトとルートは、ここでは削除されません。ヘルスケアアプリで削除できます。")
        }
    }

    private var serverNote: String { status == nil ? "" : "サーバーからは、通信できるときに削除します。" }

    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { deletionFailed = true }
    }

    /// 試走で計測の質を確かめるための値。製品版では外す。
    private var diagnostics: some View {
        Section {
            DisclosureGroup("計測の診断") {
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
}

private struct ScoreRow: View {
    let name: String
    /// 対象外なら nil
    let points: Double?
    let full: Double

    var body: some View {
        VStack(spacing: 8) {
            LabeledContent(name, value: points.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) / \(Int(full))" } ?? "対象外")
            if let points { ProgressView(value: min(points, full), total: full).accessibilityHidden(true) }
        }
        .padding(.vertical, 2)
    }
}

private struct SplitRow: View {
    let split: Split
    let fastestPaceS: Double?

    var body: some View {
        HStack(spacing: 12) {
            Text("\(split.number)").foregroundStyle(.secondary).frame(minWidth: 24, alignment: .leading)
            if split.isValid, let fastestPaceS, split.paceS > 0 {
                ProgressView(value: min(1, fastestPaceS / split.paceS)).accessibilityHidden(true)
            } else {
                Text("GPS欠け").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(Format.pace(split.paceS)) /km")
                Text("\(Int(split.distanceM.rounded())) m").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
