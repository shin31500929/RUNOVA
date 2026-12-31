import RunCore
import SwiftUI
import UniformTypeIdentifiers

/// ほかのアプリへ送る画像。記録ファイルは LINE などが受け付けず、正確な位置と心拍数も渡ってしまうため、送るのは画像にする
struct SharedRun: Transferable {
    let png: Data
    let preview: Image

    /// 画像を作れなければ nil
    @MainActor init?(_ run: RunState) {
        let renderer = ImageRenderer(content: ShareCard(run: run))
        renderer.scale = 3 // 1080 x 1350 px
        renderer.isOpaque = true
        guard let image = renderer.uiImage, let png = image.pngData() else { return nil }
        (self.png, preview) = (png, Image(uiImage: image))
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }.suggestedFileName("RUNOVA.png")
    }
}

/// 見せるのは、ルートの形、距離、時間、ペース、スコアだけ。心拍数と、出発地と到着地のまわりは載せない
private struct ShareCard: View {
    let run: RunState

    var body: some View {
        VStack(spacing: 24) {
            Text("RUNOVA").font(.headline).kerning(3).frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let outline = RouteOutline(run.publicRoute.map { $0.map { ($0.lat, $0.lon) } }) {
                    outline.stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)).padding(8)
                } else {
                    Image(systemName: "figure.run").font(.system(size: 96)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HeroFigure(value: Format.km(run.distanceM), unit: "km")
            FigureColumns {
                Figure(name: "時間", value: Format.duration(ms: run.movingMs))
                Figure(name: "平均ペース", value: Format.pace(run.averagePaceS), unit: "/km")
                if let score = run.score { Figure(name: "スコア", value: "\(score.total)", unit: "点") }
            }
        }
        .padding(28)
        .frame(width: 360, height: 450)
        .background(Color(.splashBackground))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
