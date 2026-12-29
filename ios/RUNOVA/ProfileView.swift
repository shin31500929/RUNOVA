import RunAPI
import RunCore
import SwiftUI

/// 表示名とデフォルトの目標ペースの編集
struct ProfileView: View {
    let sync: ServerSync
    @Environment(\.dismiss) private var dismiss
    /// 編集を始めたときの値。まだ読み込めていなければ nil
    @State private var original: Profile?
    @State private var name = ""
    @State private var usesPace = false
    @State private var paceS = 360
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if original != nil { fields } else if isWorking { ProgressView().frame(maxWidth: .infinity) }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        if original == nil { Button("もう一度読み込む") { Task { await load() } } }
                    }
                }
            }
            .disabled(isWorking)
            .navigationTitle("プロフィール")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(isWorking) }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking, original != nil { ProgressView() } else { Button("保存") { Task { await save() } }.disabled(!canSave) }
                }
            }
        }
        .interactiveDismissDisabled(isWorking || edited != original)
        .task { await load() }
        .onChange(of: sync.isLoggedIn) { if !sync.isLoggedIn { dismiss() } }
    }

    @ViewBuilder private var fields: some View {
        Section {
            TextField("表示名", text: $name).textContentType(.nickname).submitLabel(.done)
        } header: {
            Text("表示名")
        } footer: {
            if !Profile.isValid(displayName: name) { Text("1〜50文字で入力してください").foregroundStyle(.red) }
        }
        Section {
            Toggle("デフォルトの目標ペース", isOn: $usesPace)
            if usesPace { PacePicker(title: "ペース", paceS: $paceS) }
        } footer: {
            Text(usesPace ? "このiPhoneで走るとき、目標ペースはこの値から始まります。" : "このiPhoneで走るとき、目標ペースは前回の値から始まります。")
        }
    }

    private var edited: Profile? {
        original.map { _ in Profile(displayName: Profile.trimmed(name), defaultTargetPaceS: usesPace ? paceS : nil) }
    }

    private var canSave: Bool { edited != nil && edited != original && Profile.isValid(displayName: name) }

    private func load() async {
        await perform("プロフィールを読み込めませんでした。通信を確認してください") {
            let profile = try await sync.loadProfile()
            original = profile
            name = profile.displayName
            usesPace = profile.defaultTargetPaceS != nil
            paceS = profile.defaultTargetPaceS ?? GoalPicker.lastGoal().paceS
        }
    }

    private func save() async {
        guard let original, let edited else { return }
        await perform("保存できませんでした。通信を確認して、もう一度お試しください") {
            try await sync.updateProfile(from: original, to: edited)
            dismiss()
        }
    }

    private func perform(_ failure: String, _ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        do { try await action() } catch is CancellationError {} catch { self.error = failure }
        isWorking = false
    }
}
