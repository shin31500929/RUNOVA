import AuthenticationServices
import SwiftUI

/// ログインするまでタブの上に重ねる画面。スプラッシュと同じ位置にロゴを置き、続きに見せる。
struct LoginView: View {
    let sync: ServerSync
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var isWorking = false

    var body: some View {
        ZStack {
            Color(.splashBackground)
            Emblem(progress: 1).accessibilityElement().accessibilityLabel("RUNOVA").accessibilityAddTraits(.isHeader)
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            VStack(spacing: 16) {
                if let error = sync.loginError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
                }
                if ServerSync.isGoogleAvailable {
                    Button {
                        logIn {
                            await sync.loginWithGoogle { url, scheme in
                                try await webAuthentication.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
                            }
                        }
                    } label: {
                        ZStack {
                            Text("Googleでログイン").opacity(isWorking ? 0 : 1)
                            if isWorking { ProgressView().tint(.black) }
                        }
                        .font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(.white)
                }
                #if DEBUG && targetEnvironment(simulator)
                HStack {
                    ForEach(["A", "B"], id: \.self) { name in
                        Button("開発用（\(name)）") { logIn { await sync.developmentLogin(name: name) } }
                    }
                }
                .buttonStyle(.bordered)
                #endif
                Text("ログインすると、この端末の走行の記録をアカウントに保存し、承認したフォロワーに公開します（心拍数を除く）。Googleの名前とメールアドレスは受け取りません。")
                    .font(.footnote).foregroundStyle(.white.opacity(0.7))
            }
            .multilineTextAlignment(.center)
            .disabled(isWorking)
            .padding(24)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1) // ロゴに重ならない大きさまで
        }
        .environment(\.colorScheme, .dark)
    }

    private func logIn(_ action: @escaping () async -> Void) {
        sync.loginError = nil
        isWorking = true
        Task {
            await action()
            isWorking = false
        }
    }
}
