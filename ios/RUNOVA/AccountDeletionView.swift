import SwiftUI

/// アカウントとサーバー上の全データの削除
struct AccountDeletionView: View {
    let sync: ServerSync
    @Environment(\.dismiss) private var dismiss
    @State private var deletesLocalRuns = false
    @State private var confirms = false
    @State private var isWorking = false
    @State private var isDone = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if isDone { done } else { form }
            }
            .navigationTitle("アカウントを削除")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() }.disabled(isWorking) } }
        }
        .interactiveDismissDisabled(isWorking)
    }

    private var done: some View {
        ContentUnavailableView {
            Label("アカウントを削除しました", systemImage: "checkmark.circle")
        } description: {
            if let error { Text(error) }
        }
    }

    private var form: some View {
        List {
            Section("サーバーから削除するもの") {
                Text("プロフィール、ログイン情報、フォローのつながり")
                Text("すべての走行記録、GPSログ、スコア")
                Text("心拍数と、その保存への同意")
            }
            Section {
                Toggle("この端末の記録とルートも削除する", isOn: $deletesLocalRuns)
            } footer: {
                Text(deletesLocalRuns
                    ? "この端末の記録と、作ったルートをすべて消します。Watchに残っている控えも削除します。"
                    : "この端末の記録と、作ったルートは残ります。次にこの端末でログインすると、そのアカウントのものになり、記録はサーバーに保存されます。")
            }
            Section {
                Button(role: .destructive) { confirms = true } label: {
                    HStack {
                        Text("アカウントを削除する")
                        if isWorking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .confirmationDialog("アカウントを削除します", isPresented: $confirms, titleVisibility: .visible) {
                    Button("削除する", role: .destructive) { Task { await delete() } }
                } message: {
                    Text(deletesLocalRuns ? "サーバーとこの端末の記録、作ったルートをすべて削除します。元に戻せません。" : "サーバー上の記録をすべて削除します。元に戻せません。")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                    Text("ヘルスケアに保存されたワークアウトとルートは削除されません。")
                }
            }
        }
        .disabled(isWorking)
    }

    private func delete() async {
        isWorking = true
        error = nil
        switch await sync.deleteAccount(deletingLocalRuns: deletesLocalRuns) {
        case .done: isDone = true
        case .localDataRemains:
            isDone = true
            error = "ただし、この端末の記録の一部を処理できませんでした。一覧に残っている記録は、1件ずつ削除できます。"
        case .failed: error = "削除できたか確認できませんでした。通信を確認して、もう一度お試しください"
        case .loginRequired: error = "ログインが切れています。もう一度ログインしてからお試しください"
        }
        isWorking = false
    }
}
