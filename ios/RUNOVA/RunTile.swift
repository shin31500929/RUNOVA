import RunCore
import SwiftUI

/// 走ったルートの形。縦横とも 0〜1 に収め、北を上にする
struct RouteOutline: Shape {
    private let lines: [[CGPoint]]

    /// 位置がなければ nil
    nonisolated init?(_ segments: [[(lat: Double, lon: Double)]]) {
        let fixes = segments.joined()
        guard fixes.count > 1, let south = fixes.map(\.lat).min(), let north = fixes.map(\.lat).max(),
              let west = fixes.map(\.lon).min(), let east = fixes.map(\.lon).max() else { return nil }
        // 経度 1 度の長さは、緯度が高いほど短い
        let shrink = cos((south + north) / 2 * .pi / 180)
        let width = (east - west) * shrink, height = north - south, size = max(width, height)
        guard size > 0 else { return nil }
        let step = max(1, fixes.count / 200) // 小さく描くので間引く
        lines = segments.map { segment in
            segment.enumerated().filter { $0.offset % step == 0 || $0.offset == segment.count - 1 }.map { _, fix in
                CGPoint(x: ((fix.lon - west) * shrink + (size - width) / 2) / size, y: (north - fix.lat + (size - height) / 2) / size)
            }
        }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let toRect = CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: side, y: side)
        return Path { path in for line in lines { path.addLines(line) } }.applying(toRect)
    }
}

/// 記録 1 件を、ルートの形と距離で見せる
struct RunTile: View {
    let run: RunSummary
    let status: ServerSync.Status?
    let library: RunLibrary
    @State private var outline: RouteOutline?

    var body: some View {
        Color(.splashBackground)
            .aspectRatio(4 / 5, contentMode: .fit)
            .overlay {
                if let outline {
                    outline.stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 48)
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(Format.km(run.distanceM)) km").font(.subheadline.bold().monospacedDigit())
                    Text(run.header.startedAt.formatted(.dateTime.year().month(.defaultDigits).day())).font(.caption2.monospacedDigit()).opacity(0.7)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                // 保存済みなら何も出さない
                if let status, status != .synced {
                    Image(systemName: status.label.icon).font(.caption).padding(8).accessibilityLabel(status.label.text)
                }
            }
            .foregroundStyle(.white)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge) // 3 列に収まる大きさまで
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .task(id: run) { outline = await library.outline(of: run) }
    }
}

struct RunRow: View {
    let run: RunSummary
    let status: ServerSync.Status?

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(Format.km(run.distanceM)) km").font(.title3.bold().monospacedDigit())
                Text("\(Format.duration(ms: run.movingMs)) · \(Format.pace(run.averagePaceS)) /km").font(.subheadline.monospacedDigit())
                HStack {
                    Label(run.header.startedAt.formatted(date: .abbreviated, time: .shortened),
                          systemImage: run.header.device == .watch ? "applewatch" : "iphone")
                    if let status { Label(status.label.text, systemImage: status.label.icon).labelStyle(.iconOnly) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let score = run.score { Text("\(score)点").font(.title2.bold()).foregroundStyle(.tint) }
        }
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
