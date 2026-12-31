import RunCore
import SwiftUI

/// プロフィールに並べる記録 1 件
struct RunRow: View {
    let run: RunSummary
    let status: ServerSync.Status?

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                Distance(meters: run.distanceM, size: .title2)
                Text("\(Format.duration(ms: run.movingMs)) · \(Format.pace(run.averagePaceS)) /km").font(.subheadline.monospacedDigit())
                HStack(spacing: 12) {
                    Label(run.header.startedAt.runDate(in: run.header.timeZone), systemImage: run.header.device == .watch ? "applewatch" : "iphone")
                    // 保存済みなら何も出さない
                    if let status, status != .synced { Label(status.label.text, systemImage: status.label.icon) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let score = run.score {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(score)").font(.title2.weight(.semibold).monospacedDigit())
                    Text("点").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// ルートの形。位置がない記録では、走る人の形を出す
    private var thumbnail: some View {
        Color(.splashBackground)
            .overlay {
                if let outline = RouteOutline(run.route.map { $0.map { ($0.lat, $0.lon) } }) {
                    outline.stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).padding(12)
                } else {
                    Image(systemName: "figure.run").font(.title3).foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 68, height: 68)
            .clipShape(.rect(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}

/// 記録を走った月ごとに分けたもの
struct RunMonth: Identifiable {
    let year: Int
    let month: Int
    var runs: [RunSummary] = []

    var id: Int { year * 100 + month }
    var distanceM: Double { runs.reduce(0) { $0 + $1.distanceM } }

    /// 新しい順。月は、走った土地の日付で決める
    static func groups(of runs: [RunSummary]) -> [RunMonth] {
        var calendar = Calendar(identifier: .gregorian)
        var months: [Int: RunMonth] = [:]
        for run in runs {
            calendar.timeZone = TimeZone(identifier: run.header.timeZone) ?? .gmt
            let day = calendar.dateComponents([.year, .month], from: run.header.startedAt)
            let month = RunMonth(year: day.year!, month: day.month!)
            months[month.id, default: month].runs.append(run)
        }
        return months.values.sorted { $0.id > $1.id }
    }
}

extension ServerSync.Status {
    var label: (text: String, icon: String) {
        switch self {
        case .synced: ("保存済み", "checkmark.icloud")
        case .sending: ("送信中", "arrow.clockwise.icloud")
        case .pending: ("未送信", "icloud.slash")
        case .rejected: ("送信できません", "exclamationmark.icloud")
        }
    }
}
