import SwiftUI

/// 起動直後に一度だけ見せる画面。背景とロゴは起動画面（Info.plist の UILaunchScreen）と同じ素材で、
/// 切り替わりが見えないように同じ位置に重ね、星が山を駆け上がって定位置に着いたら消える。
struct SplashView: View {
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var climb = 0.0

    var body: some View {
        ZStack {
            Color(.splashBackground)
            Emblem(progress: reducesMotion ? 1 : climb)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task {
            if reducesMotion {
                try? await Task.sleep(for: .seconds(0.8))
                onFinish()
            } else {
                // 起動直後は描き始めが遅れることがあるため、時間ではなく着いたことで閉じる
                withAnimation(.easeInOut(duration: 0.9)) { climb = 1 } completion: { onFinish() }
            }
        }
    }
}

/// ロゴと星。progress が 1 で、星が定位置に着いた完成形になる
struct Emblem: View {
    let progress: Double

    var body: some View {
        Image(.splashLogo).overlay {
            Trail(progress: progress).stroke(.white.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            Star(progress: progress).fill(.white)
        }
    }
}

/// 星の通り道。左の稜線に沿って上り、頂上を越えて定位置まで。座標と変換は SplashLogo.svg と同じ
private enum Route {
    static let toView = CGAffineTransform(translationX: 120, y: 120).scaledBy(x: 0.154, y: 0.154).translatedBy(x: -934.5, y: -919.5)

    static func path(from start: Double = 0, to end: Double) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 230, y: 1049))
            path.addLine(to: CGPoint(x: 860, y: 490))
            path.addQuadCurve(to: CGPoint(x: 1379, y: 497), control: CGPoint(x: 1080, y: 295))
        }
        .trimmedPath(from: start, to: end)
    }
}

private struct Trail: Shape {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// 途中で伸び、着くころには消える
    func path(in rect: CGRect) -> Path {
        progress > 0 && progress < 1 ? Route.path(from: progress * progress, to: progress).applying(Route.toView) : Path()
    }
}

/// 4方向に光る星。走りながら大きくなる
private struct Star: Shape {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress > 0, let center = Route.path(to: min(progress, 1)).currentPoint else { return Path() }
        let tips = [CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0)]
        let star = Path { path in
            path.move(to: CGPoint(x: 0, y: -150))
            for (from, to) in zip(tips, tips[1...] + tips[..<1]) {
                let waist = CGPoint(x: (from.dx + to.dx) * 8, y: (from.dy + to.dy) * 8)
                path.addCurve(to: CGPoint(x: to.dx * 142, y: to.dy * 150),
                              control1: CGPoint(x: waist.x + from.dx * 11, y: waist.y + from.dy * 11),
                              control2: CGPoint(x: waist.x + to.dx * 11, y: waist.y + to.dy * 11))
            }
        }
        let scale = 0.4 + 0.6 * progress
        return star.applying(CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: scale, y: scale)).applying(Route.toView)
    }
}
