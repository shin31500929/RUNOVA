import RunAPI
import SwiftUI

/// 心拍数をサーバーに保存することへの同意と撤回。
/// 説明の意味を変えるときは、HeartRateConsent.currentPolicy を上げて同意を取り直す。
struct HeartRateConsentView: View {
    let sync: ServerSync
    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false
    @State private var confirmsRevocation = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    item("保存するもの", "heart.text.square", "走行中の心拍数と、測った時刻です。この端末に残っている過去の記録の分も含みます。")
                    item("使いみち", "figure.run", "あなたの走行記録の一部として保存します。広告には使いません。")
                    item("同意しない場合", "iphone", "心拍数はこの端末の中だけに残ります。計測、履歴、スコアは同じように使えます。")
                    item("撤回", "arrow.uturn.backward", "この画面でいつでも撤回できます。サーバー上の心拍数はすべて削除され、この端末の記録は残ります。")
                } header: {
                    Text("心拍数は健康に関する情報のため、同意した場合だけサーバーに保存します。")
                        .font(.body).foregroundStyle(.primary).textCase(nil).padding(.bottom, 8)
                }
                Section { actions } footer: {
                    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
            }
            .navigationTitle("心拍数の保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .disabled(isWorking)
        }
        .interactiveDismissDisabled(isWorking)
        .task { await load() }
        .onChange(of: sync.isLoggedIn) { if !sync.isLoggedIn { dismiss() } }
    }

    @ViewBuilder private var actions: some View {
        switch sync.heartRateConsent {
        case nil:
            if isWorking { ProgressView().frame(maxWidth: .infinity) } else { Button("もう一度読み込む") { Task { await load() } } }
        case .some(nil):
            Button("同意して保存する") { grant() }.bold()
            Button("同意しない") {
                sync.declineHeartRateConsent()
                dismiss()
            }
        case .some(.some(let consent)):
            if consent.isCurrent {
                LabeledContent("同意した日時", value: consent.grantedAt.formatted(date: .abbreviated, time: .shortened))
            } else {
                Text("説明が変わりました。新しい説明に同意するまで、心拍数は新しく保存しません。")
                Button("同意して保存する") { grant() }.bold()
            }
            Button("同意を撤回する", role: .destructive) { confirmsRevocation = true }
                .confirmationDialog("サーバー上の心拍数をすべて削除します", isPresented: $confirmsRevocation, titleVisibility: .visible) {
                    Button("撤回して削除", role: .destructive) {
                        run("撤回できませんでした。サーバー上の心拍数は残っている可能性があります。通信を確認して、もう一度お試しください") {
                            try await sync.revokeHeartRateConsent()
                        }
                    }
                } message: {
                    Text("この端末の記録は残ります。")
                }
        }
    }

    private func item(_ title: String, _ icon: String, _ text: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        await perform("同意の状態を確認できませんでした。通信を確認してください") { try await sync.loadHeartRateConsent() }
    }

    private func grant() {
        run("同意を登録できませんでした。通信を確認して、もう一度お試しください") { try await sync.grantHeartRateConsent() }
    }

    private func run(_ failure: String, _ action: @escaping () async throws -> Void) { Task { await perform(failure, action) } }

    private func perform(_ failure: String, _ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        do { try await action() } catch is CancellationError {} catch { self.error = failure }
        isWorking = false
    }
}
