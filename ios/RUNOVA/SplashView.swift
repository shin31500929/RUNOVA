import SwiftUI

/// 起動直後に一度だけ見せる画面。背景とロゴは起動画面（Info.plist の UILaunchScreen）と同じ素材で、
/// 切り替わりが見えないように同じ位置に重ね、星がトラックを1周してから消える。
struct SplashView: View {
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var lap = 0.0

    var body: some View {
        ZStack {
            Color(.splashBackground)
            Image(.splashLogo).overlay(alignment: .top) {
                // SplashLogo.svg のトラックは、中心が (120, 84)、半径が 56
                Lap(progress: reducesMotion ? 1 : lap).frame(width: 112, height: 112).padding(.top, 28)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task {
            if reducesMotion {
                try? await Task.sleep(for: .seconds(0.8))
                onFinish()
            } else {
                // 起動直後は描き始めが遅れることがあるため、時間ではなく1周し終えたことで閉じる
                withAnimation(.easeInOut(duration: 0.8)) { lap = 1 } completion: { onFinish() }
            }
        }
    }
}

private struct Lap: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().trim(from: 0, to: progress)
                .stroke(LinearGradient(colors: [.yellow, .orange], startPoint: .trailing, endPoint: .leading), // 回転後に上から下
                        style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Star().fill(.white).frame(width: 36, height: 36)
                .offset(y: -56)
                .rotationEffect(.degrees(360 * progress))
        }
    }
}

/// 4方向に光る星
private struct Star: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            for point in [CGPoint(x: rect.maxX, y: rect.midY), CGPoint(x: rect.midX, y: rect.maxY),
                          CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.midX, y: rect.minY)] {
                path.addQuadCurve(to: point, control: center)
            }
        }
    }
}
